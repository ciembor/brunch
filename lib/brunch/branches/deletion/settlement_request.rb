# frozen_string_literal: true

module Brunch
  module Branches
    module Deletion
      # Tracks one settlement attempt across the branch lock.
      class SettlementRequest
        attr_reader :ref, :token, :deletion

        def initialize(ref:, token:, deletion: nil)
          @ref = ref.dup.freeze
          @token = token&.dup&.freeze
          @deletion = deletion
          freeze
        end

        def ==(other) = other.instance_of?(self.class) && [ref, token, deletion] == [other.ref, other.token, other.deletion]
        alias eql? ==

        def hash = [self.class, ref, token, deletion].hash

        def with_deletion(deletion) = self.class.new(ref: ref, token: token, deletion: deletion)

        def valid? = deletion.value && (token.nil? || deletion.token == token)

        def clear_from(data) = deletion.clear_from(data)

        def target(git_repository) = git_repository.deleted_branch_target(ref, deletion.oid)
      end
    end
  end
end
