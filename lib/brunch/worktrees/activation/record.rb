# frozen_string_literal: true

module Brunch
  module Worktrees
    module Activation
      # Owns the mutable state for one worktree during activation.
      class Record
        def self.reserve_from(data, activation)
          record = (data["worktrees"] ||= {})[activation.id] ||= { "path" => activation.path, "environments" => {} }
          new(record, data, activation)
        end

        def self.fetch_from(data, activation) = new(data.fetch("worktrees").fetch(activation.id), data, activation)

        def initialize(record, data, activation)
          @record = record
          @data = data
          @activation = activation
        end

        def reserve(port_allocator)
          reserve_with_port(port_for(port_allocator))
        end

        def reserve_with_port(port)
          previous = previous_for
          worktree.reserve_port!(port)
          worktree.record_path!(@activation.path)
          [previous, worktree.port]
        end

        def previous_for
          current = @record["current"]
          worktree.current_entry if current && current != @activation.ref
        end

        def port_for(port_allocator)
          record = worktree
          saved = record.port
          return saved if saved

          search = Brunch::Ports::Search.new(id: @activation.id, data: @data, manager: @activation.manager,
                                             base: @activation.config.fetch("preferred_port"))
          record.reserve_port!(port_allocator.worktree_port_for(search))
        end

        def mark_starting
          worktree.mark_starting!(@activation.ref, @activation.entry)
        end

        def worktree = Brunch::State::WorktreeRecord.new(@record)
      end
    end
  end
end
