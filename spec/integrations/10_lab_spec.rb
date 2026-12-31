# frozen_string_literal: true

require_relative 'integrations_helper'

# The lab answers from the manager: otherwise the other failures are the lab,
# not the integrations
describe 'Integrations lab' do
  it 'lab.json has every service' do
    expect(lab.keys).to include('ldap', 'glpi', 'otrs', 'taxii', 'zabbix', 'syslog', 'api_call', 'trend_micro',
                                'mocks', 'sso')
  end

  {
    'mocks' => ->(l) { "#{l['mocks']['url']}/health" },
    'GLPI' => ->(l) { "#{l['glpi']['api_url']}/" },
    'Znuny' => ->(l) { "#{l['otrs']['base_url']}/" },
    'TAXII' => ->(l) { l['taxii']['discovery_url'] },
    'Zabbix' => ->(l) { "#{l['zabbix']['url']}/" },
    'Keycloak' => ->(l) { l['sso']['idp_metadata_url'] }
  }.each do |name, url|
    it "#{name} answers from the manager" do
      # rubocop:disable Style/FormatStringToken -- a format of curl, not of Ruby
      code = command("curl -s -o /dev/null -w '%{http_code}' --max-time 15 '#{url.call(lab)}'").stdout.to_i
      # rubocop:enable Style/FormatStringToken
      expect(code).to be_between(200, 499)
    end
  end

  it 'LDAP answers from the manager (389 and 636)' do
    [lab['ldap']['port'], lab['ldap']['ldaps_port']].each do |port|
      expect(command("timeout 5 bash -c '</dev/tcp/#{lab['ldap']['host']}/#{port}'").exit_status).to eq(0)
    end
  end
end
