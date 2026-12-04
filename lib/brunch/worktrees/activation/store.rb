# frozen_string_literal: true

module Brunch
  module Worktrees
    module Activation
      # Persists activation checkpoints under the shared state lock.
      class Store
        def initialize(state_repository:, port_allocator:)
          @state_repository = state_repository
          @port_allocator = port_allocator
        end

        def state(activation)
          id, ref = activation.to_h.fetch_values(:id, :ref)
          with_state_lock do |data|
            record = data.fetch("worktrees", {})[id]
            [record&.fetch("environments", {})&.[](ref), record&.[]("current")]
          end
        end

        def reserve(activation)
          with_state_lock do |data|
            Record.reserve_from(data, activation).reserve(@port_allocator)
          end
        end

        def checkpoint(id, ref, entry)
          with_state_lock { |data| data.fetch("worktrees").fetch(id).fetch("environments")[ref] = entry }
        end

        def record_starting(activation)
          with_state_lock do |data|
            Record.fetch_from(data, activation).mark_starting
          end
        end

        def record_running(activation)
          id, ref, entry = activation.to_h.fetch_values(:id, :ref, :entry)
          with_state_lock { |data| data.fetch("worktrees").fetch(id).fetch("environments")[ref] = entry.merge("status" => "running") }
        end

        def record_current(activation)
          id, ref = activation.to_h.fetch_values(:id, :ref)
          with_state_lock { |data| data.fetch("worktrees").fetch(id)["current"] = ref }
        end

        def record_previous_stopped(activation)
          previous, id = activation.to_h.fetch_values(:previous, :id)
          with_state_lock do |data|
            data.fetch("worktrees").fetch(id).fetch("environments").fetch(previous.fetch("ref"))["status"] = "stopped"
          end
        end

        private

        def with_state_lock(&) = @state_repository.with_state_lock(&)

        def read = @state_repository.read
      end
    end
  end
end
