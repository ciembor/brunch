# frozen_string_literal: true

module Brunch
  module Managers
    module Compose
      class Podman < Base
        def available?
          system("podman", "info", out: File::NULL, err: File::NULL)
        end

        def healthy?(entry)
          return false unless available?

          observed_running(entry) == true
        end

        # This implements the shared instance status contract for Compose managers.
        # :reek:UtilityFunction
        def observed_running(entry)
          output, status = Open3.capture2("podman", "ps", "--filter",
                                          "label=com.docker.compose.project=#{entry.fetch('project')}", "--quiet")
          return unless status.success?

          !output.strip.empty?
        end

        def self.compose_commands(entry) = ComposeCommands::Podman.new(entry)

        private

        def ports_command = ["podman", "ps", "--format", "{{.Ports}}"]
      end
    end
  end
end
