# frozen_string_literal: true

module OpenVox
  module RackServer
    # Initializes OpenVox as a server. This mirrors
    # Puppet::Server::PuppetConfig.initialize_puppet in
    # src/ruby/puppetserver-lib, minus the JRuby/Java-only parts (logback
    # logging, the Java HTTP client, the dummy SSL context and the execution
    # stub), which have native MRI equivalents in OpenVox itself.
    module PuppetInit
      def self.initialize_puppet(config)
        return if @initialized

        require 'puppet'
        require 'puppet/application_support'
        require 'puppet/file_bucket/file'
        require 'puppet/file_serving/content'
        require 'puppet/file_serving/metadata'
        require 'puppet/indirector/indirection'
        require 'puppet/network/http'
        require 'puppet/network/http/api/server/v3'
        require 'puppet/node'
        require 'puppet/node/facts'

        # The run mode must be set before any other setting is read.
        Puppet.settings.preferred_run_mode = :server
        Puppet.initialize_settings(config.puppet_flags)

        Puppet::Util::Log.newdestination(:console)
        Puppet::Util::Log.level = config.log_level

        # (SERVER-410) Cache features for performance.
        Puppet[:always_retry_plugins] = false if Puppet.settings.setting('always_retry_plugins')

        app_defaults = Puppet::Settings.app_defaults_for_run_mode(Puppet::Util::RunMode[:server])
                                       .merge(name: 'server', facts_terminus: 'json')
        Puppet.settings.initialize_app_defaults(app_defaults)

        Puppet::ApplicationSupport.push_application_context(Puppet::Util::RunMode[:server])
        Puppet.settings.use :main, :server, :ssl, :metrics

        Puppet::FileServing::Content.indirection.set_global_setting(:terminus_class, :file_server)
        Puppet::FileServing::Metadata.indirection.set_global_setting(:terminus_class, :file_server)
        Puppet::FileBucket::File.indirection.set_global_setting(:terminus_class, :file)
        Puppet::Node.indirection.set_global_setting(:cache_class, Puppet[:node_cache_terminus])

        Puppet::ApplicationSupport.configure_indirector_routes('server')

        # Teach OpenSSL OpenVox's certificate extension OIDs (and the site's
        # custom ones) so trusted facts and auth.conf extension rules see them.
        require 'puppet/ssl/oids'
        Puppet::SSL::Oids.register_puppet_oids
        Puppet::SSL::Oids.load_custom_oid_file(Puppet[:trusted_oid_mapping_file])

        # OpenVox refuses every REST request unless something outside it
        # has declared that it authorizes requests. OpenVox::RackServer::App
        # runs the auth.conf rules before any request reaches OpenVox.
        Puppet::Network::Authorization.authconfigloader_class = OpenVox::RackServer::Authorizer

        Puppet.notice("OpenVox #{Puppet.version} initialized for the Rack server; " \
                      "run mode: #{Puppet.run_mode.name}")
        @initialized = true
      end

      # Called in each Puma worker after fork: never share open sockets
      # with the parent or sibling workers.
      def self.after_fork
        Puppet.runtime[:http].close if Puppet.respond_to?(:runtime)
      rescue StandardError => e
        Puppet.debug("Could not close inherited HTTP connections: #{e.message}")
      end
    end
  end
end
