# frozen_string_literal: true

require "digest"

module Brunch
  # Creates and resumes one worktree environment.
  class WorktreeActivator
    Activation = Struct.new(:id, :path, :ref, :head, :config, :manager, :existing, :current_ref, :previous,
                            :port, :force, :entry, keyword_init: true) do
      def reserve(store)
        self.previous, self.port = store.reserve(self)
        previous
      end

      def resumable? = existing && existing["snapshot"] == path && existing["status"] != "starting"

      def project = existing&.fetch("project") || "brunch-#{id[0, 12]}-#{Digest::SHA256.hexdigest(ref)[0, 12]}"
    end

    def initialize(services)
      @services = services
    end

    def render_compose_ports(path, entry, manager)
      compose_renderer.render(path, entry, manager)
    end

    def worktree_activate(path, force: false)
      path = File.realpath(path)
      id = @services.git_repository.worktree_identity(path)
      @services.state_repository.with_worktree_lock(id) { activate_locked(activation_for(id, path, force)) }
    end

    def activation_for(id, path, force)
      ref, head = @services.git_repository.worktree_ref(path)
      config = @services.configuration.load(path)
      manager = @services.manager_factory.build(config)
      raise Errors::OperationError, "#{config.fetch('manager')} is unavailable." unless manager.available?

      Activation.new(id: id, path: path, ref: ref, head: head, config: config, manager: manager, force: force)
    end

    def activate_locked(activation)
      activation.existing, activation.current_ref = activation_store.state(activation)
      return if already_running?(activation)

      reserve_and_stop(activation)
      return if !activation.force && activation_flow.resume_existing(activation)

      activation_flow.replace(activation)
    end

    def reserve_and_stop(activation)
      previous = activation.reserve(activation_store)
      stop_previous(activation) if previous
    end

    def already_running?(activation)
      activation => { existing:, force:, path:, current_ref:, ref: }
      return false unless existing

      snapshot, status, config = existing.values_at("snapshot", "status", "configuration")
      !force && snapshot == path && status == "running" &&
        current_ref == ref && @services.manager_factory.build(config).status(existing) != "stopped"
    end

    private

    def stop_previous(activation)
      activation => { previous:, path: }
      manager = @services.manager_factory.build(previous.fetch("configuration"))
      raise Errors::OperationError, "Could not stop previous environment for #{path}." unless manager.stop(previous)

      activation_store.record_previous_stopped(activation)
    end

    def compose_renderer
      @compose_renderer ||= ComposeRenderer.new(@services.state_repository, @services.port_allocator, @services.git_repository)
    end

    def activation_store = @activation_store ||= WorktreeActivationStore.new(@services)

    def activation_flow = @activation_flow ||= WorktreeActivationFlow.new(@services, activation_store, compose_renderer)
  end
end
