# frozen_string_literal: true

module Brunch
  module Managers
    module Compose
      class Docker < Base
        def available?
          system("docker", "info", out: File::NULL, err: File::NULL)
        end

        def healthy?(entry)
          return false unless available?

          observed_running(entry) == true
        end

        def observed_running(entry)
          output, status = Open3.capture2(*self.class.compose_commands(entry).command("ps", "--status", "running", "--quiet"))
          return unless status.success?

          !output.strip.empty?
        end

        def self.compose_commands(entry) = ComposeCommands::Docker.new(entry)

        private

        def ports_command = ["docker", "ps", "--format", "{{.Ports}}"]
      end
    end
  end
end
