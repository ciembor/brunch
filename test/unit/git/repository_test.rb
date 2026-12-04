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
      Open3.stub(:pipeline, [failure]) do
        assert_raises(Brunch::Errors::OperationError) { git_repository.archive_ref("HEAD", File.join(root, "control")) }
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
end
