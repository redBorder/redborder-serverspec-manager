# frozen_string_literal: true

require 'spec_helper'
require 'json'
set :os, family: 'redhat', release: '9', arch: 'x86_64'

packages = %w[
  redborder-druid cookbook-druid druid
]
service = 'druid-coordinator'

describe "Checking #{packages}" do
  packages.each do |package|
    describe package(package) do
      it { should be_installed }
    end
  end

  describe service(service) do
    it { should be_enabled }
    it { should be_running }
  end

  describe port(8081) do
    it { should be_listening }
  end

  describe 'Registered in consul' do
    registration = consul_registration(service)
    registration.each do |node, registered|
      it "Should be registered and enabled on #{node}" do
        expect(registered).to be true
      end
    end
  end
end
