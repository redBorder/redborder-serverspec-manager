# frozen_string_literal: true

require 'spec_helper'
require 'json'
set :os, family: 'redhat', release: '9', arch: 'x86_64'

service = 'redborder-syslog2kafka'
port = 514 # syslog listener (udp and tcp)
stats_port = 7985 # /stats and /health endpoint (tcp)
config_file = "/etc/#{service}/config.json"
service_status = command("systemctl is-enabled #{service}").stdout.strip

packages = %w[cookbook-rb-syslog2kafka redborder-syslog2kafka x2kafka]

describe "Checking packages for #{service}..." do
  packages.each do |package|
    describe package(package) do
      before do
        skip("#{package} is not installed, skipping...") unless package(package).installed?
      end

      it 'is expected to be installed' do
        expect(package(package).installed?).to be true
      end
    end
  end
end

if service_status == 'enabled'
  describe "Checking #{service_status} service for #{service}..." do
    describe service(service) do
      it { should be_enabled }
      it { should be_running }
    end

    # x2kafka keeps running when it cannot bind 514, so check who holds the port
    %w[tcp udp].each do |protocol|
      describe command("ss -H -ln#{protocol[0]}p 'sport = :#{port}'") do
        its(:stdout) { should match(/x2kafka/) }
      end
    end

    describe port(stats_port) do
      it { should be_listening }
    end

    describe file(config_file) do
      it { should exist }
      it { should be_file }
      it { should be_owned_by 'root' }
    end

    describe 'Config file is valid JSON' do
      it 'should be parseable' do
        expect { JSON.parse(file(config_file).content) }.not_to raise_error
      end
    end

    describe command("curl -sf http://localhost:#{stats_port}/health") do
      its(:exit_status) { should eq 0 }
    end
  end
end

if service_status == 'disabled'
  describe "Checking #{service_status} service for #{service}..." do
    describe service(service) do
      it { should_not be_enabled }
      it { should_not be_running }
    end

    describe port(stats_port) do
      it { should_not be_listening }
    end
  end
end
