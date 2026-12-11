# frozen_string_literal: true

require 'fileutils'

module OpenVox
  module RackServer
    # Cross-worker environment cache invalidation.
    #
    # openvox-server's DELETE /puppet-admin-api/v1/environment-cache flushes
    # the cache in every JRuby instance. Here a flush request lands in one Puma
    # worker, so that worker rewrites a "generation" file and every worker
    # compares the file's stamp before handling each request. One stat(2) per
    # request is the cost.
    #
    # Limitation: a flush for one environment (?environment=name) clears all
    # environments.
    class EnvironmentCache
      def initialize(generation_file)
        @generation_file = generation_file
        @seen = stamp
      end

      def flush!
        FileUtils.mkdir_p(File.dirname(@generation_file))
        tmp = "#{@generation_file}.#{Process.pid}.tmp"
        File.write(tmp, "#{Process.clock_gettime(Process::CLOCK_REALTIME, :nanosecond)} #{Process.pid}\n")
        File.rename(tmp, @generation_file)
        refresh!
      end

      # Clear this worker's environment cache if another worker flushed.
      def refresh!
        current = stamp
        return if current == @seen

        @seen = current
        Puppet.lookup(:environments).clear_all
        Puppet.notice("Environment cache flushed in worker #{Process.pid}")
      end

      private

      def stamp
        File.read(@generation_file)
      rescue Errno::ENOENT
        nil
      end
    end
  end
end
