# frozen_string_literal: true

require_relative 'integrations_helper'

# OTRS / Znuny (action of a playbook): the ticket is created in Znuny; an
# error of Znuny (answered with HTTP 200) is an error, not a success
describe 'OTRS integration (Znuny)' do
  before(:all) do
    o = lab['otrs']
    @flash = webui.save_integration('otrs', otrs_key_post: o['base_url'], otrs_web_service: o['web_service'],
                                            create_ticket_route_mapping: o['route'], otrs_username: o['username'],
                                            otrs_password: o['password'])
  end

  def create_ticket(customer, queue_id: nil)
    manager('response_action', 'service' => 'otrs', 'action' => 'create_ticket',
                               'params' => { 'ticket_title' => 'Nightly integrations test', 'customer_user' => customer,
                                             'queue_id' => queue_id,
                                             'article_subject' => 'Nightly integrations test',
                                             'article_body' => 'Ticket of the integration tests' })['output']
  end

  it 'saves the configuration' do
    expect(@flash.join(' ')).not_to match(/error|invalid/i)
  end

  it 'creates a ticket in Znuny' do
    out = create_ticket(lab['otrs']['customer_user'])
    expect(out).to match(/TicketNumber/), out
    expect(out).not_to match(/OTRS error/)
  end

  it 'an error of Znuny (a queue that does not exist) is not a success' do
    out = create_ticket(lab['otrs']['customer_user'], queue_id: 99_999)
    expect(out).to match(/error/i)
    expect(out).not_to match(/TicketNumber/)
  end
end
