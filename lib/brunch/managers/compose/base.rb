# frozen_string_literal: true

module Brunch
  module Managers
    module Compose
      # Shared lifecycle and rendering operations for Compose engines.
      class Base < Managers::Base
        def self.supports_auto_ports? = true

        def self.validate_configuration!(configuration)
          compose_file = configuration["compose_file"]
          return if compose_file.is_a?(String) && !compose_file.empty?

          raise Brunch::Runtime::Errors::ConfigurationError, "compose_file must be a non-empty string."
        end

        def prepare_environment(entry, auto_ports:)
          self.class.prepare_environment(entry, auto_ports: auto_ports)
        end

        def self.prepare_environment(entry, auto_ports:)
          Brunch::Managers::Compose::Preparation.new(entry, auto_ports).prepare
        end

        def start(entry) = compose(entry, "up", "--detach", "--build", "--remove-orphans")

        def resume(entry)
          return false unless compose(entry, "start")

          # Compose can report success even when the application exits immediately.
          3.times do
            sleep 0.2
            return false unless healthy?(entry)
          end
          true
        end

        def status(entry)
          return "unavailable" unless available?

          case observed_running(entry)
          when true then "running"
          when false then "stopped"
          else "unknown"
          end
        end

        def observed_running(entry) = healthy?(entry)

        def logs(entry, *arguments)
          arguments = ["--tail", "100"] if arguments.empty?
          compose(entry, "logs", *arguments)
        end

        def render_compose(entry)
          builder = self.class.compose_commands(entry)
          output, error, status = Open3.capture3(environment(entry), *builder.source_command("config"), **builder.source_options)
          return [output, nil] if status.success?

          [nil, error]
        end

        def port_available?(port, protocol: "tcp", host_ip: "")
          ports, = Open3.capture2(*ports_command)
          return false if Brunch::Ports::PublishedPorts.new(port, protocol, host_ip).conflict?(ports)

          super
        end

        def stop(entry)
          available? && compose(entry, "stop")
        end

        def reset(entry)
          return false unless available? && compose(entry, "down", "--remove-orphans")

          remove_managed_files(entry)
          true
        end

        def remove(entry)
          return false unless available? && compose(entry, "down", "--volumes", "--remove-orphans")

          remove_managed_files(entry)
          true
        end

        private

        def compose(entry, *arguments)
          builder = self.class.compose_commands(entry)
          system(environment(entry), *builder.command(*arguments), **builder.options)
        end
      end
    end
  end
end
