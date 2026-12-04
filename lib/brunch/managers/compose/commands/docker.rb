# frozen_string_literal: true

module Brunch
  module Managers
    module Compose
      module Commands
        # Builds Docker Compose invocations.
        class Docker < Base
          def command(*arguments)
            ["docker", "compose", "--project-name", project, "--project-directory", directory, "--file", rendered_file,
             *arguments]
          end

          def source_command(*arguments)
            ["docker", "compose", "--project-name", project, "--project-directory", source, "--file", source_file,
             *arguments]
          end
        end
      end
    end
  end
end
