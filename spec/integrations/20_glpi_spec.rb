# frozen_string_literal: true

require_relative 'integrations_helper'

# GLPI: the inventory sync creates the devices of GLPI (with their address)
# and a second sync without changes changes nothing
describe 'GLPI integration' do
  before(:all) do
    g = lab['glpi']
    @flash = webui.save_integration('glpi', glpi_api_url: g['api_url'], glpi_app_token: g['app_token'],
                                            glpi_api_token: g['user_token'], glpi_update_periodicity: 'daily',
                                            glpi_update_time: '03:00',
                                            glpi_domain_id: manager('root_domain')['id'].to_s)
  end

  it 'saves the configuration' do
    expect(@flash.join(' ')).not_to match(/error|invalid/i)
    expect(manager('integrations', 'names' => %w[glpi_api_url])['glpi_api_url']).to eq(lab['glpi']['api_url'])
  end

  it 'the sync creates the devices of GLPI' do
    run = manager('run_job', 'job' => 'glpi')
    expect(run['error']).to be_nil
    devices = new_devices('GLPI')
    names = devices.map { |d| d['name'] }
    expect(names).to include('pc-alpha', 'pc-beta', 'sw-core', 'phone-01'), "sync output:\n#{run['output']}"
    alpha = devices.find { |d| d['name'] == 'pc-alpha' }
    expect(alpha['ip'].to_s).to start_with('192.168.50.10') if alpha['ip']
  end

  it 'a second sync without changes creates nothing' do
    before = new_devices('GLPI').map { |d| d['id'] }.sort
    run = manager('run_job', 'job' => 'glpi')
    expect(run['error']).to be_nil
    expect(new_devices('GLPI').map { |d| d['id'] }.sort).to eq(before)
  end
end
