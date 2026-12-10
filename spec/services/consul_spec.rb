# frozen_string_literal: true

require 'spec_helper'
require 'json'
set :os, family: 'redhat', release: '9', arch: 'x86_64'

packages = %w[
  consul cookbook-consul
]

service = 'consul'
ports = [8300, 8301, 8302, 8500]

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

describe "Checking #{service_status} service for #{service}..." do
  if service_status == 'enabled'
    describe service(service) do
      it { should be_enabled }
      it { should be_running }
    end

    ports.each do |p|
      describe port(p) do
        it { should be_listening }
      end
    end

    # Use this block to test other services that need to be registered in consul
    describe "#{service} Registered in consul" do
      registration = consul_registration(service)
      it "API response for #{service} should not be empty" do
        expect(registration).not_to be_empty
      end
      registration.each do |node, registered|
        it "Should be registered and enabled on #{node}" do
          expect(registered).to be true
        end
      end
    end
  end

  if service_status == 'disabled'
    describe service(service) do
      it { should_not be_enabled }
      it { should_not be_running }
    end

    ports.each do |p|
      describe port(p) do
        it { should_not be_listening }
      end
    end
  end
end
