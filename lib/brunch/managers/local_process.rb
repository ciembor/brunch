# frozen_string_literal: true

module Brunch
  module Managers
    class LocalProcess < Base
      def self.validate_configuration!(configuration)
        command = configuration["command"]
        return if command.is_a?(String) && !command.empty?

        raise Brunch::Runtime::Errors::ConfigurationError, "local_process manager requires a non-empty command."
      end

      def start(entry)
        Brunch::Managers::LocalProcess::Launcher.new(entry, configuration, environment(entry)).start
        yield entry if block_given?
        true
      end

      def stop(entry)
        Brunch::Managers::LocalProcess::State.new(entry, method(:sleep)).stop
      end

      def status(entry) = Brunch::Managers::LocalProcess::State.new(entry, method(:sleep)).status

      def healthy?(entry) = Brunch::Managers::LocalProcess::State.new(entry, method(:sleep)).running?

      def logs(entry, *arguments)
        return super unless arguments.empty?

        path = entry["log_path"]
        return super unless path && File.file?(path)

        reporter.notice(File.readlines(path).last(100))
        true
      end
    end
  end
end
