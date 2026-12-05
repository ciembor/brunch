# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "tempfile"

module Brunch
  module State
    # Lock order: branch lock, worktree lock, then state lock. Never acquire a
    # worktree or branch lock while holding the state lock.
    class Repository
      NO_WRITE = Object.new.freeze
      ENVIRONMENT_FIELDS = {
        "ref" => String, "configuration" => Hash, "snapshot" => String,
        "control" => String, "project" => String, "port" => Integer,
        "ports" => Array, "pid" => Integer, "process_started" => String,
        "source_type" => String, "log_path" => String, "compose_file" => String,
        "rendered_compose" => String
      }.freeze
      REQUIRED_ENVIRONMENT_FIELDS = %w[ref configuration snapshot project port status].freeze
      ENVIRONMENT_STATUSES = %w[starting running stopped].freeze

      def initialize(root)
        @root = root
      end

      def path = File.join(@root, "state.json")

      def read
        return JSON.parse('{"worktrees":{}}', freeze: true) unless File.file?(path)

        parse_state(File.read(path), immutable: true)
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

      def parse_state(contents, immutable: false)
        data = JSON.parse(contents, freeze: immutable)
        validate_state!(data)
        data
      rescue JSON::ParserError => error
        raise Brunch::Runtime::Errors::ConfigurationError, "Invalid Brunch state: #{error.message}"
      end

      def validate_state!(data)
        raise Brunch::Runtime::Errors::ConfigurationError, "Invalid Brunch state: expected a JSON object." unless data.is_a?(Hash)

        validator = self.class
        if validator.legacy_state?(data)
          raise Brunch::Runtime::Errors::ConfigurationError, "Legacy branch state found in .git/brunch/state.json; stop old environments before upgrading."
        end

        return if validator.valid_state?(data) && valid_control_paths?(data)

        raise Brunch::Runtime::Errors::ConfigurationError, "Invalid Brunch state: malformed worktree or branch data."
      end

      def self.legacy_state?(data)
        data.key?("environments") || data.key?("active_ref")
      end

      def self.valid_state?(data)
        worktrees = data["worktrees"]
        deleted = data.fetch("deleted_branches", {})
        worktrees.is_a?(Hash) && worktrees.each_value.all? { |record| valid_worktree?(record) } &&
          deleted.is_a?(Hash) && deleted.each_value.all? { |event| valid_deletion?(event) }
      end

      def self.valid_worktree?(record)
        return false unless record.is_a?(Hash)
        return false unless valid_environments?(record.fetch("environments", {}))

        current = record["current"]
        record.fetch("path", "").is_a?(String) && record.fetch("port", 0).is_a?(Integer) &&
          (current.nil? || current.is_a?(String)) && record.fetch("ports", []).is_a?(Array)
      end

      def self.valid_environments?(environments)
        environments.is_a?(Hash) && environments.each_value.all? { |entry| valid_environment?(entry) }
      end

      def self.valid_environment?(entry)
        entry.is_a?(Hash) &&
          ENVIRONMENT_FIELDS.all? do |field, type|
            entry[field].is_a?(type) || (!REQUIRED_ENVIRONMENT_FIELDS.include?(field) && !entry.key?(field))
          end &&
          ENVIRONMENT_STATUSES.include?(entry["status"]) &&
          entry.fetch("source_type", "worktree") == "worktree"
      end

      def valid_control_paths?(data)
        data.fetch("worktrees").each_value.all? { |record| WorktreeRecord.new(record).managed_controls_valid?(@root) }
      end

      def self.valid_deletion?(event)
        return true if event.is_a?(String)
        return false unless event.is_a?(Hash)

        git, token = event.values_at("git", "token")
        event["oid"].is_a?(String) && (git.nil? || valid_git_identity?(git)) &&
          (token.nil? || token.is_a?(String))
      end

      def self.valid_git_identity?(identity)
        identity.is_a?(Hash) && identity["pid"].is_a?(Integer) && identity["started"].is_a?(String)
      end

      def write(value)
        FileUtils.mkdir_p(@root)
        replace_atomically(value)
        sync_directory
      end

      def replace_atomically(value)
        Tempfile.create(["state-", ".tmp"], @root) do |file|
          self.class.write_and_sync(file, value)
          file.close
          File.rename(file.path, path)
        end
      end

      def sync_directory
        File.open(@root, &:fsync)
      rescue Errno::EINVAL, Errno::ENOTSUP
        nil
      end

      def self.write_and_sync(file, value)
        file.write(JSON.pretty_generate(value))
        file.flush
        file.fsync
      end

      private :replace_atomically, :sync_directory

      def with_state_lock(&block)
        FileUtils.mkdir_p(@root)
        File.open(File.join(@root, "lock"), "w") do |lock|
          lock.flock(File::LOCK_EX)
          update_locked_state(&block)
        end
      end

      def update_locked_state
        data = File.file?(path) ? parse_state(File.read(path)) : { "worktrees" => {} }
        result = yield(data)
        write(data) unless result.equal?(NO_WRITE)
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
