# frozen_string_literal: true

require 'net/http'
require 'openssl'
require 'uri'

module OpenVox
  module RackServer
    # Forwards /puppet-ca/v1/* to a separate CA service (an openvox-server CA
    # or another implementation of the same API) after local authorization.
    #
    # The CA sees requests as coming from this server's certificate, not the
    # agent's, so only endpoints that the CA itself treats as unauthenticated
    # (certificate, CRL, certificate_request) behave identically through the
    # proxy. Point CA administration tools at the CA directly.
    class CAProxy
      def initialize(ca_url, ssl_cert:, ssl_key:, ca_file:)
        @uri = URI(ca_url)
        @ssl_cert = ssl_cert
        @ssl_key = ssl_key
        @ca_file = ca_file
      end

      def call(env)
        target = @uri.dup
        target.path = File.join(@uri.path, env['PATH_INFO'])
        target.query = env['QUERY_STRING'] unless env['QUERY_STRING'].to_s.empty?

        request = Net::HTTPGenericRequest.new(env['REQUEST_METHOD'],
                                              %w[PUT POST].include?(env['REQUEST_METHOD']),
                                              env['REQUEST_METHOD'] != 'HEAD',
                                              target.request_uri)
        request['content-type'] = env['CONTENT_TYPE'] if env['CONTENT_TYPE']
        request['accept'] = env['HTTP_ACCEPT'] if env['HTTP_ACCEPT']
        request.body = env['rack.input'].read if request.request_body_permitted?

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
          conn.cert = OpenSSL::X509::Certificate.new(File.read(@ssl_cert))
          conn.key = OpenSSL::PKey.read(File.read(@ssl_key))
        end
        conn.open_timeout = 10
        conn.read_timeout = 60
        conn
      end
    end
  end
end
