# frozen_string_literal: true

module Brunch
  module WorktreeMode
    include EnvironmentLifecycle
    include BranchReconciler

    def worktree_command(arguments)
      case arguments
      in ["worktree-event", "worktree-created", path, *_]
        worktree_activate(path) if File.directory?(path)
      in ["worktree-event", "worktree-removed" | "worktree-pruned", path, *_]
        worktree_remove(path)
      in ["worktree-event", "worktree-moved", old_path, new_path, *_]
        worktree_move(old_path, new_path)
      in ["worktree-event", "worktree-repaired", path, *_]
        worktree_repair(path) if File.directory?(path)
      in ["activate"] then worktree_activate(repo_root)
      in ["restart"] then worktree_activate(repo_root, force: true)
      in ["start", ref]
        abort "Start the checked-out branch from its worktree." unless ref == worktree_ref(repo_root).first
        worktree_activate(repo_root)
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

    def with_state_lock(&) = state_repository.with_state_lock(&)

    def with_worktree_lock(id, &) = state_repository.with_worktree_lock(id, &)

    def worktree_identity(path) = git_repository.worktree_identity(path)

    def canonical_worktree_path(path) = git_repository.canonical_worktree_path(path)

    def worktree_ref(path) = git_repository.worktree_ref(path)

    def worktree_port_for(id, data, manager, base: preferred_port, protocol: "tcp", host_ip: "", extra_reserved: [])
      port_allocator.worktree_port_for(id, data, manager, base: base, protocol: protocol, host_ip: host_ip,
                                                          extra_reserved: extra_reserved)
    end

    def reserved_ports(data) = port_allocator.reserved_ports(data)

    def assigned_ports(data) = port_allocator.assigned_ports(data)

    def auto_ports?(config) = config.fetch("ports") == "auto"

    def reserve_compose_ports(id, data, manager, mappings) = port_allocator.reserve_compose_ports(id, data, manager, mappings)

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
        environments = record.fetch("environments", {})
        next if environments.empty?

        path = record.fetch("path")
        puts(id == current_id ? color("● #{path}", 32) : "○ #{path}")
        branches = environments.sort_by { |ref, _entry| [ref == record["current"] ? 0 : 1, ref] }
        branches.each_with_index do |(ref, entry), index|
          prefix = index == branches.length - 1 ? "  └─" : "  ├─"
          running = ref == record["current"] && entry["status"] == "running"
          unless running
            puts color("#{prefix} ○ #{ref}  #{port_label(entry)}", 90)
            next
          end

          puts "#{prefix} #{color("● #{ref}", 32)}  #{port_label(entry)}"
        end
      end
    end

    def worktree_watch
      raise Errors::OperationError, "brunch watch requires an interactive terminal." unless $stdout.tty?

      loop do
        print "\e[2J\e[H"
        worktree_ports
        puts "\nRefreshing every second. Press Ctrl-C to stop."
        $stdout.flush
        sleep 1
      end
    rescue Interrupt
      puts "\nStopped watching."
    end

    def worktree_port(service = nil, target = nil)
      _record, entry = current_worktree_entry(state)
      raise Errors::OperationError, "No Brunch environment in this worktree." unless entry

      return puts entry.fetch("port") unless service

      mapping = Array(entry["ports"]).find do |candidate|
        candidate["service"] == service && candidate["target"].to_s == target
      end
      raise Errors::OperationError, "No published port for #{service}:#{target}." unless mapping

      puts mapping.fetch("host")
    end

    def port_label(entry)
      mappings = Array(entry["ports"])
      return entry.fetch("port").to_s if mappings.empty?

      mappings.map { |mapping| "#{mapping.fetch('service')}:#{mapping.fetch('target')}/#{mapping.fetch('protocol')}→#{mapping.fetch('host')}" }.join(", ")
    end

    def print_port_mappings(entry)
      Array(entry["ports"]).each do |mapping|
        puts "  #{mapping.fetch('service')}:#{mapping.fetch('target')}/#{mapping.fetch('protocol')} → 127.0.0.1:#{mapping.fetch('host')}"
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

      abort "Command failed: #{command.join(' ')}" unless system(worktree_manager(entry).environment(entry), *command,
                                                                 chdir: entry.fetch("snapshot"))
    end

    def worktree_doctor
      data = state
      ports = assigned_ports(data)
      paths = worktree_paths
      hooks_dir = git_output("rev-parse", "--git-path", "hooks")
      checks = {
        "Git worktree" => !worktree_identity(repo_root).empty?,
        "git-hooks-ext" => system("ghe", "--version", out: File::NULL, err: File::NULL),
        "Brunch hooks" => Hooks::EVENTS.all? do |event|
          path = File.join(hooks_dir, event)
          File.file?(path) && File.read(path).include?("Brunch::Hooks.dispatch")
        end,
        "Configuration" => !configuration.nil?,
        "Manager" => Managers.build(configuration).available?,
        "Unique ports" => ports.uniq.size == ports.size,
        "Port range" => ports.all? { |port| Configuration::PORT_RANGE.cover?(port) },
        "Git worktree paths" => data.fetch("worktrees", {}).values.all? do |record|
          paths.include?(record.fetch("path"))
        end
      }
      checks.each { |name, passed| puts "#{passed ? 'OK' : 'FAIL'} #{name}" }
      abort "Brunch doctor found problems." unless checks.values.all?
    end
  end
end
