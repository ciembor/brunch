# frozen_string_literal: true

module Brunch
  # Writes lifecycle messages to the appropriate terminal stream.
  class Reporter
    def notice(message) = puts(message)

    def warning(message) = warn(message)

    def self.exit_status(error)
      warn error.message
      error.is_a?(Errors::ConfigurationError) ? 64 : 1
    end
  end

  # Applies ANSI styling only for interactive output.
  module TerminalColor
    module_function

    def color(text, code)
      return text unless $stdout.tty?

      "\e[#{code}m#{text}\e[0m"
    end
  end
end
