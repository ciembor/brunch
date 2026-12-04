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

        # :reek:FeatureEnvy
        def state(activation)
          record = @state_repository.read.fetch("worktrees", {})[activation.id]
          [record&.fetch("environments", {})&.[](activation.ref), record&.[]("current")]
        end

        def reserve(activation)
          loop do
            result = reserve_snapshot(activation)
            return result unless result.equal?(Brunch::State::Repository::NO_WRITE)
          end
        end

        def reserve_snapshot(activation)
          snapshot = @state_repository.read
          saved_port = snapshot.fetch("worktrees", {})[activation.id]&.[]("port")
          port = Record.reserve_from(snapshot, activation).port_for(@port_allocator)
          with_state_lock { |data| commit_reservation(data, activation, port, saved_port) }
        end

        # A saved port conflict is an error; a newly selected port can be retried.
        # :reek:ControlParameter
        # :reek:LongParameterList
        def commit_reservation(data, activation, port, saved_port)
          others = data.fetch("worktrees", {}).except(activation.id)
          if @port_allocator.reserved_ports("worktrees" => others).include?(port)
            raise Brunch::Runtime::Errors::OperationError, "Port #{port} is already reserved by another worktree." if saved_port

            return Brunch::State::Repository::NO_WRITE
          end

          Record.reserve_from(data, activation).reserve_with_port(port)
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
          with_state_lock do |data|
            Brunch::State::WorktreeRecord.new(data.fetch("worktrees").fetch(id)).environment(ref).mark_running!(entry)
          end
        end

        def record_current(activation)
          id, ref = activation.to_h.fetch_values(:id, :ref)
          with_state_lock { |data| Brunch::State::WorktreeRecord.new(data.fetch("worktrees").fetch(id)).mark_current!(ref) }
        end

        def record_previous_stopped(activation)
          previous, id = activation.to_h.fetch_values(:previous, :id)
          with_state_lock do |data|
            Brunch::State::WorktreeRecord.new(data.fetch("worktrees").fetch(id)).environment(previous.fetch("ref")).mark_stopped!
          end
        end

        private

        private :reserve_snapshot, :commit_reservation

        def with_state_lock(&) = @state_repository.with_state_lock(&)
      end
    end
  end
end
