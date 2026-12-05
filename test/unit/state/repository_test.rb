# frozen_string_literal: true

require_relative "../../test_helper"
require "tmpdir"
require_relative "../../../lib/brunch"

class StateRepositoryTest < Minitest::Test
  def test_aborted_transaction_does_not_write_mutated_snapshot
    Dir.mktmpdir("brunch-state-test") do |root|
      repository = Brunch::StateRepository.new(root)
      original = { "worktrees" => {} }
      repository.write(original)
      repository.define_singleton_method(:write) { |_value| raise "aborted transaction wrote state" }

      result = repository.with_state_lock do |data|
        data.fetch("worktrees")["discarded"] = {}
        Brunch::State::Repository::NO_WRITE
      end

      assert_same Brunch::State::Repository::NO_WRITE, result
      assert_equal original, repository.read
    end
  end

  def test_current_worktree_entry_handles_record_without_environments
    Dir.mktmpdir("brunch-state-test") do |root|
      repository = Brunch::StateRepository.new(root)
      record = { "path" => root, "current" => "main" }
      data = { "worktrees" => { "id" => record } }
      assert_equal [record, nil], repository.current_worktree_entry("id", data)
    end
  end

  def test_state_is_atomic_and_legacy_state_is_rejected_without_overwrite
    Dir.mktmpdir("brunch-state-test") do |root|
      repository = Brunch::StateRepository.new(File.join(root, ".git", "brunch"))
      assert_equal({ "worktrees" => {} }, repository.read)
      path = File.join(root, ".git", "brunch", "state.json")
      data = { "worktrees" => { "id" => { "port" => 3000 } } }
      repository.write(data)
      assert_equal data, repository.read
      assert_empty Dir.glob(File.join(File.dirname(path), "state-*.tmp"))
      ["{broken", "[]", '{"environments":{"old":{}}}', '{"active_ref":"main"}'].each do |contents|
        File.write(path, contents)
        assert_raises(Brunch::CLI::ConfigurationError) { repository.read }
        assert_equal contents, File.read(path)
      end
      File.write(path, JSON.generate(data))
      FileUtils.stub(:mkdir_p, ->(_path) { raise Errno::EACCES }) do
        assert_raises(Errno::EACCES) { repository.write("worktrees" => {}) }
      end
      assert_equal data, repository.read
    end
  end

  def test_concurrent_writes_use_unique_temporary_files
    Dir.mktmpdir("brunch-state-test") do |root|
      repository = Brunch::StateRepository.new(root)
      writes = 20.times.map do |number|
        Thread.new { repository.write("worktrees" => { number.to_s => { "port" => 3000 + number } }) }
      end
      writes.each(&:value)
      assert_equal 1, repository.read.fetch("worktrees").size
      assert_empty Dir.glob(File.join(root, "state-*.tmp"))
    end
  end

  def test_directory_sync_tolerates_unsupported_filesystems
    Dir.mktmpdir("brunch-state-test") do |root|
      repository = Brunch::StateRepository.new(root)
      File.stub(:open, ->(*_arguments) { raise Errno::EINVAL }) do
        assert_nil repository.send(:sync_directory)
      end
    end
  end

  def test_activation_state_lookup_does_not_write_state
    Dir.mktmpdir("brunch-state-test") do |root|
      repository = Brunch::StateRepository.new(root)
      entry = { "ref" => "main", "status" => "running", "configuration" => {}, "snapshot" => root,
                "project" => "test", "port" => 3000 }
      repository.write("worktrees" => { "id" => { "current" => "main", "environments" => { "main" => entry } } })
      repository.define_singleton_method(:write) { |_value| raise "read unexpectedly wrote state" }
      store = Brunch::WorktreeActivationStore.new(state_repository: repository, port_allocator: Brunch::PortAllocator.new)
      activation = Struct.new(:id, :ref).new("id", "main")

      assert_equal [entry, "main"], store.state(activation)
    end
  end

  def test_malformed_state_is_rejected_without_overwrite
    Dir.mktmpdir("brunch-state-test") do |root|
      repository = Brunch::StateRepository.new(root)
      entry = { "ref" => "main", "configuration" => { "manager" => "command" }, "snapshot" => root,
                "project" => "brunch-test", "port" => 3000, "status" => "stopped" }
      record = { "path" => root, "port" => 3000, "current" => "main", "ports" => [],
                 "environments" => { "main" => entry } }
      malformed = [
        {}, { "worktrees" => [] }, { "worktrees" => { "id" => nil } },
        { "worktrees" => { "id" => record.merge("environments" => []) } },
        { "worktrees" => { "id" => record.merge("environments" => { "main" => nil }) } },
        { "worktrees" => { "id" => record.merge("environments" => { "main" => {} }) } },
        *Brunch::State::Repository::REQUIRED_ENVIRONMENT_FIELDS.map do |field|
          { "worktrees" => { "id" => record.merge("environments" => { "main" => entry.except(field) }) } }
        end,
        { "worktrees" => { "id" => record.merge("path" => 1) } },
        { "worktrees" => { "id" => record.merge("port" => "3000") } },
        { "worktrees" => { "id" => record.merge("current" => []) } },
        { "worktrees" => { "id" => record.merge("ports" => {}) } },
        { "worktrees" => {}, "deleted_branches" => [] },
        { "worktrees" => {}, "deleted_branches" => { "main" => 1 } },
        { "worktrees" => {}, "deleted_branches" => { "main" => {} } },
        { "worktrees" => {}, "deleted_branches" => { "main" => { "oid" => "oid", "git" => [] } } },
        { "worktrees" => {}, "deleted_branches" => { "main" => { "oid" => "oid", "git" => { "pid" => "1" } } } },
        { "worktrees" => {}, "deleted_branches" => { "main" => { "oid" => "oid", "git" => { "pid" => 1, "started" => 1 } } } },
        { "worktrees" => {}, "deleted_branches" => { "main" => { "oid" => "oid", "token" => 1 } } },
        *[{ "ref" => 1 }, { "configuration" => [] }, { "snapshot" => 1 }, { "control" => 1 },
          { "project" => 1 }, { "port" => "3000" }, { "ports" => {} }, { "pid" => "42" },
          { "process_started" => 1 }, { "source_type" => "other" }, { "log_path" => 1 },
          { "compose_file" => 1 }, { "rendered_compose" => 1 }, { "status" => "unknown" }].map do |entry|
          { "worktrees" => { "id" => record.merge("environments" => { "main" => record.fetch("environments").fetch("main").merge(entry) }) } }
        end
      ]
      malformed.each do |value|
        contents = JSON.generate(value)
        File.write(repository.path, contents)
        error = assert_raises(Brunch::CLI::ConfigurationError) { repository.read }
        assert_includes error.message, "Invalid Brunch state"
        assert_equal contents, File.read(repository.path)
      end

      valid = { "worktrees" => { "id" => record },
                "deleted_branches" => { "main" => { "oid" => "oid", "git" => { "pid" => 1, "started" => "today" }, "token" => "token" } } }
      File.write(repository.path, JSON.generate(valid))
      assert_equal valid, repository.read
    end
  end

  def test_worktree_control_cannot_point_outside_trusted_state_root
    Dir.mktmpdir("brunch-state-test") do |root|
      state_root = File.join(root, ".git", "brunch")
      repository = Brunch::StateRepository.new(state_root)
      control = File.join(state_root, "controls", "project")
      FileUtils.mkdir_p(File.dirname(control))
      outside = File.join(root, "user-data")
      FileUtils.mkdir_p(outside)
      File.symlink(outside, control)
      entry = { "source_type" => "worktree", "ref" => "main", "configuration" => {},
                "snapshot" => root, "control" => control, "project" => "project", "port" => 3000, "status" => "stopped" }
      [outside, control, File.join(state_root, "controls", "..", "..", "user-data"), root].each do |target|
        value = { "worktrees" => { "id" => { "path" => root, "environments" => { "main" => entry.merge("control" => target) } } } }
        FileUtils.mkdir_p(state_root)
        File.write(repository.path, JSON.generate(value))
        assert_raises(Brunch::Errors::ConfigurationError) { repository.read }
        assert_path_exists outside
      end
      FileUtils.rm_rf(control)
      value = { "worktrees" => { "id" => { "path" => root, "environments" => { "main" => entry.except("source_type") } } } }
      File.write(repository.path, JSON.generate(value))
      assert_raises(Brunch::Errors::ConfigurationError) { repository.read }
    end
  end
end
