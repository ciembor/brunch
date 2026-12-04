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

  # Routes worktree commands and presents their results.
  # Seven explicit collaborators avoid a shared application context.
  # :reek:TooManyInstanceVariables
  # One router handles the documented command set without per-command classes.
  # :reek:TooManyMethods
  class CommandRouter
    # Each dependency supports a distinct command family.
    # :reek:LongParameterList
    def initialize(repo_root:, lifecycle:, branch_reconciler:, git_repository:, state_repository:, manager_factory:, doctor:)
      @repo_root = repo_root
      @lifecycle = lifecycle
      @branch_reconciler = branch_reconciler
      @git_repository = git_repository
      @state_repository = state_repository
      @manager_factory = manager_factory
      @doctor = doctor
    end

    private

    def worktree_manager(entry) = @manager_factory.build(entry.fetch("configuration"))

    def current_worktree_entry(data, path = @repo_root)
      @state_repository.current_worktree_entry(@git_repository.worktree_identity(path), data)
    end

    public

    # Keep the complete CLI grammar in one pattern-matching expression.
    # rubocop:disable-next Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity
    def dispatch(arguments)
      case arguments
      in ["worktree-event", "worktree-created", path, *_]
        activate_if_directory(path)
      in ["worktree-event", "worktree-removed" | "worktree-pruned", path, *_]
        @lifecycle.remove(path)
      in ["worktree-event", "worktree-moved", old_path, new_path, *_]
        @lifecycle.move(old_path, new_path)
      in ["worktree-event", "worktree-repaired", path, *_]
        repair_if_directory(path)
      in ["activate"] then activate_current_worktree
      in ["restart"] then @lifecycle.activate(@repo_root, force: true)
      in ["start", ref]
        raise Errors::OperationError, "Start the checked-out branch from its worktree." unless ref == @git_repository.worktree_ref(@repo_root).first

        activate_current_worktree
      in ["stop"] then @lifecycle.stop(@repo_root)
      in ["branch-deleted", ref, oid] then @branch_reconciler.record_deleted_branch(ref, oid)
      in ["branch-settled", ref, token] then @branch_reconciler.settle_deleted_branch(ref, token)
      in ["cleanup"] | ["register", _] then @lifecycle.cleanup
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

    private

    def activate_if_directory(path)
      @lifecycle.activate(path) if File.directory?(path)
    end

    def repair_if_directory(path)
      @lifecycle.repair(path) if File.directory?(path)
    end

    def activate_current_worktree
      @lifecycle.activate(@repo_root)
    end

    def worktree_status
      data = @state_repository.read
      record, current = current_worktree_entry(data)
      return puts "No Brunch environment in this worktree." unless current

      puts "#{current.fetch('ref')} (#{record.fetch('path')}): #{worktree_manager(current).status(current)}, http://127.0.0.1:#{current.fetch('port')}"
      print_port_mappings(current)
    end

    def worktree_ports
      data = @state_repository.read
      current_id = @git_repository.worktree_identity(@repo_root)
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
      entry = current_entry!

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
      entry = current_entry!
      worktree_manager(entry).logs(entry, *arguments)
    end

    def worktree_run(command)
      entry = current_entry!

      raise Errors::OperationError, "Command failed: #{command.join(' ')}" unless system(worktree_manager(entry).environment(entry), *command,
                                                                                         chdir: entry.fetch("snapshot"))
    end

    def worktree_doctor
      checks = @doctor.checks
      checks.each { |name, passed| puts "#{passed ? 'OK' : 'FAIL'} #{name}" }
      raise Errors::OperationError, "Brunch doctor found problems." unless checks.values.all?
    end

    def current_entry!
      _record, entry = current_worktree_entry(@state_repository.read)
      raise Errors::OperationError, "No Brunch environment in this worktree." unless entry

      entry
    end
  end
end
