# frozen_string_literal: true

module Brunch
  module Worktrees
    # Carries the destination of one worktree relocation.
    Move = Struct.new(:id, :path) do
      def update_record(data)
        record = data.fetch("worktrees").fetch(id)
        record["path"] = path
        record.fetch("environments").each_value { |entry| update_entry(entry) }
      end

      def update_entry(entry)
        Brunch::State::Environment.new(entry).relocate!(path)
      end
    end
  end
end
