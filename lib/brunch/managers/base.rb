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

      # :reek:TooManyStatements
      def self.remove_managed_files(entry)
        worktree = entry["source_type"] == "worktree"
        target = entry["control"] if worktree
        validate_managed_control!(entry, target) if worktree && target
        raise Brunch::Runtime::Errors::OperationError, "Refusing to remove a Git worktree: #{target.inspect}." if git_worktree_path?(target)

        FileUtils.rm_rf(target) if target
      end

      def self.git_worktree_path?(target)
        return false unless target

        marker = File.join(target, ".git")
        File.exist?(marker) || File.symlink?(marker)
      end

      def self.validate_managed_control!(entry, target)
        snapshot = entry.fetch("snapshot")
        root = Brunch::Git::Repository.state_root_for_worktree(snapshot)
        unless File.basename(target) == entry.fetch("project") &&
               File.expand_path(snapshot) != target
          raise Brunch::Runtime::Errors::OperationError, "Unsafe Brunch control path: #{target.inspect}."
        end

        Brunch::Git::Repository.validate_control_path!(target, root)
      end
    end
  end
end
