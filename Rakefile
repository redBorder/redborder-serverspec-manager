# frozen_string_literal: true

require 'rake'
require 'rspec/core/rake_task'

task default: :spec

task spec: 'spec:all'
task ssh: 'only:ssh'

namespace :only do
  host = ENV['TARGET_HOST'] || '10.1.209.20'
  desc 'run ssh within the cluster'
  RSpec::Core::RakeTask.new(:ssh) do |t|
    puts "Running configuration tests on #{host} ..."
    t.pattern = 'spec/services/ssh_spec.rb'
    t.rspec_opts = '--format documentation'  # O "--format progress"
  end
end

namespace :spec do
  host = ENV['TARGET_HOST'] || '10.1.209.20'
  task all: %i[services configuration users]

  desc 'run configuration tests'
  RSpec::Core::RakeTask.new(:configuration) do |t|
    puts "Running configuration tests on #{host} ..."
    t.pattern = 'spec/configuration/*_spec.rb'
    t.rspec_opts = '--format documentation'  # O "--format progress"
  end

  desc 'run service tests'
  RSpec::Core::RakeTask.new(:services) do |t|
    puts "Running service tests on #{host} ..."
    t.pattern = 'spec/services/*_spec.rb'
    t.rspec_opts = '--format documentation'  # O "--format progress"
  end

  desc 'run monitor tests'
  RSpec::Core::RakeTask.new(:monitor_cluster) do |t|
    puts "Running Monitor tests on #{host} ..."
    t.pattern = 'spec/modules/monitor/*_spec.rb'
    t.rspec_opts = '--format documentation'  # O "--format progress"
  end

  # Not in spec:all: they need the integrations lab (LAB_HOST, see
  # integrations-lab/README.md) and change the integrations of the manager
  # (restored at the end)
  desc 'run integration tests against the integrations lab'
  RSpec::Core::RakeTask.new(:integrations) do |t|
    puts "Running integration tests on #{host} against the lab #{ENV['LAB_HOST'] || '10.0.209.19'} ..."
    t.pattern = 'spec/integrations/*_spec.rb'
    t.rspec_opts = '--format documentation --order defined'
  end

  # LDAP and SSO change the authentication of the whole cluster (Chef runs
  # on every node and restarts the webui): apart, one after the other
  desc 'run LDAP and SSO login tests against the integrations lab'
  RSpec::Core::RakeTask.new(:integrations_auth) do |t|
    puts "Running LDAP and SSO login tests on #{host} against the lab #{ENV['LAB_HOST'] || '10.0.209.19'} ..."
    t.pattern = 'spec/integrations/auth/*_spec.rb'
    t.rspec_opts = '--format documentation --order defined'
  end

  desc 'run user tests'
  RSpec::Core::RakeTask.new(:users) do |t|
    puts "Running user tests on #{host} ..."
    t.pattern = 'spec/users/*_spec.rb'
    t.rspec_opts = '--format documentation'  # O "--format progress"
  end
end
