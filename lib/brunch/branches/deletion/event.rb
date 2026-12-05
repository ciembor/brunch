# frozen_string_literal: true

require "json"

module Brunch
  module Branches
    module Deletion
      # Carries deletion-hook details into the state queue.
      class Event
        attr_reader :ref, :oid, :git, :token

        def initialize(ref:, oid:, git:, token:)
          @ref = ref.dup.freeze
          @oid = oid.dup.freeze
          @git = git && JSON.parse(JSON.generate(git), freeze: true)
          @token = token&.dup&.freeze
          freeze
        end

        def ==(other) = other.instance_of?(self.class) && [ref, oid, git, token] == [other.ref, other.oid, other.git, other.token]
        alias eql? ==

        def hash = [self.class, ref, oid, git, token].hash

        def payload = git ? { "oid" => oid, "git" => git, "token" => token } : oid

        def enqueue_in(data) = (data["deleted_branches"] ||= {})[ref] = payload

        def queue_in(data)
          return false unless Brunch::Branches::EnvironmentStore.any?(data, ref)

          enqueue_in(data)
          true
        end
      end
    end
  end
end
