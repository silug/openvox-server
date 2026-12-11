# frozen_string_literal: true

require 'spec_helper'
require 'json'
require 'rack/test'
require 'tmpdir'
require_relative '../support/pki'

# Boots OpenVox for real (in a temporary confdir/codedir) and sends requests
# through the whole Rack application. TLS is Puma's job and is not exercised
# here: the verified peer certificate is injected the way Puma provides it.
RSpec.describe 'OpenVox::RackServer::App' do
  include Rack::Test::Methods

  # rubocop:disable RSpec/BeforeAfterAll -- booting OpenVox is process-global
  before(:all) do
    @dir = Dir.mktmpdir('openvox-rack-spec')
    env_dir = File.join(@dir, 'code/environments/production')
    FileUtils.mkdir_p([File.join(env_dir, 'manifests'), File.join(env_dir, 'modules/demo/files')])
    File.write(File.join(env_dir, 'manifests/site.pp'), <<~PP)
      node default {
        notify { "hello ${trusted['certname']} from ${facts['spec_fact']}": }
        file { '/tmp/demo': source => 'puppet:///modules/demo/demo.txt' }
      }
    PP
    File.write(File.join(env_dir, 'modules/demo/files/demo.txt'), "demo content\n")

    @pki = TestPKI.new
    @auth_conf = REPO_AUTH_CONF
    config = OpenVox::RackServer::Config.from_env(
      'OPENVOX_CONFDIR' => File.join(@dir, 'conf'), 'OPENVOX_CODEDIR' => File.join(@dir, 'code'),
      'OPENVOX_VARDIR' => File.join(@dir, 'var'), 'OPENVOX_LOGDIR' => File.join(@dir, 'log'),
      'OPENVOX_RUNDIR' => File.join(@dir, 'run'), 'OPENVOX_AUTH_CONF' => @auth_conf,
      'OPENVOX_LOG_LEVEL' => 'err', 'OPENVOX_WORKERS' => '0'
    )
    OpenVox::RackServer.boot!(config)
    FileUtils.mkdir_p(File.dirname(Puppet[:hostcrl]))
    File.write(Puppet[:hostcrl], @pki.crl.to_pem)
    @app = OpenVox::RackServer.app
  end

  after(:all) { FileUtils.rm_rf(@dir) }
  # rubocop:enable RSpec/BeforeAfterAll

  let(:app) { @app }
  let(:web01) { @pki.issue('web01.example.test') }

  def as(cert)
    { 'puma.peercert' => cert, 'REMOTE_ADDR' => '127.0.0.1',
      'HTTP_ACCEPT' => 'application/vnd.puppet.rich+json, application/json' }
  end

  def catalog_request(node, cert, extra = {})
    facts = { 'name' => node, 'values' => { 'spec_fact' => 'rack' } }
    post("/puppet/v3/catalog/#{node}",
         { 'environment' => 'production', 'facts_format' => 'application/json',
           'facts' => JSON.generate(facts) }.merge(extra),
         as(cert))
  end

  it 'compiles a catalog for the authenticated node' do
    catalog_request('web01.example.test', web01)
    expect(last_response.status).to eq(200)
    expect(last_response.headers['x-puppet-version']).to eq(Puppet.version)
    catalog = JSON.parse(last_response.body)
    titles = catalog['resources'].map { |r| r['title'] }
    expect(titles).to include('hello web01.example.test from rack')
  end

  it "refuses another node's catalog" do
    catalog_request('db01.example.test', web01)
    expect(last_response.status).to eq(403)
  end

  it 'ignores a client-supplied node or authenticated parameter' do
    catalog_request('web01.example.test', web01, 'node' => 'db01.example.test', 'authenticated' => 'false')
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include('hello web01.example.test')
  end

  it 'refuses requests without a certificate' do
    catalog_request('web01.example.test', nil)
    expect(last_response.status).to eq(403)
  end

  it 'refuses a revoked certificate as soon as the CRL file changes' do
    cert = @pki.issue('revoked.example.test')
    get('/puppet/v3/environments', {}, as(cert))
    expect(last_response.status).to eq(200)

    @pki.revoke(cert)
    sleep 0.01 # ensure a new mtime
    File.write(Puppet[:hostcrl], @pki.crl.to_pem)
    get('/puppet/v3/environments', {}, as(cert))
    expect(last_response.status).to eq(403)
    expect(last_response.body).to include('revoked')
  end

  it 'serves module file content' do
    get('/puppet/v3/file_content/modules/demo/demo.txt', { 'environment' => 'production' },
        as(web01).merge('HTTP_ACCEPT' => 'application/octet-stream'))
    expect(last_response.status).to eq(200)
    expect(last_response.body).to eq("demo content\n")
  end

  it 'serves file metadata' do
    get('/puppet/v3/file_metadata/modules/demo/demo.txt', { 'environment' => 'production' }, as(web01))
    expect(last_response.status).to eq(200)
    expect(JSON.parse(last_response.body)['checksum']['value']).to match(/\A\{sha256\}/)
  end

  it 'accepts the node\'s own report' do
    report = Puppet::Transaction::Report.new('apply', nil, 'production')
    report.host = 'web01.example.test'
    put('/puppet/v3/report/web01.example.test?environment=production', report.render(:json),
        as(web01).merge('CONTENT_TYPE' => 'application/json'))
    expect(last_response.status).to eq(200)
  end

  it 'answers the simple status endpoint without a certificate' do
    get('/status/v1/simple', {}, as(nil))
    expect(last_response.status).to eq(200)
    expect(last_response.body).to eq('running')
  end

  it 'returns 404 for the CA when no CA URL is configured' do
    get('/puppet-ca/v1/certificate/ca', {}, as(nil))
    expect(last_response.status).to eq(404)
  end

  it 'flushes the environment cache only for pp_cli_auth certificates' do
    delete('/puppet-admin-api/v1/environment-cache', {}, as(web01))
    expect(last_response.status).to eq(403)

    delete('/puppet-admin-api/v1/environment-cache', {}, as(@pki.issue('admin', cli_auth: true)))
    expect(last_response.status).to eq(204)
  end
end
