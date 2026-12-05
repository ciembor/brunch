# frozen_string_literal: true

module Brunch
  module Git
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
        output, success = Brunch::Git::Repository.capture_git(["reflog", "show", "--format=%H %gs", new_ref])
        @missing_reflog ||= !success
        success && Brunch::Git::Repository.reflog_renamed?(output, Repository::BranchRename.new(old_ref: @old_ref, old_oid: @old_oid, new_ref: new_ref))
      end
    end
  end
end
