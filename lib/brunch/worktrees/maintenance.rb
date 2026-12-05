# frozen_string_literal: true

module Brunch
  module Worktrees
    # Stops, moves, repairs, and removes recorded worktree environments.
    # This class owns the cohesive set of maintenance operations for a worktree.
    # :reek:TooManyMethods
    class Maintenance
      class CleanupSnapshot
        attr_reader :identities, :paths

        def initialize(identities:, paths:)
          @identities = identities.transform_keys { |id| id.dup.freeze }.transform_values { |location| location.dup.freeze }.freeze
          @paths = paths.map { |path| path.dup.freeze }.freeze
          freeze
        end

        def ==(other) = other.instance_of?(self.class) && [identities, paths] == [other.identities, other.paths]
        alias eql? ==

        def hash = [self.class, identities, paths].hash
      end

      def initialize(state_repository:, git_repository:, manager_factory:, activator:, reporter:)
        @state_repository = state_repository
        @git_repository = git_repository
        @manager_factory = manager_factory
        @activator = activator
        @reporter = reporter
      end

      def stop(path)
        id = @git_repository.worktree_identity(path)
        @state_repository.with_worktree_lock(id) { stop_current(id) }
      end

      def stop_current(id)
        _record, entry = @state_repository.current_worktree_entry(id)
        raise Brunch::Runtime::Errors::OperationError, "No Brunch environment in this worktree." unless entry

        stop_entry!(entry)
        record_stopped(id, entry)
        @reporter.notice("Stopped #{entry.fetch('project')}.")
      end

      def record_stopped(id, entry)
        @state_repository.with_state_lock do |data|
          Brunch::State::WorktreeRecord.new(data.fetch("worktrees").fetch(id)).environment(entry.fetch("ref")).mark_stopped!
        end
      end

      def stop_entry!(entry)
        project = entry.fetch("project")
        raise Brunch::Runtime::Errors::OperationError, "Could not stop #{project}." unless @manager_factory.build(entry.fetch("configuration")).stop(entry)
      end

      def remove(path)
        path = @git_repository.canonical_worktree_path(path)
        id = @state_repository.worktree_id_at(path)
        return unless id

        @state_repository.with_worktree_lock(id) { remove_locked(id, path) }
      end

      def remove_locked(id, path)
        record = @state_repository.read.fetch("worktrees", {})[id]
        return unless record

        remove_record(id, record)
        @reporter.notice("Removed Brunch environments for #{path}.")
      end

      def remove_record(id, record)
        record.fetch("environments").each { |ref, entry| remove_environment(id, ref, entry) }
        @state_repository.with_state_lock { |locked| locked.fetch("worktrees").delete(id) }
      end

      def remove_environment(id, ref, entry)
        unless @manager_factory.build(entry.fetch("configuration")).remove(entry)
          raise Brunch::Runtime::Errors::OperationError,
                "Could not remove environment #{ref}."
        end

        @state_repository.with_state_lock do |locked|
          Brunch::State::WorktreeRecord.new(locked.fetch("worktrees").fetch(id)).remove_environment!(ref)
        end
      end

      def move(old_path, new_path)
        old_path = @git_repository.canonical_worktree_path(old_path)
        new_path = File.realpath(new_path)
        id = @state_repository.worktree_id_at(old_path)
        return @activator.activate(new_path) unless id

        move_known(Brunch::Worktrees::Move.new(id: id, path: new_path))
      end

      def move_known(move)
        @state_repository.with_worktree_lock(move.id) { move_locked(move) }
        @activator.activate(move.path, force: true)
      end

      def move_locked(move)
        record = @state_repository.read.fetch("worktrees").fetch(move.id)
        record.fetch("environments").each { |ref, entry| stop_for_move(move, ref, entry) }
        @state_repository.with_state_lock { |locked| move.update_record(locked) }
      end

      def stop_for_move(move, ref, entry)
        return unless entry["status"] == "running"

        unless @manager_factory.build(entry.fetch("configuration")).stop(entry)
          raise Brunch::Runtime::Errors::OperationError,
                "Could not stop environment during worktree move."
        end

        @state_repository.with_state_lock do |data|
          Brunch::State::WorktreeRecord.new(data.fetch("worktrees").fetch(move.id)).environment(ref).mark_stopped!
        end
      end

      def repair(path)
        path = File.realpath(path)
        record = @state_repository.read.fetch("worktrees", {})[@git_repository.worktree_identity(path)]
        recorded_path = record&.fetch("path")
        if recorded_path && recorded_path != path
          move(recorded_path, path)
        else
          @activator.activate(path)
        end
      end

      def cleanup
        paths = @git_repository.worktree_paths
        snapshot = CleanupSnapshot.new(identities: current_identities(paths), paths: paths)
        @state_repository.read.fetch("worktrees", {}).each { |id, record| reconcile_worktree(id, record, snapshot) }
      end

      def reconcile_worktree(id, record, snapshot)
        path = record.fetch("path")
        actual_path = snapshot.identities[id]
        if actual_path && actual_path != path
          move(path, actual_path)
        elsif !snapshot.paths.include?(path)
          remove(path)
        end
      end

      private

      def current_identities(paths)
        paths.each_with_object({}) do |path, result|
          result[@git_repository.worktree_identity(path)] = path if File.directory?(path)
        end
      end

      private :stop_current, :record_stopped, :stop_entry!, :remove_locked, :remove_record, :remove_environment,
              :move_known, :move_locked, :stop_for_move, :reconcile_worktree
    end
  end
end
