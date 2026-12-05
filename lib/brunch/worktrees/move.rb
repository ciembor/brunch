# frozen_string_literal: true

module Brunch
  module Worktrees
    # Carries the destination of one worktree relocation.
    class Move
      attr_reader :id, :path

      def initialize(id:, path:)
        @id = id.dup.freeze
        @path = path.dup.freeze
        freeze
      end

      def ==(other) = other.instance_of?(self.class) && [id, path] == [other.id, other.path]
      alias eql? ==

      def hash = [self.class, id, path].hash

      def update_record(data)
        Brunch::State::WorktreeRecord.new(data.fetch("worktrees").fetch(id)).relocate!(path)
      end

      def update_entry(entry) = Brunch::State::Environment.new(entry).relocate!(path)
    end
  end
end
