# frozen_string_literal: true

require "digest"
require "fileutils"
require "open3"

module Brunch
  # Owns Git queries and the committed control copy for each environment.
  class GitRepository
    def git_output(*arguments)
      output, status = Open3.capture2("git", *arguments)
      abort "Git command failed: git #{arguments.join(' ')}" unless status.success?

      output.strip
    end

    def root = @root ||= git_output("rev-parse", "--show-toplevel")

    def state_root(root)
      common_dir = git_output("rev-parse", "--git-common-dir")
      File.join(File.expand_path(common_dir, root), "brunch")
    end

    def worktree_identity(path)
      git_dir, status = Open3.capture2("git", "-C", path, "rev-parse", "--absolute-git-dir")
      abort "Not a Git worktree: #{path}" unless status.success?
      Digest::SHA256.hexdigest(File.realpath(git_dir.strip))[0, 16]
    end

    def canonical_worktree_path(path)
      File.join(File.realpath(File.dirname(path)), File.basename(path))
    rescue Errno::ENOENT
      File.expand_path(path)
    end

    def worktree_ref(path)
      branch, status = Open3.capture2("git", "-C", path, "symbolic-ref", "--quiet", "--short", "HEAD")
      head, head_status = Open3.capture2("git", "-C", path, "rev-parse", "HEAD")
      abort "Worktree has no commit: #{path}" unless head_status.success?
      [status.success? ? branch.strip : "detached-#{head.strip[0, 12]}", head.strip]
    end

    def archive_ref(ref, destination)
      FileUtils.rm_rf(destination)
      FileUtils.mkdir_p(destination)
      environment = { "LC_ALL" => "C", "LANG" => "C" }
      statuses = Open3.pipeline([environment, "git", "archive", "--format=tar", ref],
                                [environment, "tar", "-x", "-C", destination])
      abort "Could not create a control copy for #{ref}." unless statuses.all?(&:success?)
    end

    def worktree_paths
      output, status = Open3.capture2("git", "worktree", "list", "--porcelain", "-z")
      abort "Could not list Git worktrees." unless status.success?
      output.split("\0").filter_map do |field|
        canonical_worktree_path(field.delete_prefix("worktree ")) if field.start_with?("worktree ")
      end
    end

    def local_branch_refs
      output, status = Open3.capture2("git", "for-each-ref", "--format=%(refname)", "refs/heads")
      abort "Could not inspect local branches." unless status.success?

      output.lines.map(&:strip)
    end

    def renamed_branch(old_ref, old_oid, refs)
      missing_reflog = false
      full_ref = refs.find do |new_ref|
        output, status = Open3.capture2("git", "reflog", "show", "--format=%H %gs", new_ref)
        missing_reflog ||= !status.success?
        status.success? && output.lines.any? do |line|
          oid, message = line.split(" ", 2)
          (old_oid.nil? || oid == old_oid) && message.to_s.strip == "Branch: renamed refs/heads/#{old_ref} to #{new_ref}"
        end
      end
      return full_ref.delete_prefix("refs/heads/") if full_ref

      :unknown if missing_reflog
    end
  end
end
