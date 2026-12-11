# frozen_string_literal: true

# Creates WORK/admin (a pp_cli_auth certificate, signed offline with the
# sandbox CA's key: the CA API refuses pp_cli_auth in CSRs, as it should)
# and WORK/foreign (a certificate named node001.bench.test from an
# unrelated self-signed CA).
#   ruby make-admin.rb WORK_DIR
require 'fileutils'
require 'openssl'

work = File.expand_path(ARGV.fetch(0))
ca_cert = OpenSSL::X509::Certificate.new(File.read(File.join(work, 'cadir/ca_crt.pem')))
ca_key = OpenSSL::PKey.read(File.read(File.join(work, 'cadir/ca_key.pem')))

dir = File.join(work, 'admin')
FileUtils.mkdir_p(dir)
key = OpenSSL::PKey::RSA.new(2048)
cert = OpenSSL::X509::Certificate.new
cert.version = 2
cert.serial = OpenSSL::BN.rand(64)
cert.subject = OpenSSL::X509::Name.new([['CN', 'admin.bench.test']])
cert.issuer = ca_cert.subject
cert.public_key = key.public_key
cert.not_before = Time.now - 60
cert.not_after = Time.now + 86_400
cert.add_extension(OpenSSL::X509::Extension.new('1.3.6.1.4.1.34380.1.3.39',
                                                OpenSSL::ASN1::UTF8String.new('true').to_der))
cert.sign(ca_key, OpenSSL::Digest.new('SHA256'))
File.write(File.join(dir, 'cert.pem'), cert.to_pem)
File.write(File.join(dir, 'key.pem'), key.to_pem, perm: 0o600)

fdir = File.join(work, 'foreign')
FileUtils.mkdir_p(fdir)
fkey = OpenSSL::PKey::RSA.new(2048)
cert = OpenSSL::X509::Certificate.new
cert.version = 2
cert.serial = 1
cert.subject = cert.issuer = OpenSSL::X509::Name.new([['CN', 'node001.bench.test']])
cert.public_key = fkey.public_key
cert.not_before = Time.now - 60
cert.not_after = Time.now + 86_400
cert.sign(fkey, OpenSSL::Digest.new('SHA256'))
File.write(File.join(fdir, 'cert.pem'), cert.to_pem)
File.write(File.join(fdir, 'key.pem'), fkey.to_pem, perm: 0o600)
puts 'admin and foreign certificates written'
