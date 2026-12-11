# frozen_string_literal: true

require 'json'
require 'rack'

module OpenVox
  module RackServer
    # The Rack application. Every request passes these steps in order:
    #
    # 1. refresh the environment cache if another worker flushed it;
    # 2. establish the requester's identity from the TLS peer certificate
    #    that Puma verified (env['puma.peercert']; never from headers),
    #    refusing revoked certificates;
    # 3. authorize against auth.conf (fails closed);
    # 4. route to OpenVox, the CA proxy, the status endpoints or the admin API.
    class App
      PEERCERT_KEY = 'puma.peercert'
      TEXT = { 'content-type' => 'text/plain; charset=utf-8' }.freeze
      JSON_TYPE = { 'content-type' => 'application/json; charset=utf-8' }.freeze

      def initialize(authorizer:, handler:, revocation:, environment_cache:, ca_proxy: nil)
        @authorizer = authorizer
        @handler = handler
        @revocation = revocation
        @environment_cache = environment_cache
        @ca_proxy = ca_proxy
      end

      def call(env)
        @environment_cache.refresh!

        certificate = env[PEERCERT_KEY]
        if certificate && @revocation.revoked?(certificate)
          Puppet.warning("Refused revoked certificate #{certificate.subject} (serial #{certificate.serial}) " \
                         "from #{env['REMOTE_ADDR']}")
          return [403, TEXT, ['Forbidden: client certificate has been revoked']]
        end
        identity = identity_for(certificate)

        method = env['REQUEST_METHOD']
        path = env['PATH_INFO'].to_s
        query = Rack::Utils.parse_query(env['QUERY_STRING'].to_s)
        result = @authorizer.authorize(method, path, query, identity)
        unless result.allowed?
          Puppet.warning(result.message)
          return [403, TEXT, [result.message]]
        end

        route(env, method, path, identity, certificate)
      rescue StandardError => e
        Puppet.log_exception(e, "Error handling #{env['REQUEST_METHOD']} #{env['PATH_INFO']}: #{e.message}")
        [500, TEXT, ["Internal Server Error: #{e.message}"]]
      end

      private

      def route(env, method, path, identity, certificate)
        case path
        when %r{\A/puppet/v3/}
          @handler.call(env, identity, certificate)
        when %r{\A/puppet-ca/v1/}
          return not_found(path) unless @ca_proxy

          @ca_proxy.call(env)
        when '/status/v1/simple'
          [200, TEXT, ['running']]
        when %r{\A/status/v1/services/?\z}
          [200, JSON_TYPE, [JSON.generate(status_body)]]
        when '/puppet-admin-api/v1/environment-cache'
          return [405, TEXT, ['Method not allowed']] unless method == 'DELETE'

          @environment_cache.flush!
          [204, {}, []]
        else
          not_found(path)
        end
      end

      def not_found(path)
        [404, TEXT, ["Not Found: #{path}"]]
      end

      def status_body
        { 'server' => { 'service_version' => Puppet.version, 'state' => 'running',
                        'status' => { 'implementation' => 'openvox-rack-server', 'pid' => Process.pid } } }
      end

      def identity_for(certificate)
        return Authorizer::Identity.anonymous unless certificate

        cn = certificate.subject.to_a.find { |name, _, _| name == 'CN' }&.at(1)
        return Authorizer::Identity.anonymous if cn.nil? || cn.empty?

        Authorizer::Identity.new(cn, extensions_for(certificate), true)
      end

      # Keys are both the dotted OID and, for OpenVox's known OIDs, the short
      # name (e.g. "pp_cli_auth"), so auth.conf may use either.
      def extensions_for(certificate)
        Puppet::SSL::Certificate.from_instance(certificate).custom_extensions.each_with_object({}) do |ext, result|
          oid = ext['oid']
          result[oid] = ext['value']
          Puppet::SSL::Oids::PUPPET_OIDS.each do |dotted, short, _long|
            result[short] = ext['value'] if oid == dotted
            result[dotted] = ext['value'] if oid == short
          end
        end
      end
    end

    # Recycles a Puma cluster worker after it has served a number of
    # requests, like openvox-server's max-requests-per-instance. The worker
    # exits after sending its response and the Puma master starts a new one.
    class MaxRequests
      def initialize(app, max_requests)
        @app = app
        @max = max_requests
        @count = 0
        @exiting = false
      end

      def call(env)
        response = @app.call(env)
        @count += 1
        if @max.positive? && @count >= @max && !@exiting && env['rack.after_reply']
          @exiting = true
          env['rack.after_reply'] << lambda {
            Puppet.notice("Worker #{Process.pid} served #{@count} requests; recycling")
            Process.kill(:TERM, Process.pid)
          }
        end
        response
      end
    end
  end
end
