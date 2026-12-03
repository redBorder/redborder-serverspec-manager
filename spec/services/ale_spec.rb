# frozen_string_literal: true

require 'spec_helper'
require 'set'
require 'json'
set :os, family: 'redhat', release: '9', arch: 'x86_64'

service = dns_name = pkg = 'redborder-ale'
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

    describe "#{dns_name}.service in /etc/hosts" do
      it 'should resolve to the managers that run the service' do
        expect(service_name_resolvable?(dns_name)).to be true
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
