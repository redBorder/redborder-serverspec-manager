# frozen_string_literal: true

require 'spec_helper'
require 'json'
set :os, family: 'redhat', release: '9', arch: 'x86_64'

packages = %w[
  redborder-cep
]

service = 'redborder-cep'
config_file = '/etc/redborder-cep/config.yml'
# The REST API of redborder-cep (cep_port of cookbook-rb-cep), on the sync address of the node. The
# webui calls it directly (<node>.node:8478): 443 is nginx, open in every manager with or without the CEP
port = 8478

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

service_status = command("systemctl is-enabled #{service}").stdout
service_status = service_status.strip

if service_status == 'enabled'
  describe "Checking #{service_status} service for #{service}..." do
    describe service(service) do
      it { should be_enabled }
      it { should be_running }
    end

    describe port(port) do
      it { should be_listening }
    end

    describe file(config_file) do
      it { should exist }
      it { should be_file }
    end
  end
end

if service_status == 'disabled'
  describe "Checking #{service_status} service for #{service}..." do
    describe service(service) do
      it { should_not be_enabled }
      it { should_not be_running }
    end

    describe file(config_file) do
      it { should_not exist }
    end
  end
end
