# frozen_string_literal: true

require 'spec_helper'
require_relative '../../lib/openvox/rack_server/ca_proxy'

RSpec.describe OpenVox::RackServer::CAProxy do
  subject(:proxy) { described_class.new('https://ca.example.test:8140', ca_file: '/nonexistent') }

  it 'forwards the agent bootstrap endpoints' do
    expect(proxy.forwards?('GET', '/puppet-ca/v1/certificate/ca')).to be(true)
    expect(proxy.forwards?('GET', '/puppet-ca/v1/certificate/node1.example.test')).to be(true)
    expect(proxy.forwards?('GET', '/puppet-ca/v1/certificate_revocation_list/ca')).to be(true)
    expect(proxy.forwards?('PUT', '/puppet-ca/v1/certificate_request/node1.example.test')).to be(true)
    expect(proxy.forwards?('GET', '/puppet-ca/v1/certificate_request/node1.example.test')).to be(true)
  end

  it 'does not forward anything that would act on the server identity or administer the CA' do
    expect(proxy.forwards?('POST', '/puppet-ca/v1/certificate_renewal')).to be(false)
    expect(proxy.forwards?('GET', '/puppet-ca/v1/expirations')).to be(false)
    expect(proxy.forwards?('PUT', '/puppet-ca/v1/certificate_status/node1')).to be(false)
    expect(proxy.forwards?('POST', '/puppet-ca/v1/sign')).to be(false)
    expect(proxy.forwards?('PUT', '/puppet-ca/v1/clean')).to be(false)
    expect(proxy.forwards?('DELETE', '/puppet-ca/v1/certificate_request/node1')).to be(false)
    expect(proxy.forwards?('GET', '/puppet-ca/v1/certificate/a/../../certificate_status/x')).to be(false)
  end

  it 'answers 404 without contacting the CA for other paths' do
    status, = proxy.call('REQUEST_METHOD' => 'POST', 'PATH_INFO' => '/puppet-ca/v1/certificate_renewal')
    expect(status).to eq(404)
  end
end
