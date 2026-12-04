# frozen_string_literal: true

module Brunch
  # Carries deletion-hook details into the state queue.
  BranchDeletionEvent = Struct.new(:ref, :oid, :git, :token) do
    def payload = git ? { "oid" => oid, "git" => git, "token" => token } : oid

    def enqueue_in(data) = (data["deleted_branches"] ||= {})[ref] = payload

    def queue_in(data)
      return false unless BranchEnvironmentStore.any?(data, ref)

      enqueue_in(data)
      true
    end
  end
end
