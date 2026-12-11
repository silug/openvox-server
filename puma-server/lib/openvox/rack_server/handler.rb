# frozen_string_literal: true

require 'rack'
require 'puppet/network/http/handler'

module OpenVox
  module RackServer
    # Adapts Rack requests to OpenVox's Puppet::Network::HTTP::Handler, the
    # same interface Puppet::Server::Master implements for JRuby in
    # src/ruby/puppetserver-lib/puppet/server/network/http/handler.rb.
    #
    # Only call this after the request has been authorized.
    class Handler
      include Puppet::Network::HTTP::Handler

      Request = Struct.new(:env, :identity, :certificate)

      def initialize
        server_prefix = Regexp.new("^#{Puppet::Network::HTTP::SERVER_URL_PREFIX}/")
        register([Puppet::Network::HTTP::Route.path(server_prefix)
                                              .any
                                              .chain(Puppet::Network::HTTP::API::Server::V3.routes)])
      end

      # @param env [Hash] Rack env
      # @param identity [Authorizer::Identity]
      # @param certificate [OpenSSL::X509::Certificate, nil] verified peer cert
      # @return [Array] Rack response triplet
      def call(env, identity, certificate)
        response = {}
        process(Request.new(env, identity, certificate), response)
        to_rack(response)
      end

      # --- Puppet::Network::HTTP::Handler interface ---

      def headers(request)
        request.env.each_with_object({}) do |(key, value), result|
          if key.start_with?('HTTP_')
            result[key[5..].downcase.tr('_', '-')] = value.dup
          elsif key == 'CONTENT_TYPE' || key == 'CONTENT_LENGTH'
            result[key.downcase.tr('_', '-')] = value.dup
          end
        end
      end

      def http_method(request)
        request.env['REQUEST_METHOD']
      end

      def path(request)
        request.env['PATH_INFO']
      end

      def body(request)
        input = request.env['rack.input']
        return '' unless input

        data = input.read || +''
        input.rewind if input.respond_to?(:rewind)
        case request.env['CONTENT_TYPE']
        when nil, '', %r{\Aapplication/octet-stream}, %r{\Aapplication/x-msgpack}
          data.force_encoding(Encoding::BINARY)
        else
          data.force_encoding(Encoding::UTF_8)
        end
      end

      def params(request)
        params = Rack::Utils.parse_query(request.env['QUERY_STRING'].to_s)
        if form_encoded?(request.env)
          # Ring merges url-encoded form bodies into the params; agents send
          # their facts this way when POSTing for a catalog.
          params = params.merge(Rack::Utils.parse_query(body(request)))
        end
        params = decode_params(params)
        # client_information must win over anything the client sent.
        params.merge(client_information(request))
      end

      def client_cert(request)
        Puppet::SSL::Certificate.from_instance(request.certificate) if request.certificate
      end

      def set_content_type(response, format)
        response[:content_type] = format_to_mime(format)
      end

      def set_response(response, body, status = 200)
        response[:body] = body
        response[:status] = status
      end

      private

      def form_encoded?(env)
        env['CONTENT_TYPE'].to_s.start_with?('application/x-www-form-urlencoded') &&
          %w[POST PUT].include?(env['REQUEST_METHOD'])
      end

      def client_information(request)
        result = { ip: request.env['REMOTE_ADDR'] }
        identity = request.identity
        if identity.authenticated && identity.certname
          result[:node] = identity.certname
          result[:authenticated] = true
        else
          result[:node] = resolve_node(result)
          result[:authenticated] = false
        end
        result
      end

      def to_rack(response)
        headers = {}
        headers['content-type'] = response[:content_type] if response[:content_type]
        version = response[Puppet::Network::HTTP::HEADER_PUPPET_VERSION]
        headers[Puppet::Network::HTTP::HEADER_PUPPET_VERSION.downcase] = version if version

        body = response[:body]
        rack_body = case body
                    when nil then []
                    when String then [body]
                    when IO, StringIO then IOBody.new(body)
                    else raise "Don't know how to handle response body from OpenVox, which is a #{body.class}"
                    end
        [response[:status] || 200, headers, rack_body]
      end

      # Streams an IO response body (e.g. file_content) and closes it.
      class IOBody
        CHUNK = 64 * 1024

        def initialize(io)
          @io = io
        end

        def each
          while (chunk = @io.read(CHUNK))
            yield chunk
          end
        end

        def close
          @io.close unless @io.closed?
        end
      end
    end
  end
end
