# frozen_string_literal: true

require 'openssl'

module OpenVox
  module RackServer
    # Application-level revocation check against Puppet[:hostcrl].
    #
    # Puma checks the CRL during the TLS handshake, but it reads the CRL only
    # once when it binds. This re-reads the CRL file whenever it changes, so a
    # newly revoked certificate is refused without restarting the server.
    class Revocation
      def initialize(crl_path)
        @crl_path = crl_path
        @stamp = nil
        @revoked = {}
      end

      # @param cert [OpenSSL::X509::Certificate]
      def revoked?(cert)
        reload_if_changed
        serials = @revoked[cert.issuer.to_der]
        !serials.nil? && serials.include?(cert.serial.to_i)
      end

      private

      def reload_if_changed
        stat = File.stat(@crl_path)
        stamp = [stat.mtime, stat.size, stat.ino]
        return if stamp == @stamp

        @revoked = parse(File.read(@crl_path))
        @stamp = stamp
      rescue Errno::ENOENT
        @revoked = {}
        @stamp = nil
      end

      def parse(pem)
        pem.scan(/-----BEGIN X509 CRL-----.+?-----END X509 CRL-----/m).each_with_object({}) do |block, by_issuer|
          crl = OpenSSL::X509::CRL.new(block)
          by_issuer[crl.issuer.to_der] = crl.revoked.to_set { |r| r.serial.to_i }
        end
      end
    end
  end
end
