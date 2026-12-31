# frozen_string_literal: true

require_relative 'integrations_helper'

# Incidents to syslog: the changes of an incident reach the syslog of the lab
# as RFC 5424, over UDP and over TCP (LF framed). The creation message needs
# the events of the incident (Druid): a test incident has none
describe 'Incidents to syslog integration' do
  def syslog_messages_with(text, proto)
    eventually(timeout: 60) do
      found = Array(mocks('syslog')).select { |m| m['proto'] == proto && m['message'].to_s.include?(text) }
      found.any? ? found : nil
    end
  end

  %w[udp tcp].each do |proto|
    context "over #{proto.upcase}" do
      before(:all) do
        @flash = webui.save_integration('incidents_to_syslog', syslog_server: lab['syslog']['server'],
                                                               syslog_port: lab['syslog']['port'].to_s,
                                                               syslog_protocol: proto)
        reset_mocks
        @incident = manager('create_incident', 'name' => "syslog #{proto}")
      end

      it 'saves the configuration' do
        expect(@flash.join(' ')).not_to match(/error|invalid/i)
      end

      it 'sends a change of the incident' do
        manager('update_incident', 'id' => @incident['id'],
                                   'attributes' => { 'name' => "#{@incident['name']} renamed" })
        message = syslog_messages_with(@incident['uuid'], proto).last
        expect(message['message']).to match(/\A<\d+>1 /)
        expect(message['message']).to include('incident-update')
        expect(message['message']).to include('renamed')
        expect(message['framed']).to be(true) if proto == 'tcp'
      end
    end
  end
end
