# frozen_string_literal: true

module Brunch
  module Managers
    class Base
      attr_reader :configuration

      private attr_reader :reporter

      def self.supports_auto_ports? = false

      def self.configuration_keys = []

      def self.validate_configuration!(_configuration) = true

      def initialize(configuration, reporter = Output.new)
        @configuration = configuration
        @reporter = reporter
      end

      def available? = true

      def create(_entry) = true

      def start(_entry)
        raise NotImplementedError
      end

      def prepare_environment(_entry, **_options) = true

      def resume(entry, &) = start(entry, &)

      def environment(entry)
        self.class.environment(entry)
      end

      def self.environment(entry)
        {
          "BRUNCH_REF" => entry.fetch("ref", ""),
          "BRUNCH_PORT" => entry.fetch("port").to_s,
          "BRUNCH_PROJECT" => entry.fetch("project"),
          "BRUNCH_SNAPSHOT" => entry.fetch("snapshot")
        }
      end

      def port_available?(port, protocol: "tcp", host_ip: "")
        self.class.port_available?(port, protocol: protocol, host_ip: host_ip)
      end

      def self.port_available?(port, protocol: "tcp", host_ip: "") = Brunch::Ports::Probe.new(port, protocol, host_ip).available?

      def stop(_entry)
        raise NotImplementedError
      end

      def status(_entry) = "unknown"

      def healthy?(_entry) = false

      def logs(_entry, *_arguments)
        reporter.warning("Logs are not supported by this manager.")
        false
      end

      def reset(entry)
        return false unless stop(entry)

        remove_managed_files(entry)
        true
      end

      def remove(entry)
        return false unless stop(entry)

        remove_managed_files(entry)
        true
      end

      def remove_managed_files(entry)
        self.class.remove_managed_files(entry)
      end

      def self.remove_managed_files(entry)
        target = entry["source_type"] == "worktree" ? entry["control"] : entry.fetch("snapshot")
        FileUtils.rm_rf(target) if target
      end
    end
  end
end
