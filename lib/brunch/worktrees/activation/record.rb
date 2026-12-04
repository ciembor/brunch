# frozen_string_literal: true

module Brunch
  module Worktrees
    module Activation
      # Owns the mutable state for one worktree during activation.
      class Record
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
          search = Brunch::Ports::Search.new(id: id, data: @data, manager: manager, base: config.fetch("preferred_port"))
          @record["port"] ||= port_allocator.worktree_port_for(search)
        end

        def mark_starting
          ref, entry = @activation.to_h.fetch_values(:ref, :entry)
          @record.fetch("environments")[ref] = entry
          @record["current"] = ref
        end
      end
    end
  end
end
