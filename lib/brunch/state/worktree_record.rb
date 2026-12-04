# frozen_string_literal: true

module Brunch
  module State
    # Keeps one worktree's current ref and environment collection consistent.
    class WorktreeRecord
      def initialize(data)
        @data = data
      end

      def environment(ref)
        entry = @data.fetch("environments").fetch(ref)
        Environment.new(entry)
      end

      def mark_current!(ref)
        environment(ref)
        @data["current"] = ref
      end

      def remove_environment!(ref)
        environments = @data.fetch("environments")
        environments.delete(ref)
        @data["current"] = nil if @data["current"] == ref
        environments.empty?
      end
    end
  end
end
