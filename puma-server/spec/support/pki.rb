# frozen_string_literal: true

require 'openssl'

# A throwaway CA for specs.
class TestPKI
  PP_CLI_AUTH = '1.3.6.1.4.1.34380.1.3.39'

  attr_reader :ca_cert, :ca_key

  def initialize
    @ca_key = OpenSSL::PKey::EC.generate('prime256v1')
    @ca_cert = build('Spec CA', @ca_key, nil, ca: true)
    @serial = 1
    @revoked = []
  end

  def issue(cn, cli_auth: false)
    key = OpenSSL::PKey::EC.generate('prime256v1')
    exts = []
    exts << OpenSSL::X509::Extension.new(PP_CLI_AUTH, OpenSSL::ASN1::UTF8String.new('true').to_der) if cli_auth
    build(cn, key, @ca_key, extensions: exts)
  end

  def revoke(cert)
    @revoked << cert.serial
  end

  def crl
    crl = OpenSSL::X509::CRL.new
    crl.version = 1
    crl.issuer = @ca_cert.subject
    crl.last_update = Time.now - 60
    crl.next_update = Time.now + 3600
    @revoked.each do |serial|
      r = OpenSSL::X509::Revoked.new
      r.serial = serial
      r.time = Time.now - 30
      crl.add_revoked(r)
    end
    crl.sign(@ca_key, OpenSSL::Digest.new('SHA256'))
  end

  private

  def build(cn, key, signer_key, ca: false, extensions: [])
    cert = OpenSSL::X509::Certificate.new
    cert.version = 2
    cert.serial = (@serial = (@serial || 0) + 1)
    cert.subject = OpenSSL::X509::Name.new([['CN', cn]])
    cert.issuer = ca ? cert.subject : @ca_cert.subject
    cert.public_key = key
    cert.not_before = Time.now - 60
    cert.not_after = Time.now + 3600
    extensions.each { |e| cert.add_extension(e) }
    cert.sign(signer_key || key, OpenSSL::Digest.new('SHA256'))
    cert
  end
end
