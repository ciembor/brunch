# frozen_string_literal: true

module Brunch
  module State
    # Keeps one worktree's current ref and environment collection consistent.
    class WorktreeRecord
      def initialize(data)
        @data = data
      end

      def environment(ref)
        Environment.new(@data.fetch("environments").fetch(ref))
      end

      def entry(ref) = @data.fetch("environments")[ref]

      def managed_controls_valid?(root)
        @data.fetch("environments", {}).each_value.all? { |entry| Environment.new(entry).managed_control_valid?(root) }
      end

      def current_entry = entry(@data["current"])

      def replace_environment!(ref, entry) = @data.fetch("environments")[ref] = entry

      def rename_environment!(old_ref, new_ref)
        environments = @data.fetch("environments")
        entry = environments.delete(old_ref)
        entry["ref"] = new_ref
        environments[new_ref] = entry
        @data["current"] = new_ref if @data["current"] == old_ref
      end

      def mark_starting!(ref, entry)
        replace_environment!(ref, entry)
        @data["current"] = ref
      end

      def reserve_port!(port)
        @data["port"] ||= port
      end

      def port = @data["port"]

      def relocate!(path)
        @data["path"] = path
        @data.fetch("environments").each_value { |entry| Environment.new(entry).relocate!(path) }
      end

      def record_path!(path)
        @data["path"] = path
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
