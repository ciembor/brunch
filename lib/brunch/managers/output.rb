# frozen_string_literal: true

module Brunch
  module Managers
    # Default terminal output for managers used outside the CLI.
    class Output
      def notice(message) = puts(message)

      def warning(message) = warn(message)
    end
  end
end
