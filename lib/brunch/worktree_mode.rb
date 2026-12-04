# frozen_string_literal: true

module Brunch
  # Formats published Compose ports for terminal output.
  module PortDescription
    module_function

    def label(entry)
      mappings = Array(entry["ports"])
      return entry.fetch("port").to_s if mappings.empty?

      mappings.map { |mapping| compact(mapping) }.join(", ")
    end

    def compact(mapping)
      "#{mapping.fetch('service')}:#{mapping.fetch('target')}/#{mapping.fetch('protocol')}→#{mapping.fetch('host')}"
    end

    def detail(mapping)
      "#{mapping.fetch('service')}:#{mapping.fetch('target')}/#{mapping.fetch('protocol')} → 127.0.0.1:#{mapping.fetch('host')}"
    end
  end

  module WorktreeMode
    PortDiagnostics = Struct.new(:ports) do
      def checks
        {
          "Unique ports" => ports.uniq.size == ports.size,
          "Port range" => ports.all? { |port| Configuration::PORT_RANGE.cover?(port) }
        }
      end
    end

    def worktree_manager(entry) = build_manager(entry.fetch("configuration"))

    def current_worktree_entry(data, path = repo_root)
      state_repository.current_worktree_entry(git_repository.worktree_identity(path), data)
    end

    def render_compose_ports(path, entry, manager) = compose_renderer.render(path, entry, manager)

    def worktree_activate(path, force: false) = environment_lifecycle.worktree_activate(path, force: force)

    def worktree_stop(path) = environment_lifecycle.worktree_stop(path)

    def worktree_remove(path) = environment_lifecycle.worktree_remove(path)

    def worktree_move(old_path, new_path) = environment_lifecycle.worktree_move(old_path, new_path)

    def worktree_repair(path) = environment_lifecycle.worktree_repair(path)

    def worktree_cleanup = environment_lifecycle.worktree_cleanup

    def record_deleted_branch(ref, oid) = branch_reconciler.record_deleted_branch(ref, oid)

    def reconcile_deleted_branches = branch_reconciler.reconcile_deleted_branches

    def settle_deleted_branch(ref, token = nil) = branch_reconciler.settle_deleted_branch(ref, token)

    def reconcile_missing_branches = branch_reconciler.reconcile_missing_branches

    def local_branch_refs = branch_reconciler.local_branch_refs

    def renamed_branch(old_ref, oid, refs) = branch_reconciler.renamed_branch(old_ref, oid, refs)

    def rename_branch_environments(old_ref, new_ref, replace_existing: false)
      branch_reconciler.rename_branch_environments(old_ref, new_ref, replace_existing: replace_existing)
    end

    def remove_branch_environments(ref) = branch_reconciler.remove_branch_environments(ref)

    def worktree_command(arguments)
      case arguments
      in ["worktree-event", "worktree-created", path, *_]
        activate_if_directory(path)
      in ["worktree-event", "worktree-removed" | "worktree-pruned", path, *_]
        worktree_remove(path)
      in ["worktree-event", "worktree-moved", old_path, new_path, *_]
        worktree_move(old_path, new_path)
      in ["worktree-event", "worktree-repaired", path, *_]
        repair_if_directory(path)
      in ["activate"] then activate_current_worktree
      in ["restart"] then worktree_activate(repo_root, force: true)
      in ["start", ref]
        raise Errors::OperationError, "Start the checked-out branch from its worktree." unless ref == worktree_ref(repo_root).first

        activate_current_worktree
      in ["stop"] then worktree_stop(repo_root)
      in ["branch-deleted", ref, oid] then record_deleted_branch(ref, oid)
      in ["branch-settled", ref, token] then settle_deleted_branch(ref, token)
      in ["cleanup"] | ["register", _] then worktree_cleanup
      in ["status"] then worktree_status
      in ["list"] | ["ports"] then worktree_ports
      in ["watch"] then worktree_watch
      in ["port"] then worktree_port
      in ["port", service, target] then worktree_port(service, target)
      in ["logs", *arguments] then worktree_logs(arguments)
      in ["run", "--", *command] if !command.empty? then worktree_run(command)
      in ["doctor"] then worktree_doctor
      else
        warn "Usage: brunch {activate|start <current-ref>|stop|restart|status|list|ports|watch|" \
             "port [service container-port]|logs [args]|run -- <cmd>|doctor|cleanup}"
        return 64
      end
      0
    end

    def activate_if_directory(path)
      worktree_activate(path) if File.directory?(path)
    end

    def repair_if_directory(path)
      worktree_repair(path) if File.directory?(path)
    end

    def activate_current_worktree
      worktree_activate(repo_root)
    end

    def with_state_lock(&) = state_repository.with_state_lock(&)

    def with_worktree_lock(id, &) = state_repository.with_worktree_lock(id, &)

    def worktree_identity(path) = git_repository.worktree_identity(path)

    def canonical_worktree_path(path) = git_repository.canonical_worktree_path(path)

    def worktree_ref(path) = git_repository.worktree_ref(path)

    def reserved_ports(data) = port_allocator.reserved_ports(data)

    def assigned_ports(data) = port_allocator.assigned_ports(data)

    def worktree_paths = git_repository.worktree_paths

    def worktree_status
      data = state
      record, current = current_worktree_entry(data)
      return puts "No Brunch environment in this worktree." unless current

      puts "#{current.fetch('ref')} (#{record.fetch('path')}): #{worktree_manager(current).status(current)}, http://127.0.0.1:#{current.fetch('port')}"
      print_port_mappings(current)
    end

    def worktree_ports
      data = state
      current_id = worktree_identity(repo_root)
      data.fetch("worktrees", {}).sort_by { |_id, record| record.fetch("path") }.each do |id, record|
        WorktreeListPresenter.new(id, record, current_id, method(:puts)).print
      end
    end

    def worktree_watch
      raise Errors::OperationError, "brunch watch requires an interactive terminal." unless $stdout.tty?

      loop { refresh_worktree_ports }
    rescue Interrupt
      puts "\nStopped watching."
    end

    def refresh_worktree_ports
      print "\e[2J\e[H"
      worktree_ports
      puts "\nRefreshing every second. Press Ctrl-C to stop."
      $stdout.flush
      sleep 1
    end

    def worktree_port(service = nil, target = nil)
      _record, entry = current_worktree_entry(state)
      raise Errors::OperationError, "No Brunch environment in this worktree." unless entry

      return puts entry.fetch("port") unless service

      puts published_port(entry, service, target)
    end

    def published_port(entry, service, target)
      mapping = Array(entry["ports"]).find do |candidate|
        candidate["service"] == service && candidate["target"].to_s == target
      end
      raise Errors::OperationError, "No published port for #{service}:#{target}." unless mapping

      mapping.fetch("host")
    end

    def print_port_mappings(entry)
      Array(entry["ports"]).each do |mapping|
        puts "  #{PortDescription.detail(mapping)}"
      end
    end

    def worktree_logs(arguments)
      _record, entry = current_worktree_entry(state)
      raise Errors::OperationError, "No Brunch environment in this worktree." unless entry

      worktree_manager(entry).logs(entry, *arguments)
    end

    def worktree_run(command)
      _record, entry = current_worktree_entry(state)
      raise Errors::OperationError, "No Brunch environment in this worktree." unless entry

      raise Errors::OperationError, "Command failed: #{command.join(' ')}" unless system(worktree_manager(entry).environment(entry), *command,
                                                                                         chdir: entry.fetch("snapshot"))
    end

    def worktree_doctor
      checks = doctor_checks
      checks.each { |name, passed| puts "#{passed ? 'OK' : 'FAIL'} #{name}" }
      raise Errors::OperationError, "Brunch doctor found problems." unless checks.values.all?
    end

    def doctor_checks
      data = state
      ports = assigned_ports(data)
      doctor_runtime_checks.merge(doctor_state_checks(data, ports))
    end

    def doctor_runtime_checks
      {
        "Git worktree" => !worktree_identity(repo_root).empty?,
        "git-hooks-ext" => system("ghe", "--version", out: File::NULL, err: File::NULL),
        "Brunch hooks" => brunch_hooks?,
        "Configuration" => !configuration.nil?,
        "Manager" => build_manager(configuration).available?
      }
    end

    def brunch_hooks?
      hooks_dir = git_output("rev-parse", "--git-path", "hooks")
      Hooks::EVENTS.all? do |event|
        path = File.join(hooks_dir, event)
        File.file?(path) && File.read(path).include?("Brunch::Hooks.dispatch")
      end
    end

    def doctor_state_checks(data, ports)
      paths = worktree_paths
      PortDiagnostics.new(ports).checks.merge(
        {
          "Git worktree paths" => data.fetch("worktrees", {}).values.all? do |record|
            paths.include?(record.fetch("path"))
          end
        }
      )
    end
  end
end
