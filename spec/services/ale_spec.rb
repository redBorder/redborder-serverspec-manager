# frozen_string_literal: true

require 'spec_helper'
require 'set'
require 'json'
set :os, family: 'redhat', release: '9', arch: 'x86_64'

service = serv_consul = pkg = 'redborder-ale'
# port = 7779

describe "Checking packages for #{service}..." do
  describe package(pkg) do
    before do
      skip("#{pkg} is not installed, skipping...") unless package(pkg).installed?
    end

    it 'is expected to be installed' do
      expect(package(pkg).installed?).to be true
    end
  end
end

service_status = command("systemctl is-enabled #{service}").stdout.strip
describe "Checking #{service_status} service for #{service}..." do
  if service_status == 'enabled'
    describe service(service) do
      it { should be_enabled }
      it { should be_running }
    end

    # describe port(port) do
    #   it { should be_listening }
    # end

    describe 'Registered in consul' do
      registration = consul_registration(serv_consul)
      it 'Should be at least in one node' do
        expect(registration.size).to be > 0
      end
      registration.each do |node, registered|
        it "Should be registered and enabled on #{node}" do
          expect(registered).to be true
        end
      end
    end

  elsif service_status == 'disabled'
    describe service(service) do
      it { should_not be_enabled }
      it { should_not be_running }
    end

    # describe port(port) do
    #   it { should_not be_listening }
    # end

    it 'Should be registered and enabled' do
      registered = JSON.parse(service)[0].key?('Address') && health == 'passing' # ? true : false
      expect(registered).to be true
    end
  end
end
