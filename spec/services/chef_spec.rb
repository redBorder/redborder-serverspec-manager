# frozen_string_literal: true

require 'spec_helper'
require 'json'
set :os, family: 'redhat', release: '9', arch: 'x86_64'

# Cinc (Apache 2.0 build of Chef): client on every manager
packages = %w[
  redborder-cinc-client cinc-workstation
]

# Cinc Server: only on the managers with the chef-server service
server_packages = %w[
  redborder-cinc-server cinc-server-core cookbook-cinc-server
]

service = 'chef-client'
config_file = '/etc/chef/client.rb'
dns_name = 'erchef'

describe "Checking packages for #{service}..." do
  packages.each do |package|
    describe package(package) do
      it 'is expected to be installed' do
        expect(package(package).installed?).to be true
      end
    end
  end

  server_packages.each do |package|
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

describe "Checking service_status for #{service}..." do
  describe service(service) do
    it { should be_enabled }
    it { should be_running }
  end

  describe file(config_file) do
    it { should exist }
    it { should be_file }
  end

  describe "#{dns_name}.service in /etc/hosts" do
    it 'should resolve to the managers that run the service' do
      expect(service_name_resolvable?(dns_name)).to be true
    end
  end
end
