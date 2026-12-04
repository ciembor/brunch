# frozen_string_literal: true

require "digest"
require "fileutils"
require "open3"
require_relative "errors"

module Brunch
  # Owns Git queries and the committed control copy for each environment.
  class GitRepository
    BranchRename = Struct.new(:old_ref, :old_oid, :new_ref)

    # Tracks missing reflogs while looking for a Git branch rename.
    class BranchRenameSearch
      def initialize(old_ref, old_oid)
        @old_ref = old_ref
        @old_oid = old_oid
        @missing_reflog = false
      end

      def find(refs)
        full_ref = refs.find { |new_ref| renamed?(new_ref) }
        return full_ref.delete_prefix("refs/heads/") if full_ref

        :unknown if @missing_reflog
      end

      def renamed?(new_ref)
        output, success = GitRepository.capture_git(["reflog", "show", "--format=%H %gs", new_ref])
        @missing_reflog ||= !success
        success && GitRepository.reflog_renamed?(output, BranchRename.new(@old_ref, @old_oid, new_ref))
      end
    end

    def git_output(*arguments)
      self.class.capture_git!(arguments, "Git command failed: git #{arguments.join(' ')}").strip
    end

    def root = @root ||= git_output("rev-parse", "--show-toplevel")

    def state_root(root)
      common_dir = git_output("rev-parse", "--git-common-dir")
      File.join(File.expand_path(common_dir, root), "brunch")
    end

    def worktree_identity(path)
      git_dir = self.class.capture_git!(["-C", path, "rev-parse", "--absolute-git-dir"], "Not a Git worktree: #{path}")

      Digest::SHA256.hexdigest(File.realpath(git_dir.strip))[0, 16]
    end

    def canonical_worktree_path(path)
      self.class.canonical_worktree_path(path)
    end

    def self.canonical_worktree_path(path)
      File.join(File.realpath(File.dirname(path)), File.basename(path))
    rescue Errno::ENOENT
      File.expand_path(path)
    end

    def worktree_ref(path)
      self.class.worktree_ref(path)
    end

    def archive_ref(ref, destination)
      FileUtils.rm_rf(destination)
      FileUtils.mkdir_p(destination)
      environment = { "LC_ALL" => "C", "LANG" => "C" }
      statuses = Open3.pipeline([environment, "git", "archive", "--format=tar", ref],
                                [environment, "tar", "-x", "-C", destination])
      raise Errors::OperationError, "Could not create a control copy for #{ref}." unless statuses.all?(&:success?)
    end

    def worktree_paths
      output = self.class.capture_git!(["worktree", "list", "--porcelain", "-z"], "Could not list Git worktrees.")

      output.split("\0").filter_map do |field|
        canonical_worktree_path(field.delete_prefix("worktree ")) if field.start_with?("worktree ")
      end
    end

    def local_branch_refs
      output = self.class.capture_git!(["for-each-ref", "--format=%(refname)", "refs/heads"], "Could not inspect local branches.")

      output.lines.map(&:strip)
    end

    def renamed_branch(old_ref, old_oid, refs)
      self.class.renamed_branch(old_ref, old_oid, refs)
    end

    def deleted_branch_target(ref, oid)
      refs = local_branch_refs
      return :present if refs.include?("refs/heads/#{ref}")

      renamed_branch(ref, oid, refs)
    end

    def self.renamed_branch(old_ref, old_oid, refs)
      BranchRenameSearch.new(old_ref, old_oid).find(refs)
    end

    def self.worktree_ref(path)
      branch = branch_name(path)
      head = capture_git!(["-C", path, "rev-parse", "HEAD"], "Worktree has no commit: #{path}").strip
      [branch || "detached-#{head[0, 12]}", head]
    end

    def self.branch_name(path)
      branch, attached = capture_git(["-C", path, "symbolic-ref", "--quiet", "--short", "HEAD"])
      branch.strip if attached
    end

    def self.capture_git(arguments)
      output, status = Open3.capture2("git", *arguments)
      [output, status.success?]
    end

    def self.capture_git!(arguments, message)
      output, success = capture_git(arguments)
      raise Errors::OperationError, message unless success

      output
    end

    def self.reflog_renamed?(output, rename)
      output.lines.any? do |line|
        oid, message = line.split(" ", 2)
        old_oid = rename.old_oid
        (old_oid.nil? || oid == old_oid) &&
          message.to_s.strip == "Branch: renamed refs/heads/#{rename.old_ref} to #{rename.new_ref}"
      end
    end
  end
end
