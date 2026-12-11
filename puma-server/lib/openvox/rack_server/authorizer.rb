# frozen_string_literal: true

require 'hocon'

module OpenVox
  module RackServer
    # Enforces openvox-server's auth.conf (the trapperkeeper-authorization
    # HOCON format, version 1) for the Rack server.
    #
    # Semantics follow trapperkeeper-authorization:
    # * rules are sorted by sort-order, then name; the first rule whose path,
    #   method and query-params match the request decides;
    # * allow-unauthenticated: true allows any request, with or without a
    #   client certificate;
    # * otherwise the request must carry a verified client certificate, deny
    #   entries are checked before allow entries, and nothing matched means
    #   denied;
    # * a request that matches no rule is denied.
    #
    # Deliberate differences (all stricter, i.e. they fail closed):
    # * certnames are matched exactly (case-insensitive) and "*.example.com"
    #   only matches strict subdomains, never example.com itself;
    # * subject-alt-name DNS entries are never used as the certname;
    # * RBAC (rbac: {permission: ...}) entries never match.
    class Authorizer
      Result = Struct.new(:allowed, :rule_name, :message) do
        alias_method :allowed?, :allowed
      end

      class ConfigError < StandardError; end

      # Identity of the requester as established by the TLS layer. Never built
      # from request headers.
      Identity = Struct.new(:certname, :extensions, :authenticated) do
        def self.anonymous
          new(nil, {}, false)
        end
      end

      Rule = Struct.new(:name, :sort_order, :path, :methods, :query_params,
                        :allow_unauthenticated, :denies, :allows)

      Ace = Struct.new(:kind, :value) # kind: :any, :exact, :subdomain, :regex, :backref, :extensions, :never

      def self.from_file(path)
        new(Hocon.load(path))
      rescue Hocon::ConfigError, SystemCallError => e
        raise ConfigError, "Could not load #{path}: #{e.message}"
      end

      attr_reader :rules

      def initialize(config_hash)
        authz = config_hash.fetch('authorization') { raise ConfigError, 'auth.conf has no "authorization" section' }
        version = authz['version']
        raise ConfigError, "Unsupported auth.conf version #{version.inspect}; only 1 is supported" unless version == 1

        rules = authz.fetch('rules') { raise ConfigError, 'auth.conf has no "rules"' }
        @rules = rules.map { |r| compile_rule(r) }.sort_by { |r| [r.sort_order, r.name] }
      end

      # @param method [String] HTTP method, e.g. "GET"
      # @param path [String] request path, not percent-decoded
      # @param query_params [Hash{String => String, Array<String>}]
      # @param identity [Identity]
      def authorize(method, path, query_params, identity)
        method = method.to_s.downcase
        @rules.each do |rule|
          captures = match(rule, method, path, query_params)
          next unless captures

          return Result.new(true, rule.name, nil) if rule.allow_unauthenticated

          unless identity.authenticated
            return Result.new(false, rule.name,
                              "Forbidden request: #{path} (method #{method.upcase}). " \
                              "Please see the server logs for details.")
          end

          return Result.new(true, rule.name, nil) if acl_allows?(rule, identity, captures)

          return Result.new(false, rule.name,
                            "Forbidden request: #{identity.certname} access to #{path} " \
                            "(method #{method.upcase}) (authenticated: true) denied by rule '#{rule.name}'.")
        end
        Result.new(false, nil, "Forbidden request: #{path} (method #{method.upcase}): global deny all - no rules matched")
      end

      private

      def compile_rule(raw)
        name = raw['name'] or raise ConfigError, "auth.conf rule without a name: #{raw.inspect}"
        mr = raw['match-request'] or raise ConfigError, "Rule '#{name}' has no match-request"
        sort_order = raw['sort-order'] or raise ConfigError, "Rule '#{name}' has no sort-order"
        path = mr['path'] or raise ConfigError, "Rule '#{name}' has no match-request path"
        type = (mr['type'] || 'path').to_s
        pattern = case type
                  when 'path' then Regexp.new("\\A#{Regexp.escape(path)}")
                  when 'regex' then Regexp.new(path)
                  else raise ConfigError, "Rule '#{name}' has invalid type '#{type}'"
                  end
        methods = mr['method'] && Array(mr['method']).map { |m| m.to_s.downcase }
        query = (mr['query-params'] || {}).transform_values { |v| Array(v).map(&:to_s) }

        unauth = raw['allow-unauthenticated'] == true
        if unauth && (raw.key?('allow') || raw.key?('deny'))
          raise ConfigError, "Rule '#{name}' combines allow-unauthenticated with allow/deny"
        end
        if !unauth && !raw.key?('allow') && !raw.key?('deny')
          raise ConfigError, "Rule '#{name}' has neither allow, deny nor allow-unauthenticated"
        end

        Rule.new(name, Integer(sort_order), pattern, methods, query, unauth,
                 compile_aces(raw['deny'], name), compile_aces(raw['allow'], name))
      end

      def compile_aces(value, rule_name)
        return [] if value.nil?

        Array(value.is_a?(Hash) ? [value] : value).map { |entry| compile_ace(entry, rule_name) }
      end

      def compile_ace(entry, rule_name)
        case entry
        when Hash
          if entry['extensions'].is_a?(Hash)
            Ace.new(:extensions, entry['extensions'].transform_values { |v| Array(v).map(&:to_s) })
          elsif entry['certname']
            compile_ace(entry['certname'].to_s, rule_name)
          elsif entry['rbac']
            Ace.new(:never, nil) # RBAC is not available outside PE
          else
            raise ConfigError, "Rule '#{rule_name}': unsupported ACE #{entry.inspect}"
          end
        when String
          if entry == '*'
            Ace.new(:any, nil)
          elsif entry.match?(/\$\d+/)
            Ace.new(:backref, entry)
          elsif (m = entry.match(/\A\*((?:\.[\w][-\w]*)+)\z/))
            Ace.new(:subdomain, m[1].downcase)
          elsif (m = entry.match(%r{\A/(.*)/\z}))
            Ace.new(:regex, Regexp.new(m[1]))
          elsif entry.match?(/\A\w[-.@\w]*\z/)
            Ace.new(:exact, entry.downcase)
          else
            raise ConfigError, "Rule '#{rule_name}': invalid certname pattern '#{entry}'"
          end
        else
          raise ConfigError, "Rule '#{rule_name}': invalid ACE #{entry.inspect}"
        end
      end

      # @return [Array<String>, nil] regex captures if the rule matches
      def match(rule, method, path, query_params)
        return nil if rule.methods && !rule.methods.include?(method)

        rule.query_params.each do |param, wanted|
          given = Array(query_params[param]).map(&:to_s)
          return nil if (given & wanted).empty?
        end
        m = rule.path.match(path)
        m&.captures&.map(&:to_s)
      end

      def acl_allows?(rule, identity, captures)
        return false if rule.denies.any? { |ace| ace_matches?(ace, identity, captures) }

        rule.allows.any? { |ace| ace_matches?(ace, identity, captures) }
      end

      def ace_matches?(ace, identity, captures)
        certname = identity.certname.to_s.downcase
        case ace.kind
        when :any then !certname.empty?
        when :exact then certname == ace.value
        when :subdomain then certname.end_with?(ace.value) && certname.length > ace.value.length
        when :regex then ace.value.match?(identity.certname.to_s)
        when :backref
          expected = ace.value.gsub(/\$(\d+)/) { captures[Regexp.last_match(1).to_i - 1].to_s }
          !certname.empty? && certname == expected.downcase
        when :extensions
          ace.value.all? do |key, wanted|
            have = identity.extensions[key]
            !have.nil? && wanted.include?(have.to_s)
          end
        else false
        end
      end
    end
  end
end
