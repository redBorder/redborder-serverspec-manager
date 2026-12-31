# frozen_string_literal: true

require_relative 'integrations_helper'

# Trend Micro Deep Security (actions of a playbook, against the mock of the
# lab): list the computers and add an IP to a deny incoming rule
describe 'Trend Micro integration' do
  before(:all) do
    tm = lab['trend_micro']
    @flash = webui.save_integration('trend_micro', trend_micro_url: tm['url'], trend_micro_api_key: tm['api_key'])
    reset_mocks
  end

  it 'saves the configuration' do
    expect(@flash.join(' ')).not_to match(/error|invalid/i)
  end

  it 'lists the computers with the API key' do
    out = manager('response_action', 'service' => 'trend_micro', 'action' => 'list_all_computers',
                                     'params' => {})['output']
    expect(out).to include('10.0.0.5')
    expect(Array(mocks('dsm')).last['key_ok']).to be(true)
  end

  it 'adds an IP to the deny incoming rule' do
    tm = lab['trend_micro']
    manager('response_action', 'service' => 'trend_micro', 'action' => 'add_ip_to_firewall',
                               'params' => { 'computer_id' => tm['computer_id'], 'firewall_id' => tm['deny_rule_id'],
                                             'ip_list' => ['203.0.113.77'] })
    rule_path = "/rules/#{tm['deny_rule_id']}"
    update = Array(mocks('dsm')).find { |r| r['method'] == 'POST' && r['path'].end_with?(rule_path) }
    expect(update).not_to be_nil
    expect(update['body']).to include('203.0.113.77')
  end
end
