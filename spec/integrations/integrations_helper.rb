# frozen_string_literal: true

# Integration tests of the manager against the integrations lab
# (integrations-lab/, a VM with docker compose: LDAP, Keycloak, GLPI, Znuny,
# TAXII, Zabbix and mocks for syslog, the API call and Trend Micro).
#
# Each test configures an integration in the webui as a user does (the form
# of /integrations/<page>), runs what it triggers and checks the result in
# the lab or in the manager.
#
# Environment:
#   TARGET_HOST   manager (spec_helper: SSH as root)
#   LAB_HOST      VM of the lab (default 10.0.209.19), SSH as root
#   LAB_PASSWORD  its root password (default redborder)
#   LAB_JSON      or a local copy of state/lab.json of the lab

require 'spec_helper'
require 'base64'
require 'cgi'
require 'json'
require 'net/http'
require 'net/ssh'
require 'openssl'
require 'securerandom'
require 'uri'

set :os, family: 'redhat', release: '9', arch: 'x86_64'

module IntegrationsLab
  LAB_DIR = '/opt/integrations-lab'
  TOOL = File.expand_path('support/manager_tool.rb', __dir__)
  ADMIN_LOGIN = 'integrations_test'
  # One state for the whole run: module_function copies the methods into each
  # example group, with their own instance variables
  STATE = {} # rubocop:disable Style/MutableConstant -- the state of the run, filled while it goes

  module_function

  def lab
    STATE[:lab] ||= JSON.parse(ENV['LAB_JSON'] ? File.read(ENV['LAB_JSON']) : read_lab_json)
  end

  def read_lab_json
    host = ENV['LAB_HOST'] || '10.0.209.19'
    Net::SSH.start(host, 'root', password: ENV['LAB_PASSWORD'] || 'redborder', non_interactive: true,
                                 verify_host_key: :never, timeout: 20) do |ssh|
      ssh.exec!("cat #{LAB_DIR}/state/lab.json")
    end
  rescue StandardError => e
    raise "integrations lab not available at #{host} (#{LAB_DIR}/state/lab.json): #{e.class}: #{e.message}"
  end

  # ------------------------------------------------------------------
  # The webui of the manager (rails runner, as the user of the service)
  # ------------------------------------------------------------------

  def ruby_env
    STATE[:ruby_env] ||= begin
      out = Specinfra::Runner.run_command("grep -oE 'rvm use [^ ]+' #{WEBUI_SCRIPT} | head -1").stdout
      out.split.last || 'default'
    end
  end

  # A command of support/manager_tool.rb on the manager; its result
  def manager(command, args = {})
    remote = "/tmp/integrations_test_tool_#{SecureRandom.hex(4)}.rb"
    payload = Base64.strict_encode64(File.read(TOOL))
    Specinfra::Runner.run_command("echo #{payload} | base64 -d > #{remote} && chmod 644 #{remote}")
    arg = Base64.strict_encode64(args.merge('admin' => ADMIN_LOGIN).to_json)
    script = 'export rvm_silence_path_mismatch_check_flag=1; source /etc/profile.d/rvm.sh; ' \
             "rvm use #{ruby_env} >/dev/null; cd /var/www/rb-rails && " \
             "RAILS_ENV=production bundle exec rails runner #{remote} #{command} #{arg}"
    out = Specinfra::Runner.run_command("runuser -u webui -- bash -c '#{script}' 2>&1; rm -f #{remote}").stdout
    line = out.lines.reverse.find { |l| l.start_with?('RESULT ') }
    raise "manager #{command}: no result:\n#{out.lines.last(15).join}" unless line

    data = JSON.parse(line.sub('RESULT ', ''))
    raise "manager #{command}: #{data['error']}\n#{Array(data['backtrace']).join("\n")}" unless data['ok']

    data['result']
  end

  WAKEUP_CHEF = '/usr/lib/redborder/bin/rb_wakeup_chef.sh'
  WEBUI_CONFIG = '/var/www/rb-rails/config/redborder_config.yml'
  WEBUI_SCRIPT = '/usr/lib/redborder/bin/rb_webui.sh'

  # Wakes up chef-client in every node of the cluster (it does not wait)
  def chef_client_everywhere
    Specinfra::Runner.run_command("#{WAKEUP_CHEF} -c 2>&1").stdout
  end

  # The nodes that serve the webui: nginx of the target balances the requests
  # among them (upstream webui), so what a test prepares in the files of the
  # webui must be in all of them. Their addresses from cluster_members.json
  def webui_nodes
    STATE[:webui_nodes] ||= begin
      upstream = Specinfra::Runner.run_command("sed -n '/upstream webui/,/}/p' /etc/nginx/conf.d/webui.conf").stdout
      members = cluster_members
      nodes = upstream.scan(/^\s*server\s+([^:\s;]+)/).flatten.map do |server|
        next ENV['TARGET_HOST'] if %w[127.0.0.1 localhost].include?(server)

        info = members.values.find { |m| m['name'] == server.split('.').first }&.dig('info') || {}
        info['ip'] || server
      end
      nodes.empty? ? [ENV['TARGET_HOST']] : nodes.uniq
    end
  end

  def cluster_members
    JSON.parse(Specinfra::Runner.run_command('cat /etc/redborder/cluster_members.json').stdout)['members'] || {}
  rescue JSON::ParserError
    {}
  end

  # A command as root in a node of the webui: [exit status, output]
  def node_run(node, cmd)
    if node == ENV['TARGET_HOST']
      result = Specinfra::Runner.run_command(cmd)
      return [result.exit_status, result.stdout + result.stderr]
    end

    login = { password: ENV['LOGIN_PASSWORD'] || 'redborder', non_interactive: true, verify_host_key: :never,
              timeout: 20 }
    Net::SSH.start(node, ENV['LOGIN_USERNAME'] || 'root', **login) do |ssh|
      out = +''
      status = nil
      ssh.open_channel do |channel|
        channel.exec(cmd) do |_, ok|
          raise "#{node}: cannot run #{cmd}" unless ok

          channel.on_data { |_, data| out << data }
          channel.on_extended_data { |_, _, data| out << data }
          channel.on_request('exit-status') { |_, data| status = data.read_long }
        end
      end
      ssh.loop
      [status, out]
    end
  end

  def node_sh(node, cmd)
    status, out = node_run(node, cmd)
    raise "#{node}: #{cmd}: #{out}" unless status.to_i.zero?

    out
  end

  def auth_mode(node = ENV['TARGET_HOST'])
    node_run(node, "grep -m1 -oP 'authentication_mode:\\s*\\K\\S+' #{WEBUI_CONFIG}").last.strip
  end

  # The authentication of the webui comes from Chef (role attributes
  # ldap_enabled and sso_enabled): runs it until the webui of this node has
  # the mode, and waits for the webui to answer again (Chef restarts it)
  def wait_auth_mode(mode, timeout: 900)
    wait_chef("the authentication mode #{mode}", timeout: timeout) { |node| auth_mode(node) == mode }
  end

  # Runs Chef until the block is true in every node of the webui (the requests
  # go to any of them), and waits for the webui to answer again (Chef restarts
  # it when its configuration changes)
  def wait_chef(what, timeout: 900, &done)
    deadline = Time.now + timeout
    until webui_nodes.all?(&done)
      raise "not #{what} in every node after #{timeout} s" if Time.now > deadline

      chef_client_everywhere
      sleep 60
    end
    # The restart of the webui is a delayed notification: at the end of the run
    eventually(timeout: 600, every: 10) do
      # [c]: so that the command line of this shell does not match itself
      webui_nodes.all? do |node|
        node_run(node, 'systemctl is-active chef-client >/dev/null && ' \
                       '! pgrep -f "[c]inc-client worker|[c]hef-client worker" >/dev/null').first.to_i.zero?
      end && webui_up?
    end
  end

  def webui_up?
    http(:get, "#{WebuiSession.new.base}/users/login").code.to_i == 200
  rescue StandardError
    false
  end

  # ------------------------------------------------------------------
  # Waits and HTTP
  # ------------------------------------------------------------------

  def eventually(timeout: 120, every: 5)
    deadline = Time.now + timeout
    loop do
      result = yield
      return result if result

      raise "not true after #{timeout} s" if Time.now > deadline

      sleep every
    end
  end

  def http(method, url, body: nil, headers: {}, verify: false)
    uri = URI(url)
    req = Net::HTTP.const_get(method.to_s.capitalize).new(uri)
    headers.each { |k, v| req[k] = v }
    req.body = body if body
    verify_mode = verify ? OpenSSL::SSL::VERIFY_PEER : OpenSSL::SSL::VERIFY_NONE
    Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https', open_timeout: 15, read_timeout: 60,
                                        verify_mode: verify_mode) do |h|
      h.request(req)
    end
  end

  def http_json(method, url, body: nil, headers: {})
    res = http(method, url, body: body&.to_json, headers: { 'Content-Type' => 'application/json' }.merge(headers))
    [res.code.to_i, parse_json(res.body)]
  end

  # The body as JSON, or as it is
  def parse_json(body)
    JSON.parse(body)
  rescue JSON::ParserError, TypeError
    body
  end

  # The mocks of the lab: what they received and their reset
  def mocks(kind)
    _, body = http_json(:get, "#{lab['mocks']['url']}/_received/#{kind}",
                        headers: { 'X-Mocks-Token' => lab['mocks']['token'] })
    body
  end

  def reset_mocks
    http_json(:post, "#{lab['mocks']['url']}/_reset", headers: { 'X-Mocks-Token' => lab['mocks']['token'] })
  end
end

# A browser session in the webui: cookies, the CSRF token of each page, forms
class WebuiSession
  attr_reader :base, :last, :hops

  def initialize(base = "https://#{ENV['TARGET_HOST']}")
    @base = base
    # A jar per host and port: the SAML login goes through the IdP
    @cookies = Hash.new { |h, k| h[k] = {} }
  end

  def jar(uri)
    @cookies["#{uri.host}:#{uri.port}"]
  end

  def request(method, path, form: nil, headers: {}, follow: true)
    url = path.start_with?('http') ? path : "#{base}#{path}"
    # The redirects of the last request, to see where a flow ended
    @hops = []
    10.times do
      uri = URI(url)
      req = Net::HTTP.const_get(method.to_s.capitalize).new(uri)
      req['Cookie'] = jar(uri).map { |k, v| "#{k}=#{v}" }.join('; ') if jar(uri).any?
      headers.each { |k, v| req[k] = v }
      req.set_form_data(form) if form
      res = send_request(uri, req, retry_restart: method == :get)
      Array(res.get_fields('set-cookie')).each do |c|
        name, value = c.split(';').first.split('=', 2)
        jar(uri)[name] = value
      end
      @last = res
      @hops << "#{method.to_s.upcase} #{uri.path} -> #{res.code}#{res['location'] ? " #{res['location']}" : ''}"
      return res unless follow && res.is_a?(Net::HTTPRedirection)

      url = URI.join(url, res['location']).to_s
      method = :get
      form = nil
    end
    @last
  end

  def get(path)
    request(:get, path)
  end

  # Chef restarts the webui when its configuration changes (e.g. the
  # authentication mode), at any moment of a test: nginx answers 502 while it
  # starts (in a cluster it sends the request to another manager). A GET is
  # tried again for up to 3 minutes; a POST is never repeated
  WEBUI_RESTARTING = %w[502 503 504].freeze

  def send_request(uri, req, retry_restart: false)
    deadline = Time.now + 180
    loop do
      res = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https', verify_mode: OpenSSL::SSL::VERIFY_NONE,
                                                open_timeout: 15, read_timeout: 120) { |h| h.request(req) }
      return res unless retry_restart && WEBUI_RESTARTING.include?(res.code) && Time.now < deadline

      sleep 5
    end
  end

  def csrf(html)
    html[/name="csrf-token" content="([^"]+)"/, 1] || html[/name="authenticity_token" value="([^"]+)"/, 1]
  end

  # Login of the login page; the path where it ended
  def login(username, password, auth_method: 'database')
    page = get('/users/login').body
    request(:post, '/users/login', form: { 'authenticity_token' => csrf(page), 'user[username]' => username,
                                           'user[password]' => password, 'auth_method' => auth_method })
    URI(@last.uri.to_s).path
  end

  # The account page of the user: every role sees it (not the overview: a
  # security analyst does not), without session it redirects to the login
  def logged_in?
    res = request(:get, '/users/edit', follow: false)
    res.code.to_i == 200
  end

  def html_attr(tag, name)
    tag[/\s#{name}="([^"]*)"/m, 1]&.then { |v| CGI.unescapeHTML(v) }
  end

  # The fields of the first form of a page whose action matches, as the
  # browser sends them: text, hidden and password inputs, checked checkboxes
  # and radios, the selected option of selects (the first one if none) and
  # textareas. A multiple select gives an array
  def form_fields(html, action)
    form = html.scan(%r{<form\b[^>]*>.*?</form>}m).find do |f|
      html_attr(f[/<form\b[^>]*>/m], 'action').to_s.end_with?(action)
    end
    raise "no form #{action} in the page" unless form

    fields = {}
    form.scan(/<input\b[^>]*>/m).each do |tag|
      name = html_attr(tag, 'name') or next
      type = (html_attr(tag, 'type') || 'text').downcase
      next if %w[submit button file image reset].include?(type)
      next if %w[checkbox radio].include?(type) && tag !~ /\schecked\b/

      add_field(fields, name, html_attr(tag, 'value') || (type == 'checkbox' ? 'on' : ''))
    end
    form.scan(%r{<select\b([^>]*)>(.*?)</select>}m).each do |tag, options|
      name = html_attr(tag, 'name') or next
      selected = options.scan(/<option\b[^>]*>/m).select { |o| o =~ /\sselected\b/ }
      selected = options.scan(/<option\b[^>]*>/m).first(1) if selected.empty? && tag !~ /\smultiple\b/
      selected.each { |o| add_field(fields, name, html_attr(o, 'value').to_s) }
    end
    form.scan(%r{<textarea\b([^>]*)>(.*?)</textarea>}m).each do |tag, text|
      name = html_attr(tag, 'name') or next
      add_field(fields, name, CGI.unescapeHTML(text.sub(/\A\n/, '')))
    end
    fields
  end

  def add_field(fields, name, value)
    if name.end_with?('[]')
      (fields[name] ||= []) << value
    else
      fields[name] = value
    end
  end

  # Sends a form of a page with these values over the ones of the page;
  # fails if a field is not in the form (the page changed). The notices of
  # the page it ends in
  def submit(page_path, action, values)
    html = get(page_path).body
    raise "#{page_path}: #{@last.code}" unless @last.code.to_i == 200

    fields = form_fields(html, action)
    values.each do |name, value|
      next if value.nil? && !fields.key?(name)
      raise "#{page_path} has no field #{name}" unless fields.key?(name) || html.include?("name=\"#{name}\"")

      # nil: the field is not sent (one that the JS of the page fills)
      value.nil? ? fields.delete(name) : fields[name] = value
    end
    # A page loaded in a modal (data-remote form) has no token: the browser
    # sends the one of the page that opened it
    fields['authenticity_token'] = csrf(html) || csrf(get('/users/edit').body)
    request(:post, action, form: fields)
    raise "#{action}: HTTP #{@last.code}" if @last.code.to_i >= 500

    flash(@last.body)
  end

  # The form of an integration page, with these values
  def save_integration(page, values)
    submit("/integrations/#{page}", "/integrations/#{page}",
           values.to_h { |key, value| [value.is_a?(Array) ? "integrations[#{key}][]" : "integrations[#{key}]", value] })
  end

  # The notice or alert of the page
  def flash(html)
    html.scan(%r{<div[^>]*class="[^"]*alert[^"]*"[^>]*>(.*?)</div>}m).flatten
        .map { |t| t.gsub(/<[^>]+>/, ' ').gsub(/\s+/, ' ').strip }.reject(&:empty?)
  end
end

module IntegrationsLab
  DEVICE_SOURCES = %w[GLPI Zabbix].freeze
  # The domains of the SSO test: the organization of the SSO users (company
  # of the IdP) hangs from a namespace of a service provider, as in the tree
  # of the webui. In the order they are created
  TEST_DOMAINS = [[6, 'Integrations test SP'], [8, 'Integrations test NS'], [2, 'Integrations test CPD']].freeze
  TEST_DOMAIN = TEST_DOMAINS.last.last

  module_function

  def admin_password
    STATE[:admin_password] ||= "It1!#{SecureRandom.alphanumeric(20)}"
  end

  # The temporary administrator of the tests, logged in the webui
  # (logged in again if the session was lost: Chef restarts the webui)
  def webui
    STATE[:webui] = nil if STATE[:webui] && !STATE[:webui].logged_in?
    STATE[:webui] ||= begin
      session = WebuiSession.new
      path = session.login(ADMIN_LOGIN, admin_password)
      unless session.logged_in?
        raise "the temporary administrator cannot log in the webui (ended at #{path}: " \
              "#{session.flash(session.last.body.to_s).join(' ')})"
      end

      session
    end
  end

  def start
    STATE[:snapshot] = manager('snapshot')
    # Only the devices created by the tests are removed at the end
    STATE[:max_device_id] = manager('max_device_id')['id']
    manager('create_admin', 'login' => ADMIN_LOGIN, 'password' => admin_password)
    reset_mocks
  end

  # The devices of an inventory sync created by the tests
  def new_devices(source)
    manager('devices', 'source' => source, 'after_id' => STATE.fetch(:max_device_id))
  end

  # The deepest first
  def delete_test_domains
    TEST_DOMAINS.reverse_each { |(_type, name)| manager('delete_domain', 'name' => name) }
  end

  def finish(extra_logins: [], extra_emails: [])
    manager('delete_test_incidents')
    # The domains of the SSO test, if a run stopped before removing them
    delete_test_domains
    if STATE[:max_device_id]
      DEVICE_SOURCES.each do |source|
        manager('delete_devices', 'source' => source, 'after_id' => STATE[:max_device_id])
      end
    end
    result = manager('restore')
    manager('delete_users', 'logins' => [ADMIN_LOGIN] + extra_logins, 'emails' => extra_emails)
    result
  end
end

RSpec.configure do |c|
  c.include IntegrationsLab
  c.before(:suite) { IntegrationsLab.start }
  c.after(:suite) do
    result = IntegrationsLab.finish(extra_logins: Array(IntegrationsLab::STATE[:extra_logins]),
                                    extra_emails: Array(IntegrationsLab::STATE[:extra_emails]))
    # LDAP or SSO were on: Chef puts the authentication of the cluster back
    IntegrationsLab.chef_client_everywhere if result && result['chef_changed']
  end
end
