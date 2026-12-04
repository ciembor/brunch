# frozen_string_literal: true

module Brunch
  # Owns the mutable state for one worktree during activation.
  class WorktreeActivationRecord
    def self.reserve_from(data, activation)
      id, path = activation.to_h.fetch_values(:id, :path)
      record = (data["worktrees"] ||= {})[id] ||= { "path" => path, "environments" => {} }
      new(record, data, activation)
    end

    def self.fetch_from(data, activation) = new(data.fetch("worktrees").fetch(activation.id), data, activation)

    def initialize(record, data, activation)
      @record = record
      @data = data
      @activation = activation
    end

    def reserve(port_allocator)
      previous = previous_for
      port = port_for(port_allocator)
      @record["path"] = @activation.path
      [previous, port]
    end

    def previous_for
      current = @record["current"]
      @record.fetch("environments")[current] if current && current != @activation.ref
    end

    def port_for(port_allocator)
      id, manager, config = @activation.to_h.fetch_values(:id, :manager, :config)
      search = PortAllocator::Search.new(id: id, data: @data, manager: manager, base: config.fetch("preferred_port"))
      @record["port"] ||= port_allocator.worktree_port_for(search)
    end

    def mark_starting
      ref, entry = @activation.to_h.fetch_values(:ref, :entry)
      @record.fetch("environments")[ref] = entry
      @record["current"] = ref
    end
  end

  # Persists activation checkpoints under the shared state lock.
  class WorktreeActivationStore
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
        WorktreeActivationRecord.reserve_from(data, activation).reserve(@port_allocator)
      end
    end

    def checkpoint(id, ref, entry)
      with_state_lock { |data| data.fetch("worktrees").fetch(id).fetch("environments")[ref] = entry }
    end

    def record_starting(activation)
      with_state_lock do |data|
        WorktreeActivationRecord.fetch_from(data, activation).mark_starting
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
