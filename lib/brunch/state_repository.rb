# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require_relative "errors"

module Brunch
  # Lock order: branch lock, worktree lock, then state lock. Never acquire a
  # worktree or branch lock while holding the state lock.
  class StateRepository
    def initialize(root)
      @root = root
    end

    def path = File.join(@root, "state.json")

    def read
      return { "worktrees" => {} } unless File.file?(path)

      data = JSON.parse(File.read(path))
      raise Errors::ConfigurationError, "Invalid Brunch state: expected a JSON object." unless data.is_a?(Hash)
      if data.fetch("environments", {}).any? || data.key?("active_ref")
        raise Errors::ConfigurationError, "Legacy branch state found in .git/brunch/state.json; stop old environments before upgrading."
      end

      data
    rescue JSON::ParserError => error
      raise Errors::ConfigurationError, "Invalid Brunch state: #{error.message}"
    end

    def write(value)
      FileUtils.mkdir_p(@root)
      temporary_path = "#{path}.#{Process.pid}.tmp"
      File.open(temporary_path, "w", 0o600) do |file|
        file.write(JSON.pretty_generate(value))
        file.flush
        file.fsync
      end
      File.rename(temporary_path, path)
    ensure
      FileUtils.rm_f(temporary_path) if temporary_path
    end

    def with_state_lock
      FileUtils.mkdir_p(@root)
      File.open(File.join(@root, "lock"), "w") do |lock|
        lock.flock(File::LOCK_EX)
        data = read
        result = yield(data)
        write(data)
        result
      end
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
