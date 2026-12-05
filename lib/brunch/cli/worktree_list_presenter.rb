# frozen_string_literal: true

require "json"

module Brunch
  class CLI
    # Renders one worktree and its recorded branches for terminal output.
    class WorktreeListPresenter
      class BranchRow
        attr_reader :ref, :entry, :index, :total

        # :reek:ControlParameter
        def initialize(ref, entry, current, index, total)
          @ref = ref.dup.freeze
          @entry = JSON.parse(JSON.generate(entry), freeze: true)
          @active = ref == current && entry["status"] == "running"
          @index = index
          @total = total
          freeze
        end

        def line
          label = PortDescription.label(entry)
          return "#{prefix} #{TerminalColor.color("● #{ref}", 32)}  #{label}" if active?

          TerminalColor.color("#{prefix} ○ #{ref}  #{label}", 90)
        end

        def prefix = index == total - 1 ? "  └─" : "  ├─"

        def active? = @active
      end

      def initialize(id, record, current_id, output)
        @id = id
        @record = record
        @current_id = current_id
        @output = output
      end

      def print
        environments = @record.fetch("environments", {})
        return if environments.empty?

        @output.call(header)
        print_branches(environments)
      end

      private

      def header
        path = @record.fetch("path")
        @id == @current_id ? TerminalColor.color("● #{path}", 32) : "○ #{path}"
      end

      def print_branches(environments)
        current = @record["current"]
        branches = sorted_branches(environments)
        branches.each_with_index do |(ref, entry), index|
          @output.call(BranchRow.new(ref, entry, current, index, branches.length).line)
        end
      end

      def sorted_branches(environments)
        current = @record["current"]
        environments.sort_by { |ref, _entry| [ref == current ? 0 : 1, ref] }
      end
    end
  end
end
