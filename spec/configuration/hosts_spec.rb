# frozen_string_literal: true

require 'spec_helper'
require 'json'
set :os, family: 'redhat', release: '9', arch: 'x86_64'

# Cluster name resolution: /etc/hosts managed by rb_update_hosts.sh (it replaces Consul)

describe 'Cluster names in /etc/hosts' do
  describe file('/etc/redborder/cluster_hosts.json') do
    it { should exist }
    it { should be_file }
    its(:content_as_json) { should include('cdomain', 'hostname', 'nodes', 'services') }
  end

  describe file('/usr/lib/redborder/bin/rb_update_hosts.sh') do
    it { should exist }
    it { should be_executable }
  end

  describe file('/etc/serf/02hosts_handlers.json') do
    it { should exist }
    its(:content) { should match(%r{member-failed.*=/usr/lib/redborder/bin/rb_update_hosts.sh}) }
  end

  describe file('/etc/hosts') do
    its(:content) { should match(/^# BEGIN redborder cluster names/) }
    its(:content) { should match(/^# END redborder cluster names/) }
  end

  describe command('/usr/lib/redborder/bin/rb_update_hosts.sh --check') do
    its(:exit_status) { should eq 0 }
  end

  hostname = command('hostname -s').stdout.strip
  describe command("getent hosts #{hostname}.node") do
    its(:exit_status) { should eq 0 }
  end

  describe 'serf tag cluster=ready' do
    tags = command('cat /etc/serf/tags').stdout
    it 'should be set in this manager' do
      expect(JSON.parse(tags)['cluster']).to eq('ready')
    end
  end
end

describe 'Consul is removed' do
  describe package('consul') do
    it { should_not be_installed }
  end

  describe service('consul') do
    it { should_not be_running }
  end

  [53, 8300, 8301, 8302, 8500].each do |p|
    describe port(p) do
      it { should_not be_listening }
    end
  end

  describe file('/etc/resolv.conf') do
    its(:content) { should_not match(/cookbook-consul/) }
  end
end
