# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"

module Brunch
  module State
    # Lock order: branch lock, worktree lock, then state lock. Never acquire a
    # worktree or branch lock while holding the state lock.
    class Repository
      def initialize(root)
        @root = root
      end

      def path = File.join(@root, "state.json")

      def read
        return { "worktrees" => {} } unless File.file?(path)

        parse_state(File.read(path))
      end

      def current_worktree_entry(id, data = read)
        record = data.fetch("worktrees", {})[id]
        return [nil, nil] unless record

        environments, current = record.values_at("environments", "current")
        [record, environments&.[](current)]
      end

      def worktree_id_at(worktree_path)
        read.fetch("worktrees", {}).find { |_id, record| record["path"] == worktree_path }&.first
      end

      def parse_state(contents)
        data = JSON.parse(contents)
        validate_state!(data)
        data
      rescue JSON::ParserError => error
        raise Brunch::Runtime::Errors::ConfigurationError, "Invalid Brunch state: #{error.message}"
      end

      def validate_state!(data)
        raise Brunch::Runtime::Errors::ConfigurationError, "Invalid Brunch state: expected a JSON object." unless data.is_a?(Hash)
        return unless self.class.legacy_state?(data)

        raise Brunch::Runtime::Errors::ConfigurationError, "Legacy branch state found in .git/brunch/state.json; stop old environments before upgrading."
      end

      def self.legacy_state?(data)
        data.fetch("environments", {}).any? || data.key?("active_ref")
      end

      def write(value)
        FileUtils.mkdir_p(@root)
        temporary_path = "#{path}.#{Process.pid}.tmp"
        write_temporary(temporary_path, value)
        File.rename(temporary_path, path)
      ensure
        FileUtils.rm_f(temporary_path) if temporary_path
      end

      def write_temporary(temporary_path, value)
        FileUtils.mkdir_p(@root)
        File.open(temporary_path, "w", 0o600) do |file|
          self.class.write_and_sync(file, value)
        end
      end

      def self.write_and_sync(file, value)
        file.write(JSON.pretty_generate(value))
        file.flush
        file.fsync
      end

      def with_state_lock(&block)
        FileUtils.mkdir_p(@root)
        File.open(File.join(@root, "lock"), "w") do |lock|
          lock.flock(File::LOCK_EX)
          update_locked_state(&block)
        end
      end

      def update_locked_state
        data = read
        result = yield(data)
        write(data)
        result
      end

      def with_worktree_lock(id)
        directory = File.join(@root, "worktree-locks")
        FileUtils.mkdir_p(directory)
        File.open(File.join(directory, id), "w") do |lock|
          lock.flock(File::LOCK_EX)
          yield
        end
      end

      def with_branch_lock(ref)
        directory = File.join(@root, "branch-locks")
        FileUtils.mkdir_p(directory)
        File.open(File.join(directory, Digest::SHA256.hexdigest(ref)), "w") do |lock|
          lock.flock(File::LOCK_EX)
          yield
        end
      end
    end
  end
end
