# frozen_string_literal: true

require_relative '../integrations_helper'

# SSO login (SAML 2.0 with the Keycloak of the lab): the users of ndr_admin
# log in as administrators, the ones of ndr_user as users, and a user without
# an ndr_* group is refused. Enabling SSO changes the authentication of the
# cluster (Chef): it is disabled again at the end.
#
# The webui reads the companies of the SSO users from
# config/sso_user_sensor_map.yml, which Chef writes (empty by default): during
# the test chef-client is stopped in this node and the company of the lab
# (and CPD) are mapped to the root domain; both are put back at the end
module SsoTest
  SENSOR_MAP = '/var/www/rb-rails/config/sso_user_sensor_map.yml'
  SENSOR_MAP_BACKUP = '/var/www/rb-rails/tmp/sso_user_sensor_map.yml.integrations_test'
end

describe 'SSO login (SAML)' do
  def sso_values(enabled)
    s = lab['sso']
    { sso_enabled: enabled, sso_lock_new_users: '0', idp_sso_target_url: s['idp_sso_target_url'],
      idp_slo_target_url: s['idp_slo_target_url'], idp_entity_id: s['idp_entity_id'],
      idp_certificate: s['idp_certificate'], sp_entity_id: s['sp_entity_id'],
      sp_name_id_format: 'urn:oasis:names:tc:SAML:1.1:nameid-format:emailAddress',
      sp_sso_target: "https://#{ENV['TARGET_HOST']}/users/saml/auth",
      sp_sso_binding: 'urn:oasis:names:tc:SAML:2.0:bindings:HTTP-POST',
      sso_metadata_signed: '0', sso_want_assertions_signed: '0', sso_embed_sign: '0',
      sso_authn_requests_signed: '0' }.transform_keys { |key| "settings[#{key}]" }
  end

  # namespace_rules (Druid rules) is filled by the JS of the page: not sent
  def save_sso(enabled)
    webui.submit('/settings', '/settings', sso_values(enabled).merge('namespace_rules' => nil))
  end

  # The SAML login as a browser does it: the webui sends to Keycloak, the
  # login form of Keycloak, and the form that posts the assertion to the webui
  def sso_login(name)
    user = lab['sso']['users'][name]
    session = WebuiSession.new
    page = session.get('/users/saml/sign_in')
    form = page.body[%r{<form\b[^>]*id="kc-form-login".*?</form>}m]
    unless form
      raise "no login form of Keycloak at #{session.last.uri} (HTTP #{session.last.code}, " \
            "title #{page.body[%r{<title>(.*?)</title>}m, 1].to_s.strip.inspect}, " \
            "forms #{page.body.scan(/<form\b[^>]*>/m).first(3).inspect}, flash #{session.flash(page.body).inspect})"
    end

    action = session.html_attr(form[/<form\b[^>]*>/m], 'action')
    session.request(:post, action, form: { 'username' => user['username'] || name, 'password' => user['password'],
                                           'credentialId' => '' })
    post = session.last.body.to_s
    @sso_trace = ["Keycloak login: HTTP #{session.last.code} at #{session.last.uri}"]
    acs = post[/<form\b[^>]*>/m]
    if acs && post.include?('SAMLResponse')
      inputs = post.scan(/<input\b[^>]*>/m)
      fields = inputs.to_h { |i| [session.html_attr(i, 'name'), session.html_attr(i, 'value')] }.compact
      session.request(:post, session.html_attr(acs, 'action'), form: fields.slice('SAMLResponse', 'RelayState'))
      @sso_trace << "assertion posted to #{session.html_attr(acs, 'action')}: ended at #{session.last.uri} " \
                    "(HTTP #{session.last.code}, flash #{session.flash(session.last.body.to_s).inspect}): " \
                    "#{session.hops.join(' | ')}"
      unless session.logged_in?
        check = begin
          manager('saml_check', 'response' => fields['SAMLResponse']).inspect
        rescue StandardError => e
          e.message.lines.first(3).join
        end
        @sso_trace << "validation in the manager: #{check}"
        webui_nodes.each do |node|
          state = node_run(node, "grep -v '^#' #{SsoTest::SENSOR_MAP}; " \
                                 'systemctl show webui -p ActiveEnterTimestamp').last
          @sso_trace << "#{node}: #{state.split("\n").join(' / ')}"
        end
      end
    else
      @sso_trace << "no assertion from Keycloak: #{post[%r{<title>(.*?)</title>}m, 1].to_s.strip.inspect} " \
                    "#{post[/kc-feedback-text[^>]*>([^<]*)/, 1].to_s.strip.inspect}"
    end
    session
  end

  before(:all) do
    IntegrationsLab::STATE[:extra_emails] = Array(IntegrationsLab::STATE[:extra_emails]) |
                                            lab['sso']['users'].values.map { |u| u['email'] }
    expect(save_sso('1').join(' ')).not_to match(/error|invalid/i)
    wait_auth_mode('saml')

    # In every node of the webui (nginx balances among them)
    domain = manager('root_domain')['id']
    map = ['CPD', lab['sso']['company']].uniq.map { |company| "#{company}: #{domain}\n" }.join
    @chef_stopped = []
    webui_nodes.each do |node|
      @chef_stopped << node if node_run(node, 'systemctl is-active chef-client').first.to_i.zero?
      node_sh(node, 'systemctl stop chef-client')
      node_sh(node, "cp -p #{SsoTest::SENSOR_MAP} #{SsoTest::SENSOR_MAP_BACKUP}")
      node_sh(node, "printf '%s' '#{map}' >> #{SsoTest::SENSOR_MAP}")
      node_sh(node, 'systemctl restart webui')
    end
    eventually(timeout: 300, every: 10) { webui_up? }
    # The webui of the other nodes too (nginx skips one that does not answer)
    sleep 30
  end

  after(:all) do
    webui_nodes.each do |node|
      backup = SsoTest::SENSOR_MAP_BACKUP
      node_run(node, "test -f #{backup} && mv -f #{backup} #{SsoTest::SENSOR_MAP}")
      node_sh(node, 'systemctl start chef-client') if Array(@chef_stopped).include?(node)
    end
    save_sso('0')
    wait_auth_mode('database')
  end

  it 'saves the settings of the IdP' do
    saved = manager('settings', 'names' => %w[idp_certificate idp_entity_id idp_sso_target_url sp_entity_id])
    expect(saved['idp_certificate'].to_s.gsub(/\s/, '')).to eq(lab['sso']['idp_certificate'].gsub(/\s/, ''))
    expect(saved['idp_entity_id']).to eq(lab['sso']['idp_entity_id'])
    expect(saved['sp_entity_id']).to eq(lab['sso']['sp_entity_id'])
  end

  it 'the webui offers the SSO login' do
    expect(WebuiSession.new.get('/users/login').body).to include('saml/sign_in')
  end

  it 'a user of ndr_admin logs in as administrator' do
    expect(sso_login('sso-admin').logged_in?).to be(true), -> { @sso_trace.join("\n") }
    user = manager('user', 'login' => lab['sso']['users']['sso-admin']['email'])
    expect(user['exists']).to be(true)
    expect(user['role']).to eq('administrator')
    expect(user['created_by_sso']).to match(/\A(1|true)\z/)
  end

  it 'a user of ndr_user logs in, not as administrator' do
    expect(sso_login('sso-user').logged_in?).to be(true), -> { @sso_trace.join("\n") }
    expect(manager('user', 'login' => lab['sso']['users']['sso-user']['email'])['role']).not_to eq('administrator')
  end

  it 'a user without an ndr_* group is refused' do
    expect(sso_login('sso-nogroup').logged_in?).to be(false)
    expect(manager('user', 'login' => lab['sso']['users']['sso-nogroup']['email'])['exists']).to be(false)
  end

  it 'a wrong password does not log in' do
    session = WebuiSession.new
    page = session.get('/users/saml/sign_in')
    form = page.body[%r{<form\b[^>]*id="kc-form-login".*?</form>}m]
    raise "no login form of Keycloak at #{session.last.uri}" unless form

    session.request(:post, session.html_attr(form[/<form\b[^>]*>/m], 'action'),
                    form: { 'username' => 'sso-admin', 'password' => 'not-the-password', 'credentialId' => '' })
    expect(session.last.body.to_s).not_to include('SAMLResponse')
  end
end
