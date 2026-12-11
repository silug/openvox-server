# frozen_string_literal: true

# Puma configuration for the OpenVox Rack server.
#
#   bundle exec puma -C config/puma.rb
#
# Settings come from OPENVOX_* environment variables; see README.md.

require_relative '../lib/openvox/rack_server'

cfg = OpenVox::RackServer.boot!

# One single-threaded process per concurrent request: OpenVox compiles are
# not thread-safe, and processes are what give MRI real parallelism.
workers cfg.workers
threads 1, 1

# Load OpenVox once in the master; workers share its memory copy-on-write.
preload_app!

# A compile can legitimately take minutes; don't let Puma kill the worker.
worker_timeout Integer(ENV.fetch('OPENVOX_WORKER_TIMEOUT', '600'))

trust_bundle = File.join(Puppet[:rundir], 'puma-trust-bundle.pem')
have_crl = OpenVox::RackServer.write_trust_bundle(trust_bundle)
ssl = OpenVox::RackServer.ssl_files

ssl_bind cfg.bind_host, cfg.bind_port.to_s, {
  cert: ssl[:cert],
  key: ssl[:key],
  ca: trust_bundle,
  # 'peer' asks for a client certificate and verifies one if sent, but
  # lets agents without a certificate in (auth.conf decides what they
  # can reach: by default only the CA endpoints and status).
  verify_mode: 'peer',
  verification_flags: have_crl ? %w[CRL_CHECK CRL_CHECK_ALL] : nil,
  no_tlsv1: true,
  no_tlsv1_1: true,
}.compact

before_worker_boot do
  OpenVox::RackServer::PuppetInit.after_fork
end

pidfile File.join(Puppet[:rundir], 'puma.pid')
