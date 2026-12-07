# frozen_string_literal: true

require_relative "../test_helper"
require "bundler"
require "fileutils"
require "open3"
require "tmpdir"
require_relative "../../lib/brunch"

class BundledBridgeTest < Minitest::Test
  def test_git_runs_bridge_without_global_executables_or_bundler_environment
    Dir.mktmpdir("brunch-bundled-bridge") do |directory|
      repo = File.realpath(directory)
      gem_file = Gem::Specification.find_by_name("git-hooks-ext-rb").cache_file
      cache = File.join(repo, "vendor/cache")
      FileUtils.mkdir_p(cache)
      FileUtils.cp(gem_file, cache)
      brunch_dir = File.expand_path("../..", __dir__)
      File.write(File.join(repo, "Gemfile"), <<~GEMFILE)
        source "https://rubygems.org"
        gem "brunch", path: #{brunch_dir.inspect}
      GEMFILE
      bin_dir = File.join(repo, "isolated-bin")
      FileUtils.mkdir_p(bin_dir)
      git_path, = Open3.capture2("which", "git")
      File.symlink(git_path.strip, File.join(bin_dir, "git"))
      File.symlink(Gem.ruby, File.join(bin_dir, "ruby"))
      File.symlink(Gem.bin_path("bundler", "bundle"), File.join(bin_dir, "bundle"))
      Bundler.with_unbundled_env do
        env = { "BUNDLE_PATH" => File.join(repo, "vendor/bundle"), "GIT_CONFIG_NOSYSTEM" => "1",
                "GIT_CONFIG_GLOBAL" => File::NULL, "PATH" => "#{bin_dir}:/usr/bin:/bin", "HOME" => repo }
        run!(env, repo, "bundle", "install", "--local")
        run!(env, repo, "git", "init", "-q")
        run!(env, repo, "git", "config", "user.name", "Brunch test")
        run!(env, repo, "git", "config", "user.email", "test@example.com")
        run!(env, repo, "git", "commit", "--allow-empty", "-qm", "initial")
        run!(env, repo, "bundle", "exec", "brunch", "install")
        hook = File.join(repo, ".git/hooks/branch-created")
        File.write(hook, <<~'HOOK')
          #!/bin/sh
          printf '%s\n' "$1" >> event-log
        HOOK
        FileUtils.chmod(0o755, hook)
        isolated = env.merge("PATH" => "#{bin_dir}:/usr/bin:/bin", "BUNDLE_PATH" => nil,
                             "BUNDLE_GEMFILE" => nil, "RUBYOPT" => nil)
        other_repo = File.join(repo, "other-repo")
        run!(isolated, repo, "git", "init", "-q", other_repo)
        run!(isolated, other_repo, File.join(repo, ".local/bin/ghe"), "worktree", "list")
        run!(isolated, repo, "git", "branch", "bundled")
        assert_equal "bundled\n", File.read(File.join(repo, "event-log"))
      end
    end
  end

  private

  def run!(env, directory, *command)
    output, status = Open3.capture2e(env, *command, chdir: directory)
    assert status.success?, "#{command.join(' ')} failed: #{output}"
  end
end
