# frozen_string_literal: true

require_relative "../../test_helper"
require "tmpdir"
require_relative "../../../lib/brunch"

require "stringio"

class GitRepositoryTest < Minitest::Test
  def test_git_failure_archive_failure_and_color
    Dir.mktmpdir("brunch-git-test") do |root|
      git_repository = Brunch::GitRepository.new
      failure = Object.new
      failure.define_singleton_method(:success?) { false }
      Open3.stub(:capture2, ["", failure]) do
        assert_raises(Brunch::Errors::OperationError) { git_repository.git_output("rev-parse", "HEAD") }
      end
      assert system("git", "-C", root, "init", "--quiet")
      Dir.chdir(root) do
        Open3.stub(:pipeline, [failure]) do
          destination = File.join(git_repository.state_root(git_repository.root), "controls", "project")
          assert_raises(Brunch::Errors::OperationError) { git_repository.archive_ref("HEAD", destination) }
        end
      end
      fake_stdout = StringIO.new
      fake_stdout.define_singleton_method(:tty?) { true }
      original = $stdout
      $stdout = fake_stdout
      assert_equal "\e[32mactive\e[0m", Brunch::TerminalColor.color("active", 32)
    ensure
      $stdout = original if original
    end
  end

  def test_archive_rejects_paths_outside_control_directory_and_symlinks
    Dir.mktmpdir("brunch-git-test") do |root|
      assert system("git", "-C", root, "init", "--quiet")
      outside = File.join(root, "user-data")
      FileUtils.mkdir_p(outside)
      File.write(File.join(outside, "keep"), "safe")
      repository = Brunch::GitRepository.new
      Dir.chdir(root) do
        assert_raises(Brunch::Errors::OperationError) { repository.archive_ref("HEAD", outside) }
        assert_path_exists File.join(outside, "keep")
        controls = File.join(root, ".git", "brunch", "controls")
        FileUtils.mkdir_p(controls)
        File.symlink(outside, File.join(controls, "project"))
        assert_raises(Brunch::Errors::OperationError) { repository.archive_ref("HEAD", File.join(controls, "project")) }
        assert_path_exists File.join(outside, "keep")
        refute Brunch::GitRepository.valid_control_path?(nil, File.join(root, ".git", "brunch"))
        File.stub(:realpath, ->(_path) { raise Errno::ELOOP }) do
          refute Brunch::GitRepository.valid_control_path?(File.join(controls, "other"), File.join(root, ".git", "brunch"))
        end
        linked_root = File.join(root, "linked-brunch")
        File.symlink(File.join(root, ".git", "brunch"), linked_root)
        refute Brunch::GitRepository.valid_control_path?(File.join(linked_root, "controls", "other"), linked_root)
      end
    end
  end

  def test_control_root_requires_a_git_repository
    Dir.mktmpdir("brunch-git-test") do |root|
      Dir.chdir(root) do
        assert_raises(Brunch::Errors::OperationError) do
          Brunch::GitRepository.state_root_for_worktree(File.join(root, "missing"))
        end
      end
    end
  end
end
