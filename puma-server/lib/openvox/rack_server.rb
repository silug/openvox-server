# frozen_string_literal: true

require_relative 'rack_server/load_path'
require_relative 'rack_server/config'

module OpenVox
  # A pure-MRI OpenVox server: OpenVox's own request handler behind Rack,
  # served by Puma in cluster mode (one single-threaded process per
  # concurrent compile, the MRI equivalent of a JRuby instance).
  module RackServer
    # Initialize OpenVox once. With Puma's preload_app! this runs in the
    # master, so the workers fork with OpenVox already loaded.
    def self.boot!(config = Config.from_env)
      return @config if @config

      LoadPath.setup!
      require_relative 'rack_server/authorizer'
      require_relative 'rack_server/puppet_init'
      PuppetInit.initialize_puppet(config)
      require_relative 'rack_server/handler'
      require_relative 'rack_server/app'
      require_relative 'rack_server/revocation'
      require_relative 'rack_server/environment_cache'
      require_relative 'rack_server/ca_proxy'
      @config = config
    end

    def self.config
      @config or raise 'OpenVox::RackServer.boot! has not been called'
    end

    # Files Puma needs for TLS, from OpenVox's settings.
    def self.ssl_files
      { cert: Puppet[:hostcert], key: Puppet[:hostprivkey],
        ca: Puppet[:localcacert], crl: Puppet[:hostcrl] }
    end

    # Puma (OpenSSL) takes the trusted CAs and the CRLs from one PEM file.
    # Write the CA bundle and, if present, the CRL chain into it.
    def self.write_trust_bundle(path)
      files = ssl_files
      pem = File.read(files[:ca])
      pem += "\n#{File.read(files[:crl])}" if File.exist?(files[:crl])
      File.write(path, pem, perm: 0o644)
      File.exist?(files[:crl])
    end

    # Build the Rack application (call after boot!).
    def self.app
      cfg = config
      authorizer = Authorizer.from_file(cfg.auth_conf)
      ca_proxy = if cfg.ca_url
                   CAProxy.new(cfg.ca_url, ssl_cert: Puppet[:hostcert], ssl_key: Puppet[:hostprivkey],
                                           ca_file: Puppet[:localcacert])
                 end
      app = App.new(authorizer: authorizer,
                    handler: Handler.new,
                    revocation: Revocation.new(Puppet[:hostcrl]),
                    environment_cache: EnvironmentCache.new(File.join(Puppet[:rundir], 'environment-cache.generation')),
                    ca_proxy: ca_proxy)
      cfg.max_requests_per_worker.positive? && cfg.workers.positive? ? MaxRequests.new(app, cfg.max_requests_per_worker) : app
    end
  end
end
