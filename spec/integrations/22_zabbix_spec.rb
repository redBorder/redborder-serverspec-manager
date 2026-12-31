# frozen_string_literal: true

require_relative 'integrations_helper'

# Zabbix: the inventory sync creates the hosts of Zabbix as devices
describe 'Zabbix integration' do
  before(:all) do
    z = lab['zabbix']
    @flash = webui.save_integration('zabbix', zabbix_enabled: '1', zabbix_url: z['url'], zabbix_token: z['token'],
                                              zabbix_verify_ssl: '0', zabbix_update_periodicity: 'daily',
                                              zabbix_auth: 'token', zabbix_update_time: '03:00',
                                              zabbix_domain_id: manager('root_domain')['id'].to_s)
  end

  it 'saves the configuration' do
    expect(@flash.join(' ')).not_to match(/error|invalid/i)
  end

  it 'the sync creates the hosts of Zabbix' do
    run = manager('run_job', 'job' => 'zabbix')
    expect(run['error']).to be_nil
    expect(run['output']).to match(/Hosts: \d+/)
    expect(run['output']).not_to match(/^Error:/)
    expect(new_devices('Zabbix').size).to be >= 6, "sync output:\n#{run['output']}"
  end
end
