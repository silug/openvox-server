# frozen_string_literal: true

module OpenVox
  module RackServer
    # openvox-server does not install OpenVox, OpenFact, Hiera or
    # resource_api as gems: it puts the git submodules under ruby/ on the
    # JRuby load path. Do the same here so both servers run identical code.
    module LoadPath
      SUBMODULES = %w[puppet facter hiera resource_api].freeze

      def self.ruby_dir
        ENV.fetch('OPENVOX_RUBY_DIR', File.expand_path('../../../../ruby', __dir__))
      end

      def self.setup!
        SUBMODULES.reverse_each do |name|
          lib = File.join(ruby_dir, name, 'lib')
          raise "Missing #{lib}: run `git submodule update --init ruby/#{name}`" unless File.directory?(lib)

          $LOAD_PATH.unshift(lib) unless $LOAD_PATH.include?(lib)
        end
      end
    end
  end
end
