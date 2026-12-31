# frozen_string_literal: true

require_relative 'integrations_helper'

# API call (action of a playbook): the request reaches the server with its
# method, headers and body; an error answer is a failure
describe 'API call integration' do
  before(:all) { reset_mocks }

  # The output of the action, against a path of the echo server of the lab
  def api_call(action, path, params = {})
    params = params.merge('url' => "#{lab['api_call']['echo_url']}/#{path}", 'verify_ssl' => 'false')
    manager('response_action', 'service' => 'api_call', 'action' => action, 'params' => params)['output']
  end

  it 'sends a POST with its headers and body' do
    out = api_call('post_api_call', 'nightly', 'headers' => '{"X-Nightly": "integrations"}',
                                               'data' => '{"incident": "api call test"}')
    request = eventually(timeout: 30) { Array(mocks('echo')).find { |r| r['path'] == '/echo/nightly' } }
    expect(request['method']).to eq('POST')
    expect(request['headers'].transform_keys(&:downcase)['x-nightly']).to eq('integrations')
    expect(JSON.parse(request['body'])).to eq('incident' => 'api call test')
    expect(out).not_to match(/error/i)
  end

  it 'an answer 204 without body is a success' do
    out = api_call('delete_api_call', 'nocontent')
    expect(out).not_to match(/error|exception/i)
  end

  it 'an answer 500 is a failure' do
    out = api_call('get_api_call', 'status/500')
    expect(out).to match(/error|500/i)
  end
end
