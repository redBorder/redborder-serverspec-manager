# frozen_string_literal: true

require 'serverspec'
require 'net/ssh'
require 'tempfile'
require 'json'

set :backend, :ssh
set :disable_sudo, true

# spec/spec_helper.rb

# Check if IS_CLUSTER environment variable is already set
ENV['IS_CLUSTER'] ||= 'true' unless ENV.key?('IS_CLUSTER') && ENV['IS_CLUSTER'] == 'false'

# ssh setup
ENV['TARGET_HOST'] ||= '10.0.209.20'
host = ENV['TARGET_HOST']
options = Net::SSH::Config.for(host)
set :host, options[:host_name] || host
options[:user] ||= ENV['LOGIN_USERNAME'] || 'root'

options[:password] = if ENV['ASK_LOGIN_PASSWORD']
                       ask("\nEnter login password: ") { |q| q.echo = false }
                     else
                       ENV['LOGIN_PASSWORD'] || 'redborder'
                     end
set :ssh_options, options

# Consul
CONSUL_API = 'http://localhost:8500/v1'
# A node can leave consul for a few seconds while chef reconfigures it (e.g. when another node or a
# sensor joins the cluster): wait up to CONSUL_WAIT seconds for every node to be healthy again.
CONSUL_WAIT = Integer(ENV['CONSUL_WAIT'] || 90)
CONSUL_POLL = 5

# { node => registered with an address and every check passing } for a consul service, retried
# while some node is not healthy. Empty when the service is not registered (not retried).
def consul_registration(service)
  deadline = Time.now + CONSUL_WAIT
  loop do
    registration = consul_health(service)
    return registration || {} if registration&.values&.all? || Time.now >= deadline

    sleep CONSUL_POLL
  end
end

# One query to the health endpoint (the catalog and the health lists are not in the same order).
# nil when consul does not answer (it may be restarting).
def consul_health(service)
  entries = JSON.parse(command("curl -s #{CONSUL_API}/health/service/#{service}").stdout)
  entries.each_with_object({}) do |entry, registration|
    node = entry.dig('Node', 'Node')
    registration[node] = registration.fetch(node, true) && consul_entry_healthy?(entry)
  end
rescue JSON::ParserError
  nil
end

def consul_entry_healthy?(entry)
  !entry.dig('Node', 'Address').to_s.empty? && entry['Checks'].to_a.all? { |check| check['Status'] == 'passing' }
end
