# frozen_string_literal: true

module OpenVox
  module RackServer
    # Server settings, read from the environment. OpenVox's own settings come
    # from puppet.conf as usual; only the directory overrides are taken here.
    class Config
      PUPPET_DIR_SETTINGS = {
        'OPENVOX_CONFDIR' => 'confdir',
        'OPENVOX_CODEDIR' => 'codedir',
        'OPENVOX_VARDIR' => 'vardir',
        'OPENVOX_LOGDIR' => 'logdir',
        'OPENVOX_RUNDIR' => 'rundir',
      }.freeze

      attr_reader :auth_conf, :ca_url, :max_requests_per_worker, :workers,
                  :bind_host, :bind_port, :log_level, :puppet_flags

      def self.from_env(env = ENV)
        new(env)
      end

      def initialize(env)
        @auth_conf = env.fetch('OPENVOX_AUTH_CONF', '/etc/puppetlabs/puppetserver/conf.d/auth.conf')
        @ca_url = env['OPENVOX_CA_URL']&.then { |u| u.empty? ? nil : u }
        @max_requests_per_worker = Integer(env.fetch('OPENVOX_MAX_REQUESTS_PER_WORKER', '0'))
        @workers = Integer(env.fetch('OPENVOX_WORKERS', default_workers.to_s))
        @bind_host = env.fetch('OPENVOX_BIND_HOST', '0.0.0.0')
        @bind_port = Integer(env.fetch('OPENVOX_BIND_PORT', '8140'))
        @log_level = env.fetch('OPENVOX_LOG_LEVEL', 'notice').to_sym
        @puppet_flags = PUPPET_DIR_SETTINGS.each_with_object([]) do |(var, setting), flags|
          flags.push("--#{setting}", env[var]) if env[var] && !env[var].empty?
        end
      end

      private

      # Same default as openvox-server's max-active-instances: CPUs - 1,
      # capped at 4, minimum 1.
      def default_workers
        require 'etc'
        (Etc.nprocessors - 1).clamp(1, 4)
      end
    end
  end
end
