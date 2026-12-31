# frozen_string_literal: true

require 'openssl'
require_relative '../integrations_helper'

# LDAP login (OpenLDAP of the lab, LDAPS with certificate verification):
# only the users of the allowed groups log in, with the role of their group.
# Enabling LDAP changes the authentication of the cluster (Chef): it is
# disabled again at the end, before the SSO tests
describe 'LDAP login' do
  def ldap_values(overrides = {})
    l = lab['ldap']
    { ldap_enabled: '1', ldap_type: 'ldap', ldap_host: l['host'], ldap_port: l['ldaps_port'].to_s, ldap_ssl: '1',
      ldap_verify_ssl: '1', ldap_ca_cert: l['ca_cert'], ldap_username: l['bind_dn'], ldap_password: l['bind_password'],
      ldap_treebase: l['base'], ldap_attribute: 'uid', ldap_name_attribute: 'cn', ldap_mail_attribute: 'mail',
      ldap_group_attribute: 'memberOf', ldap_role_administrator: 'cn=rb-admins',
      ldap_role_security_analyst: 'cn=rb-analysts', ldap_role_incident_responder: '',
      ldap_allowed_groups: 'cn=rb-admins;cn=rb-analysts' }.merge(overrides)
  end

  # A CA that did not sign the certificate of the LDAP server
  def other_ca
    key = OpenSSL::PKey::RSA.new(2048)
    cert = OpenSSL::X509::Certificate.new
    cert.version = 2
    cert.serial = 1
    cert.subject = cert.issuer = OpenSSL::X509::Name.parse('/CN=Not the CA of the lab')
    cert.public_key = key.public_key
    cert.not_before = Time.now - 60
    cert.not_after = Time.now + 3600
    cert.sign(key, OpenSSL::Digest.new('SHA256'))
    cert.to_pem
  end

  def ldap_login(name)
    session = WebuiSession.new
    session.login(name, lab['ldap']['users'][name]['password'], auth_method: 'ldap')
    session
  end

  before(:all) do
    IntegrationsLab::STATE[:extra_logins] = Array(IntegrationsLab::STATE[:extra_logins]) | %w[alice bob carol]
  end

  after(:all) do
    webui.save_integration('ldap', ldap_enabled: '0')
    wait_auth_mode('database')
  end

  it 'refuses a server certificate signed by another CA' do
    flash = webui.save_integration('ldap', ldap_values(ldap_ca_cert: other_ca))
    expect(flash.join(' ')).to match(/certificate|verify|ssl|tls|connect/i)
    expect(manager('integrations', 'names' => %w[ldap_enabled])['ldap_enabled']).not_to eq('1')
  end

  it 'saves the configuration with the CA of the lab' do
    flash = webui.save_integration('ldap', ldap_values)
    expect(flash.join(' ')).not_to match(/error|invalid|could not|failed/i)
    expect(manager('integrations', 'names' => %w[ldap_enabled])['ldap_enabled']).to eq('1')
  end

  it 'Chef changes the authentication to LDAP' do
    wait_auth_mode('ldap')
    expect(auth_mode).to eq('ldap')
  end

  it 'a user of the administrators group logs in as administrator' do
    expect(ldap_login('alice').logged_in?).to be(true)
    expect(manager('user', 'login' => 'alice')['role']).to eq('administrator')
  end

  it 'a user of the analysts group logs in as security analyst' do
    expect(ldap_login('bob').logged_in?).to be(true)
    expect(manager('user', 'login' => 'bob')['role']).to eq('security_analyst')
  end

  it 'a user outside the allowed groups cannot log in' do
    expect(ldap_login('carol').logged_in?).to be(false)
  end

  it 'a wrong password cannot log in' do
    session = WebuiSession.new
    session.login('alice', 'not-the-password', auth_method: 'ldap')
    expect(session.logged_in?).to be(false)
  end

  it 'the local users still log in' do
    session = WebuiSession.new
    session.login(IntegrationsLab::ADMIN_LOGIN, IntegrationsLab.admin_password)
    expect(session.logged_in?).to be(true)
  end
end
