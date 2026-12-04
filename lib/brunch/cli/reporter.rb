# frozen_string_literal: true

module Brunch
  class CLI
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
        error.is_a?(Brunch::Runtime::Errors::ConfigurationError) ? 64 : 1
      end

      def self.exit_status(error) = new.exit_status(error)
    end
  end
end
