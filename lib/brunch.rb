# frozen_string_literal: true

require_relative "brunch/version"
require_relative "brunch/runtime/errors/configuration_error"
require_relative "brunch/runtime/errors/operation_error"
require_relative "brunch/runtime/process_inspector"
require_relative "brunch/cli/terminal_color"
require_relative "brunch/cli/reporter"
require_relative "brunch/ports/probe"
require_relative "brunch/ports/published_ports"
require_relative "brunch/managers/compose/commands/base"
require_relative "brunch/managers/compose/commands/docker"
require_relative "brunch/managers/compose/commands/podman"
require_relative "brunch/managers/output"
require_relative "brunch/managers/base"
require_relative "brunch/managers/compose/preparation"
require_relative "brunch/managers/compose/base"
require_relative "brunch/managers/compose/docker"
require_relative "brunch/managers/compose/podman"
require_relative "brunch/managers/local_process"
require_relative "brunch/managers/local_process/launcher"
require_relative "brunch/managers/local_process/state"
require_relative "brunch/managers/command"
require_relative "brunch/managers/registry"
require_relative "brunch/runtime/configuration"
require_relative "brunch/ports/compose_mappings"
require_relative "brunch/ports/allocator"
require_relative "brunch/ports/search"
require_relative "brunch/state/environment"
require_relative "brunch/state/worktree_record"
require_relative "brunch/state/repository"
require_relative "brunch/git/repository"
require_relative "brunch/git/branch_rename_search"
require_relative "brunch/git/command_installer"
require_relative "brunch/git/hooks"
require_relative "brunch/managers/compose/renderer"
require_relative "brunch/branches/settlement"
require_relative "brunch/branches/environment_store"
require_relative "brunch/branches/deletion/record"
require_relative "brunch/branches/deletion/event"
require_relative "brunch/branches/deletion/settlement_request"
require_relative "brunch/branches/deletion/reconciler"
require_relative "brunch/branches/reconciler"
require_relative "brunch/worktrees/activation/record"
require_relative "brunch/worktrees/activation/store"
require_relative "brunch/worktrees/activation/flow"
require_relative "brunch/worktrees/move"
require_relative "brunch/worktrees/activator"
require_relative "brunch/worktrees/maintenance"
require_relative "brunch/worktrees/lifecycle"
require_relative "brunch/cli/port_description"
require_relative "brunch/cli/doctor"
require_relative "brunch/cli/command_router"
require_relative "brunch/cli/worktree_list_presenter"
require_relative "brunch/cli"

# Preserve the Ruby constants exposed before the package layout changed.
# :reek:TooManyConstants
module Brunch
  Errors = Runtime::Errors
  ProcessInspector = Runtime::ProcessInspector
  Reporter = CLI::Reporter
  TerminalColor = CLI::TerminalColor
  Configuration = Runtime::Configuration
  StateRepository = State::Repository
  GitRepository = Git::Repository
  Hooks = Git::Hooks
  ComposePorts = Ports::ComposeMappings
  PortAllocator = Ports::Allocator
  ComposeCommands = Managers::Compose::Commands
  ComposeRenderer = Managers::Compose::Renderer
  LocalProcessLauncher = Managers::LocalProcess::Launcher
  LocalProcessState = Managers::LocalProcess::State
  BranchSettlement = Branches::Settlement
  BranchEnvironmentStore = Branches::EnvironmentStore
  BranchDeletion = Branches::Deletion::Record
  BranchDeletionEvent = Branches::Deletion::Event
  BranchSettlementRequest = Branches::Deletion::SettlementRequest
  BranchDeletionReconciler = Branches::Deletion::Reconciler
  BranchReconciler = Branches::Reconciler
  WorktreeActivationRecord = Worktrees::Activation::Record
  WorktreeActivationStore = Worktrees::Activation::Store
  WorktreeActivationFlow = Worktrees::Activation::Flow
  WorktreeMove = Worktrees::Move
  WorktreeActivator = Worktrees::Activator
  WorktreeMaintenance = Worktrees::Maintenance
  EnvironmentLifecycle = Worktrees::Lifecycle
  PortDescription = CLI::PortDescription
  Doctor = CLI::Doctor
  CommandRouter = CLI::CommandRouter
  WorktreeListPresenter = CLI::WorktreeListPresenter

  Managers::PortProbe = Ports::Probe
  Managers::PublishedPorts = Ports::PublishedPorts
  Managers::ComposePreparation = Managers::Compose::Preparation
  Managers::ComposeManager = Managers::Compose::Base
  Managers::DockerCompose = Managers::Compose::Docker
  Managers::PodmanCompose = Managers::Compose::Podman
  PortAllocator::Search = Ports::Search
  GitRepository::BranchRenameSearch = Git::BranchRenameSearch
end
