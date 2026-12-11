# frozen_string_literal: true

# Creates N benchmark nodes in WORK_DIR/nodes: for each, a key, a certificate
# signed by the sandbox CA (via its HTTP API; the sandbox autosigns) and a
# facts file derived from this machine's real facts.
#
#   ruby make-nodes.rb WORK_DIR [COUNT] [CA_URL]
#
# Roles rotate webserver, database, all.

require 'fileutils'
require 'json'
require 'net/http'
require 'openssl'

work = File.expand_path(ARGV.fetch(0))
count = Integer(ARGV.fetch(1, '24'))
ca = URI(ARGV.fetch(2, 'https://localhost:8140'))
roles = %w[webserver database all]
ca_file = File.join(work, 'confdir/ssl/certs/ca.pem')

# Facts as an agent sends them, including module (pluginsync) facts such as
# stdlib's root_home: set FACTS_JSON to the output of
# `puppet facts show --render-as json` from an agent that has synced plugins.
# Falls back to plain facter, which lacks those facts.
base_facts = if ENV['FACTS_JSON']
               JSON.parse(File.read(ENV['FACTS_JSON']))
             else
               JSON.parse(`#{ENV.fetch('FACTER_BIN', '/opt/puppetlabs/bin/facter')} --json 2>/dev/null`)
             end
base_facts = base_facts['values'] if base_facts.key?('values')
raise 'no facts' if base_facts.empty?

http = Net::HTTP.new(ca.host, ca.port)
http.use_ssl = true
http.ca_file = ca_file
http.start do
  count.times do |i|
    name = format('node%03d.bench.test', i + 1)
    dir = File.join(work, 'nodes', name)
    FileUtils.mkdir_p(dir)

    unless File.exist?(File.join(dir, 'cert.pem'))
      key = OpenSSL::PKey::RSA.new(2048)
      csr = OpenSSL::X509::Request.new
      csr.version = 0
      csr.subject = OpenSSL::X509::Name.new([['CN', name]])
      csr.public_key = key.public_key
      csr.sign(key, OpenSSL::Digest.new('SHA256'))

      res = http.send_request('PUT', "/puppet-ca/v1/certificate_request/#{name}", csr.to_pem,
                              'Content-Type' => 'text/plain')
      raise "CSR for #{name} failed: #{res.code} #{res.body}" unless res.code.start_with?('2')

      res = http.get("/puppet-ca/v1/certificate/#{name}")
      raise "No certificate for #{name}: #{res.code} #{res.body}" unless res.code == '200'

      File.write(File.join(dir, 'key.pem'), key.to_pem, perm: 0o600)
      File.write(File.join(dir, 'cert.pem'), res.body)
    end

    facts = Marshal.load(Marshal.dump(base_facts))
    short = name.split('.').first
    facts['networking']['hostname'] = short
    facts['networking']['fqdn'] = name
    facts['networking']['domain'] = 'bench.test'
    facts['clientcert'] = name
    facts['bench_role'] = roles[i % roles.size]
    File.write(File.join(dir, 'facts.json'), JSON.generate(facts))
    puts "#{name} (#{facts['bench_role']})"
  end
end
