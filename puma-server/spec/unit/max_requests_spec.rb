# frozen_string_literal: true

require 'spec_helper'
require 'puppet'
require_relative '../../lib/openvox/rack_server/app'

RSpec.describe OpenVox::RackServer::MaxRequests do
  let(:inner) { ->(_env) { [200, {}, ['ok']] } }

  it 'schedules the worker to exit after its Nth response, once' do
    mw = described_class.new(inner, 3)
    envs = Array.new(5) { { 'rack.after_reply' => [] } }
    envs.each { |e| expect(mw.call(e)).to eq([200, {}, ['ok']]) }
    expect(envs.map { |e| e['rack.after_reply'].size }).to eq([0, 0, 1, 0, 0])

    allow(Process).to receive(:kill)
    allow(Puppet).to receive(:notice)
    envs[2]['rack.after_reply'].first.call
    expect(Process).to have_received(:kill).with(:TERM, Process.pid)
  end
end
