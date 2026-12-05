# frozen_string_literal: true

module Brunch
  module State
    # Applies lifecycle changes to an environment stored in the existing JSON shape.
    class Environment
      TRANSITIONS = {
        nil => %w[starting running stopped],
        "starting" => %w[running stopped],
        "running" => %w[starting stopped],
        "stopped" => %w[starting running]
      }.freeze

      def initialize(data)
        @data = data
      end

      def managed_control_valid?(root)
        control = @data["control"]
        source_type = @data["source_type"]
        return false if control && source_type != "worktree"
        return true unless source_type == "worktree"

        Brunch::Git::Repository.valid_control_path?(control, root) &&
          @data["snapshot"] != control && File.basename(control) == @data["project"]
      end

      def mark_running!(updated = nil)
        transition_to!("running")
        @data.update(updated) if updated
        @data["status"] = "running"
        @data
      end

      def mark_stopped! = transition_to!("stopped")

      def relocate!(path)
        mark_stopped!
        @data["snapshot"] = path
        @data
      end

      private

      def transition_to!(status)
        current = @data["status"]
        return @data if current == status

        unless TRANSITIONS.fetch(current, []).include?(status)
          raise Brunch::Runtime::Errors::ConfigurationError,
                "Invalid Brunch environment status transition: #{current.inspect} -> #{status}."
        end

        @data["status"] = status
        @data
      end
    end
  end
end
