# frozen_string_literal: true

module Brunch
  module Worktrees
    # Provides the environment operations used by worktree commands.
    class Lifecycle
      def initialize(activator:, maintenance:)
        @activator = activator
        @maintenance = maintenance
      end

      def activate(path, force: false) = @activator.activate(path, force: force)

      def stop(path) = @maintenance.stop(path)

      def remove(path) = @maintenance.remove(path)

      def move(old_path, new_path) = @maintenance.move(old_path, new_path)

      def repair(path) = @maintenance.repair(path)

      def cleanup = @maintenance.cleanup
    end
  end
end
