# frozen_string_literal: true

require_relative '../lib/openvox/rack_server'
OpenVox::RackServer::LoadPath.setup!
require_relative '../lib/openvox/rack_server/authorizer'

REPO_AUTH_CONF = File.expand_path('../../ezbake/config/conf.d/auth.conf', __dir__)

RSpec.configure do |c|
  c.disable_monkey_patching!
  c.order = :random
end
