# frozen_string_literal: true

require_relative 'integrations_helper'

# Incidents to STIX (TAXII 2.1): an incident ends as a report in the
# collection of the lab, with the uuid of the incident
describe 'Incidents to STIX integration (TAXII)' do
  before(:all) do
    t = lab['taxii']
    @collection = "#{t['api_root']}collections/#{t['collection_id']}/"
    @flash = webui.save_integration('incidents_to_stix', stix_enabled: '1', stix_destination: 'taxii',
                                                         stix_url: @collection, stix_user: t['username'],
                                                         stix_password: t['password'], stix_verify_ssl: '0')
    @incident = manager('create_incident', 'name' => 'STIX')
  end

  it 'saves the configuration' do
    expect(@flash.join(' ')).not_to match(/error|invalid/i)
  end

  it 'the job adds the incident to the TAXII collection' do
    run = manager('run_job', 'job' => 'stix')
    expect(run['error']).to be_nil
    t = lab['taxii']
    auth = "Basic #{Base64.strict_encode64("#{t['username']}:#{t['password']}")}"
    report = eventually(timeout: 60) do
      _, body = http_json(:get, "#{@collection}objects/?match[type]=report",
                          headers: { 'Accept' => 'application/taxii+json;version=2.1', 'Authorization' => auth })
      Array(body.is_a?(Hash) ? body['objects'] : nil).find do |o|
        Array(o['external_references']).any? { |r| r['external_id'] == @incident['uuid'] }
      end
    end
    expect(report['name']).to eq(@incident['name'])
  end
end
