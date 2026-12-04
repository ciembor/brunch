# frozen_string_literal: true

module Brunch
  module Worktrees
    module Activation
      # Runs the manager steps after a worktree has reserved its state and port.
      class Flow
        # The flow needs each collaborator for a distinct activation step.
        # :reek:LongParameterList
        def initialize(state_root:, git_repository:, manager_factory:, activation_store:, compose_renderer:, reporter:)
          @state_root = state_root
          @git_repository = git_repository
          @manager_factory = manager_factory
          @store = activation_store
          @renderer = compose_renderer
          @reporter = reporter
        end

        def replace(activation)
          reset_existing(activation)
          activation.entry = prepare_entry(activation)
          start_entry(activation)
        end

        def resume_existing(activation)
          existing = activation.existing
          return false unless existing && existing["snapshot"] == activation.path

          status = @manager_factory.build(existing.fetch("configuration")).status(existing)
          resume_observed(activation, status)
        end

        def resume_observed(activation, status)
          return resume_stopped(activation) if status == "stopped" ||
                                               (status == "unknown" && activation.existing["status"] == "stopped")

          unless status == "running"
            raise Brunch::Runtime::Errors::OperationError,
                  "Cannot safely activate #{activation.ref}: manager status is #{status}."
          end

          @store.record_current(activation)
          completed_resume(activation)
        end

        def resume_stopped(activation)
          return false unless activation.resumable?

          @store.record_current(activation)
          return completed_resume(activation) if resume_manager(activation)

          @reporter.warning("Could not resume #{activation.ref}; recreating its environment.")
          false
        end

        private

        def resume_manager(activation)
          existing, id, ref = activation.to_h.fetch_values(:existing, :id, :ref)
          manager = @manager_factory.build(existing.fetch("configuration"))
          manager.resume(existing) { |started| @store.checkpoint(id, ref, started) }
        end

        def completed_resume(activation)
          existing, ref, path = activation.to_h.fetch_values(:existing, :ref, :path)
          activation.entry = existing
          @store.record_running(activation)
          @reporter.notice("Resumed #{ref} in #{path} at http://127.0.0.1:#{existing.fetch('port')}")
          true
        end

        def reset_existing(activation)
          existing, path = activation.to_h.fetch_values(:existing, :path)
          return unless existing

          manager = @manager_factory.build(existing.fetch("configuration"))
          raise Brunch::Runtime::Errors::OperationError, "Could not reset environment for #{path}." unless manager.reset(existing)
        end

        def prepare_entry(activation)
          entry = build_entry(activation)
          prepare_manager(activation, entry)
        end

        def prepare_manager(activation, entry)
          config, manager, path = activation.to_h.fetch_values(:config, :manager, :path)
          auto_ports = config.fetch("ports") == "auto"
          prepare_environment!(activation, entry)
          auto_ports ? @renderer.render(path, entry, manager) : entry
        end

        def prepare_environment!(activation, entry)
          config, manager, path = activation.to_h.fetch_values(:config, :manager, :path)
          auto_ports = config.fetch("ports") == "auto"
          return if manager.prepare_environment(entry, auto_ports: auto_ports)

          raise Brunch::Runtime::Errors::OperationError, "Could not prepare environment for #{path}."
        end

        def build_entry(activation)
          path, ref, head, port, config = activation.to_h.fetch_values(:path, :ref, :head, :port, :config)
          project = activation.project
          control = control_for(activation, project)
          @git_repository.archive_ref(head, control)
          { "source_type" => "worktree", "snapshot" => path, "control" => control,
            "ref" => ref, "head" => head, "port" => port, "project" => project,
            "compose_file" => config.fetch("compose_file"), "configuration" => config, "status" => "starting" }
        end

        def control_for(activation, project)
          existing = activation.to_h.fetch(:existing)
          existing&.fetch("control") || File.join(@state_root, "controls", project)
        end

        def start_entry(activation)
          @store.record_starting(activation)
          start_manager(activation)
          @store.record_running(activation)
          @reporter.notice("Started #{activation.ref} in #{activation.path} at http://127.0.0.1:#{activation.entry.fetch('port')}")
        end

        def start_manager(activation)
          id, ref, path, manager, entry = activation.to_h.fetch_values(:id, :ref, :path, :manager, :entry)
          raise Brunch::Runtime::Errors::OperationError, "Could not create environment for #{path}." unless manager.create(entry)
          return if manager.start(entry) { |started| @store.checkpoint(id, ref, started) }

          raise Brunch::Runtime::Errors::OperationError, "Could not start environment for #{path}."
        end
      end
    end
  end
end
