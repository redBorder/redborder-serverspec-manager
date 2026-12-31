# frozen_string_literal: true

# Runs inside the webui of the manager (rails runner) for the integration
# tests: rails runner manager_tool.rb <command> <base64 of a JSON of args>.
# Prints one line "RESULT <json>". Uploaded and removed by the tests.

require 'base64'
require 'json'
require 'fileutils'

module ManagerTool
  SNAPSHOT = '/var/www/rb-rails/tmp/integrations_test_snapshot.json'
  # Settings of the SSO page (Tools > General Settings > Single Sign On)
  SSO_SETTINGS = %w[sso_enabled sso_lock_new_users idp_sso_target_url idp_slo_target_url idp_entity_id
                    idp_certificate sp_entity_id sp_name_id_format sp_sso_target sp_sso_binding
                    sso_metadata_signed sso_want_assertions_signed sso_embed_sign sso_authn_requests_signed].freeze
  ROLE_ATTRIBUTES = %w[ldap_enabled sso_enabled].freeze
  TEST_INCIDENT_PREFIX = '[integrations test]'

  module_function

  def admin
    User.find_by(login: ARGV_ARGS.fetch('admin', 'integrations_test')) || User.order(:id).first
  end

  def role_attributes
    role = Chef::Role.manager
    attrs = role.override_attributes['redborder'] || {}
    ROLE_ATTRIBUTES.to_h { |name| [name, attrs[name]] }
  end

  # The values before the tests: the integrations, the SSO settings and the
  # auth attributes of the Chef role. Not overwritten if it exists (a run
  # that stopped in the middle keeps the original values)
  def snapshot(_args)
    return { created: false } if File.exist?(SNAPSHOT)

    data = { integrations: Integration.all.to_h { |i| [i.name, i.value] },
             # The rows that exist (a value can be nil: idp_certificate of the seeds)
             settings: Setting.where(name: SSO_SETTINGS).to_h { |row| [row.name, row.value] },
             role: role_attributes }
    File.write(SNAPSHOT, data.to_json)
    File.chmod(0o600, SNAPSHOT)
    { created: true, integrations: data[:integrations].size }
  end

  def restore(_args)
    return { restored: false } unless File.exist?(SNAPSHOT)

    data = JSON.parse(File.read(SNAPSHOT))
    Integration.where.not(name: data['integrations'].keys).destroy_all
    data['integrations'].each { |name, value| Integration.find_or_initialize_by(name: name).update!(value: value) }
    SSO_SETTINGS.each do |name|
      if data['settings'].key?(name)
        Setting.find_or_initialize_by(name: name).update!(value: data['settings'][name])
      else
        Setting.where(name: name).destroy_all
      end
    end
    chef = false
    if role_attributes != data['role']
      role = Chef::Role.manager
      role.override_attributes['redborder'] ||= {}
      data['role'].each { |name, value| role.override_attributes['redborder'][name] = value }
      role.save
      chef = true
    end
    File.delete(SNAPSHOT)
    { restored: true, chef_changed: chef }
  end

  def create_admin(args)
    user = User.find_or_initialize_by(login: args['login'])
    user.assign_attributes(name: 'Integrations test', email: "#{args['login']}@example.org",
                           password: args['password'], password_confirmation: args['password'],
                           role: :administrator, sensor_id: Sensor.root.id, preferred_locale: 'en')
    user.locked_at = nil if user.respond_to?(:locked_at=)
    user.save!(validate: false)
    { id: user.id }
  end

  # The users of the test: the temporary admin and the ones LDAP or SSO created
  def delete_users(args)
    users = User.where(login: args['logins']).or(User.where(email: args['emails'] || []))
    { deleted: users.destroy_all.map(&:login) }
  end

  def user(args)
    user = User.find_by(login: args['login']) || User.find_by(email: args['login'])
    return { exists: false } unless user

    { exists: true, login: user.login, email: user.email, role: user.role.to_s,
      locked: user.respond_to?(:access_locked?) ? user.access_locked? : !user.locked_at.nil?,
      created_by_sso: user.try(:created_by_sso).to_s, sensor_id: user.sensor_id }
  end

  def settings(args)
    Setting.where(name: args['names']).to_h { |row| [row.name, row.value] }
  end

  def integrations(args)
    Integration.where(name: args['names']).to_h { |i| [i.name, i.value] }
  end

  def last_stored_job(name, since)
    StoredDelayedJob.where(job: name).where('created_at >= ?', since).order(:id).last&.content.to_s
  end

  JOBS = {
    'glpi' => ['GlpiInventoryJob', -> { Redborder::Jobs::GlpiInventoryJob.new(nil, false) }],
    'zabbix' => ['ZabbixInventoryJob', -> { Redborder::Jobs::ZabbixInventoryJob.new(admin.id, false) }],
    'stix' => ['IncidentToStixJob', -> { Redborder::Jobs::IncidentToStixJob.new(admin.id, false) }],
    'syslog' => ['IncidentToSyslogJob', -> { Redborder::Jobs::IncidentToSyslogJob.new(admin.id, false) }]
  }.freeze

  # A job run now, as the Delayed Job worker runs it
  def run_job(args)
    stored, job = JOBS.fetch(args['job'])
    since = Time.now - 1
    error = nil
    begin
      job.call.perform
    rescue StandardError => e
      error = "#{e.class}: #{e.message}"
    end
    { error: error, output: last_stored_job(stored, since).to_s[-4000..] || last_stored_job(stored, since) }
  end

  # The devices of an inventory sync (source GLPI or Zabbix) created after a
  # device id: the ones of the tests, whatever the version stores in
  # external_id
  def devices(args)
    Device.unscoped.where(source: args['source']).where('id > ?', args['after_id'].to_i).order(:id).map do |d|
      { id: d.id, name: d.name, external_id: d.external_id, sensor_id: d.sensor_id,
        ip: d.try(:primary_ip_ipv4)&.to_s }
    end
  end

  def max_device_id(_args)
    { id: Device.unscoped.maximum(:id).to_i }
  end

  def delete_devices(args)
    { deleted: Device.unscoped.where(source: args['source']).where('id > ?', args['after_id'].to_i).destroy_all.size }
  end

  def create_incident(args)
    priority = Priority.find_by(name: args['priority']) || Priority.order(:id).last
    incident = Incident.create!(uuid: SecureRandom.uuid, name: "#{TEST_INCIDENT_PREFIX} #{args['name']}",
                                description: 'Incident of the integration tests of the Nightly',
                                priority: priority, incident_status: IncidentStatus.find_by(name: IncidentStatus::NEW),
                                sensor_id: Sensor.root.id, source: 'integrations test', first_event_at: Time.current,
                                # Syslog and STIX only send the visible incidents
                                visible: true)
    { id: incident.id, uuid: incident.uuid, name: incident.name }
  end

  def update_incident(args)
    incident = Incident.find(args['id'])
    incident.update!(args['attributes'])
    { id: incident.id, name: incident.name }
  end

  # Why the webui refuses a SAML response (production logs only errors): the
  # validation of ruby-saml with the settings of the webui, the attributes and
  # the companies of sso_user_sensor_map.yml
  def saml_check(args)
    settings = Devise.saml_config
    drift = Devise.allowed_clock_drift_in_seconds.to_i
    response = OneLogin::RubySaml::Response.new(args['response'], settings: settings, allowed_clock_drift: drift)
    valid = response.is_valid?
    # The login as Devise does it (validator and creation of the user), rolled
    # back, with the messages of the webui at info level
    logs = StringIO.new
    previous = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(logs).tap { |logger| logger.level = :info }
    login = begin
      ActiveRecord::Base.transaction do
        user = User.authenticate_with_saml(response, nil)
        result = user ? { login: user.login, email: user.email, role: user.role, sensor_id: user.sensor_id } : nil
        raise ActiveRecord::Rollback
      ensure
        @login_result = result
      end
      @login_result
    rescue StandardError => e
      "#{e.class}: #{e.message}"
    ensure
      Rails.logger = previous
    end
    { valid: valid, errors: response.errors, login: login, log: logs.string.lines.last(15).join,
      name_id: safely { response.name_id }, issuers: safely { response.issuers },
      destination: safely { response.destination }, acs_url: settings.assertion_consumer_service_url,
      sp_entity_id: settings.sp_entity_id, attributes: safely({}) { response.attributes.all.to_h },
      sensor_map: RedBorder::SSO_USER_SENSOR_MAP,
      authentication_mode: RedBorder::CONFIG[:authentication_mode] }
  end

  # A domain by name, with the SSO organization of its Chef role
  def domain(args)
    sensor = Sensor.find_by(name: args['name'], type: Sensor::DOMAIN)
    return { exists: false } unless sensor

    { exists: true, id: sensor.id, domain_type: sensor.domain_type, parent_id: sensor.parent_id,
      sso_organization: sensor.chef_role.override_attributes.dig('redborder', 'sso_idp_organization_name') }
  end

  # The domain of a test, with its Chef role
  def delete_domain(args)
    sensors = Sensor.where(name: args['name'], type: Sensor::DOMAIN)
    { deleted: sensors.map(&:destroy).size }
  end

  # A value of a SAML response that may not parse
  def safely(default = nil)
    yield
  rescue StandardError
    default
  end

  # The domain for the company of the SSO users (sso_user_sensor_map.yml)
  def root_domain(_args)
    root = Sensor.root
    { id: root.id, type: root.type }
  end

  def delete_test_incidents(_args)
    { deleted: Incident.where('name LIKE ?', "#{TEST_INCIDENT_PREFIX}%").destroy_all.size }
  end

  # The action of a playbook (response action) as the job of the playbook runs it
  def response_action(args)
    since = Time.now - 1
    # Symbol keys, as the incident page and the playbooks send them
    params = (args['params'] || {}).deep_symbolize_keys
    Redborder::Jobs::ResponseActionJob.new(false, admin.id, nil, args['service'], args['action'], params).perform
    { output: last_stored_job('ResponseActionJob', since) }
  end

  def run(command, args)
    raise ArgumentError, "unknown command #{command}" unless respond_to?(command)

    public_send(command, args)
  end
end

ARGV_ARGS = ARGV[1] ? JSON.parse(Base64.strict_decode64(ARGV[1])) : {}
begin
  result = ManagerTool.run(ARGV[0].to_s, ARGV_ARGS)
  puts "RESULT #{{ ok: true, result: result }.to_json}"
rescue StandardError => e
  puts "RESULT #{{ ok: false, error: "#{e.class}: #{e.message}", backtrace: e.backtrace.first(5) }.to_json}"
end
