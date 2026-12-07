# frozen_string_literal: true

require_relative "lib/brunch/version"

Gem::Specification.new do |spec|
  spec.name = "brunch"
  spec.version = Brunch::VERSION
  spec.authors = ["Maciej Ciemborowicz"]
  spec.summary = "Isolated development environments for Git branches and worktrees"
  spec.description = "Brunch uses Git hooks and git-hooks-ext to run isolated branch environments in parallel worktrees through Docker Compose or custom managers."
  spec.homepage = "https://github.com/ciembor/brunch"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.1.0"
  spec.metadata = {
    "homepage_uri" => spec.homepage,
    "changelog_uri" => "#{spec.homepage}/blob/main/CHANGELOG.md",
    "rubygems_mfa_required" => "true"
  }
  spec.files = Dir.glob("{lib,exe}/**/*") + %w[README.md brunch.webp LICENSE.txt CHANGELOG.md]
  spec.bindir = "exe"
  spec.executables = ["brunch"]
  spec.add_dependency "git-hooks-ext-rb", "~> 0.6.0"
  spec.add_development_dependency "minitest", "~> 5.0"
  spec.add_development_dependency "rake", "~> 13.0"
  spec.add_development_dependency "reek", "~> 6.5"
  spec.add_development_dependency "rubocop", "~> 1.75"
  spec.add_development_dependency "simplecov", "~> 0.22"
end
