# frozen_string_literal: true

module Brunch
  class CLI
    # Applies ANSI styling only for interactive output.
    module TerminalColor
      module_function

      def color(text, code)
        return text unless $stdout.tty?

        "\e[#{code}m#{text}\e[0m"
      end
    end
  end
end
