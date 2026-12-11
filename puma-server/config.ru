# frozen_string_literal: true

require_relative 'lib/openvox/rack_server'

OpenVox::RackServer.boot!
run OpenVox::RackServer.app
