# frozen_string_literal: true

require "digest"
require "fileutils"
require "open3"

module Brunch
  module Git
    # Owns Git queries and the committed control copy for each environment.
    class Repository
      # Records a branch rename inspected through the reflog.
      class BranchRename
        attr_reader :old_ref, :old_oid, :new_ref

        def initialize(old_ref:, old_oid:, new_ref:)
          @old_ref = old_ref.dup.freeze
          @old_oid = old_oid&.dup&.freeze
          @new_ref = new_ref.dup.freeze
          freeze
        end

        def ==(other) = other.instance_of?(self.class) && [old_ref, old_oid, new_ref] == [other.old_ref, other.old_oid, other.new_ref]
        alias eql? ==

        def hash = [self.class, old_ref, old_oid, new_ref].hash
      end

      def git_output(*arguments)
        self.class.capture_git!(arguments, "Git command failed: git #{arguments.join(' ')}").strip
      end

      def root = @root ||= git_output("rev-parse", "--show-toplevel")

      def state_root(root)
        common_dir = git_output("rev-parse", "--git-common-dir")
        File.join(File.expand_path(common_dir, root), "brunch")
      end

      def self.state_root_for_worktree(path)
        common_dir = common_git_directory(path) || common_git_directory(Dir.pwd)
        raise Brunch::Runtime::Errors::OperationError, "Could not identify the Brunch control root." unless common_dir

        File.join(common_dir, "brunch")
      end

      def self.common_git_directory(path)
        output, status = Open3.capture2("git", "-C", path, "rev-parse", "--git-common-dir", err: File::NULL)
        File.expand_path(output.strip, path) if status.success?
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

      # :reek:TooManyStatements
      def archive_ref(ref, destination)
        control_root = state_root(root)
        self.class.validate_control_path!(destination, control_root)
        FileUtils.rm_rf(destination)
        FileUtils.mkdir_p(destination)
        environment = { "LC_ALL" => "C", "LANG" => "C" }
        statuses = Open3.pipeline([environment, "git", "archive", "--format=tar", ref],
                                  [environment, "tar", "-x", "-C", destination])
        raise Brunch::Runtime::Errors::OperationError, "Could not create a control copy for #{ref}." unless statuses.all?(&:success?)
      end

      # :reek:TooManyStatements
      # rubocop:disable-next Metrics/CyclomaticComplexity
      def self.valid_control_path?(path, state_root)
        return false unless path.is_a?(String)

        root = File.expand_path(state_root)
        target = File.expand_path(path)
        parent = File.join(root, "controls")
        return false unless File.dirname(target) == parent && path == target
        return false if File.symlink?(root) || File.symlink?(parent) || File.symlink?(target)

        !File.exist?(parent) || File.realpath(parent) == File.join(File.realpath(root), "controls")
      rescue Errno::ENOENT, Errno::ENOTDIR, Errno::ELOOP
        false
      end

      def self.validate_control_path!(path, state_root)
        return if valid_control_path?(path, state_root)

        raise Brunch::Runtime::Errors::OperationError, "Unsafe Brunch control path: #{path.inspect}."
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
        raise Brunch::Runtime::Errors::OperationError, message unless success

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
end
