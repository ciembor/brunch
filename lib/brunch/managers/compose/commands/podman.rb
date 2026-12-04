# frozen_string_literal: true

module Brunch
  module Managers
    module Compose
      module Commands
        # Builds Podman Compose invocations and runs them in the project directory.
        class Podman < Base
          def command(*arguments) = ["podman", "compose", "-p", project, "-f", rendered_file, *arguments]
          def source_command(*arguments) = ["podman", "compose", "-p", project, "-f", source_file, *arguments]
          def options = { chdir: directory }
          def source_options = { chdir: source }
        end
      end
    end
  end
end
