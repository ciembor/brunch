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
          [record && Brunch::State::WorktreeRecord.new(record).entry(activation.ref), record&.[]("current")]
        end

        def reserve(activation)
          loop do
            result = reserve_snapshot(activation)
            return result unless result.equal?(Brunch::State::Repository::NO_WRITE)
          end
        end

        # :reek:TooManyStatements
        def reserve_snapshot(activation)
          snapshot = @state_repository.read
          id = activation.id
          saved_port = snapshot.fetch("worktrees", {})[id]&.[]("port")
          port = saved_port || @port_allocator.worktree_port_for(
            Brunch::Ports::Search.new(id: id, data: snapshot, manager: activation.manager,
                                      base: activation.config.fetch("preferred_port"))
          )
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
          with_state_lock { |data| Brunch::State::WorktreeRecord.new(data.fetch("worktrees").fetch(id)).replace_environment!(ref, entry) }
        end

        def record_starting(activation)
          with_state_lock do |data|
            Record.fetch_from(data, activation).mark_starting
          end
        end

        # :reek:FeatureEnvy
        def record_running(activation)
          id = activation.id
          ref = activation.ref
          entry = activation.entry
          with_state_lock do |data|
            Brunch::State::WorktreeRecord.new(data.fetch("worktrees").fetch(id)).environment(ref).mark_running!(entry)
          end
        end

        # :reek:FeatureEnvy
        def record_current(activation)
          id = activation.id
          ref = activation.ref
          with_state_lock { |data| Brunch::State::WorktreeRecord.new(data.fetch("worktrees").fetch(id)).mark_current!(ref) }
        end

        # :reek:FeatureEnvy
        def record_previous_stopped(activation)
          id = activation.id
          previous = activation.previous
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
