# frozen_string_literal: true

require 'net/http'
require 'openssl'
require 'uri'

module OpenVox
  module RackServer
    # Forwards the agent bootstrap endpoints of /puppet-ca/v1 to a separate
    # CA service (an openvox-server CA or another implementation of the same
    # API), after local authorization.
    #
    # Only endpoints that a CA serves without a client certificate are
    # forwarded: fetching certificates and the CRL, and submitting or
    # fetching a certificate request. The proxy presents no client
    # certificate, so the CA never acts on this server's identity for an
    # agent. Everything else under /puppet-ca (renewal, expirations, status,
    # signing, cleaning) answers 404: agents and tools must talk to the CA
    # directly for those.
    class CAProxy
      FORWARDED = %r{\A/puppet-ca/v1/(?:certificate|certificate_request|certificate_revocation_list)/[^/]+\z}

      def initialize(ca_url, ca_file:)
        @uri = URI(ca_url)
        @ca_file = ca_file
      end

      def forwards?(method, path)
        %w[GET PUT].include?(method) && FORWARDED.match?(path)
      end

      def call(env)
        unless forwards?(env['REQUEST_METHOD'], env['PATH_INFO'])
          return [404, { 'content-type' => 'text/plain' },
                  ["Not Found: #{env['PATH_INFO']} is not proxied to the certificate authority"]]
        end

        target = @uri.dup
        target.path = File.join(@uri.path, env['PATH_INFO'])
        target.query = env['QUERY_STRING'] unless env['QUERY_STRING'].to_s.empty?

        put = env['REQUEST_METHOD'] == 'PUT'
        request = put ? Net::HTTP::Put.new(target.request_uri) : Net::HTTP::Get.new(target.request_uri)
        request['content-type'] = env['CONTENT_TYPE'] if env['CONTENT_TYPE']
        request['accept'] = env['HTTP_ACCEPT'] if env['HTTP_ACCEPT']
        request.body = env['rack.input'].read if put

        response = http.request(request)
        headers = {}
        headers['content-type'] = response['content-type'] if response['content-type']
        [response.code.to_i, headers, [response.body.to_s]]
      rescue StandardError => e
        Puppet.err("CA proxy request to #{@uri} failed: #{e.class}: #{e.message}")
        [502, { 'content-type' => 'text/plain' }, ['Certificate authority unavailable']]
      end

      private

      def http
        conn = Net::HTTP.new(@uri.host, @uri.port)
        if @uri.scheme == 'https'
          conn.use_ssl = true
          conn.verify_mode = OpenSSL::SSL::VERIFY_PEER
          conn.ca_file = @ca_file
        end
        conn.open_timeout = 10
        conn.read_timeout = 60
        conn
      end
    end
  end
end
