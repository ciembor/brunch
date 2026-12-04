# frozen_string_literal: true

module Brunch
  module Branches
    module Deletion
      # Tracks one settlement attempt across the branch lock.
      SettlementRequest = Struct.new(:ref, :token, :deletion) do
        def valid? = deletion.value && (token.nil? || deletion.token == token)

        def clear_from(data) = deletion.clear_from(data)

        def target(git_repository) = git_repository.deleted_branch_target(ref, deletion.oid)
      end
    end
  end
end
