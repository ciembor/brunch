# frozen_string_literal: true

module Brunch
  # Writes lifecycle messages to the appropriate terminal stream.
  class Reporter
    def initialize(out: nil, err: nil)
      @out = out
      @err = err
    end

    def notice(message) = (@out || $stdout).puts(message)

    def warning(message) = (@err || $stderr).puts(message)

    # Presentation must inspect both the error message and its category.
    # :reek:FeatureEnvy
    def exit_status(error)
      warning(error.message)
      error.is_a?(Errors::ConfigurationError) ? 64 : 1
    end

    def self.exit_status(error) = new.exit_status(error)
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
