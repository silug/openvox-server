# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'puppet'
require_relative '../../lib/openvox/rack_server/environment_cache'

RSpec.describe OpenVox::RackServer::EnvironmentCache do
  around do |ex|
    Dir.mktmpdir { |d| @file = File.join(d, 'gen'); ex.run }
  end

  let(:environments) { double('environments', clear_all: nil) }

  before do
    allow(Puppet).to receive(:lookup).with(:environments).and_return(environments)
    allow(Puppet).to receive(:notice)
  end

  it 'clears every worker that sees a flush from another worker, once' do
    worker_a = described_class.new(@file)
    worker_b = described_class.new(@file)

    worker_a.flush!
    expect(environments).to have_received(:clear_all).once # worker A itself

    worker_b.refresh!
    worker_b.refresh!
    expect(environments).to have_received(:clear_all).twice # plus worker B, only once
  end

  it 'does nothing when nobody has flushed' do
    described_class.new(@file).refresh!
    expect(environments).not_to have_received(:clear_all)
  end
end
