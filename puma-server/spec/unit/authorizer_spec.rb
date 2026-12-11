# frozen_string_literal: true

require 'spec_helper'

RSpec.describe OpenVox::RackServer::Authorizer do
  Identity = OpenVox::RackServer::Authorizer::Identity

  def node(name, extensions = {})
    Identity.new(name, extensions, true)
  end

  def rules(*list)
    described_class.new('authorization' => { 'version' => 1, 'rules' => list })
  end

  context "with openvox-server's packaged auth.conf" do
    subject(:authz) { described_class.from_file(REPO_AUTH_CONF) }

    let(:anon) { Identity.anonymous }

    it 'lets a node fetch its own catalog' do
      expect(authz.authorize('POST', '/puppet/v3/catalog/web01.example.test', {}, node('web01.example.test'))).to be_allowed
    end

    it "refuses a node another node's catalog" do
      result = authz.authorize('GET', '/puppet/v3/catalog/db01.example.test', {}, node('web01.example.test'))
      expect(result).not_to be_allowed
      expect(result.rule_name).to eq('puppetlabs v3 catalog from agents')
    end

    it 'refuses a catalog to a request without a certificate' do
      expect(authz.authorize('GET', '/puppet/v3/catalog/web01', {}, anon)).not_to be_allowed
    end

    it 'does not treat a certname with a matching prefix or suffix as the node' do
      %w[example.test web01.example.test.evil x.web01.example.test].each do |name|
        expect(authz.authorize('GET', '/puppet/v3/catalog/web01.example.test', {}, node(name))).not_to be_allowed
      end
    end

    it 'refuses path tricks that leave the node segment' do
      expect(authz.authorize('GET', '/puppet/v3/catalog/web01/../db01', {}, node('web01'))).not_to be_allowed
    end

    it 'allows unauthenticated access to the CA certificate and CRL' do
      expect(authz.authorize('GET', '/puppet-ca/v1/certificate/ca', {}, anon)).to be_allowed
      expect(authz.authorize('GET', '/puppet-ca/v1/certificate_revocation_list/ca', {}, anon)).to be_allowed
    end

    it 'denies unknown paths (global deny)' do
      expect(authz.authorize('GET', '/nope', {}, node('web01'))).not_to be_allowed
    end

    it 'matches methods' do
      expect(authz.authorize('GET', '/puppet/v3/file_content/modules/x/y', {}, node('a'))).to be_allowed
      expect(authz.authorize('DELETE', '/puppet/v3/file_content/modules/x/y', {}, node('a'))).not_to be_allowed
    end

    it 'requires pp_cli_auth to read the filebucket' do
      expect(authz.authorize('GET', '/puppet/v3/file_bucket_file/md5/abc', {}, node('a'))).not_to be_allowed
      expect(authz.authorize('GET', '/puppet/v3/file_bucket_file/md5/abc', {},
                             node('admin', 'pp_cli_auth' => 'true'))).to be_allowed
      expect(authz.authorize('GET', '/puppet/v3/file_bucket_file/md5/abc', {},
                             node('admin', 'pp_cli_auth' => 'false'))).not_to be_allowed
    end

    it 'requires pp_cli_auth to flush the environment cache' do
      expect(authz.authorize('DELETE', '/puppet-admin-api/v1/environment-cache', {}, node('a'))).not_to be_allowed
      expect(authz.authorize('DELETE', '/puppet-admin-api/v1/environment-cache', {},
                             node('a', 'pp_cli_auth' => 'true'))).to be_allowed
    end
  end

  describe 'rule semantics' do
    it 'checks deny before allow within a rule' do
      a = rules({ 'match-request' => { 'path' => '/x' }, 'allow' => '*', 'deny' => 'bad.example.test',
                  'sort-order' => 1, 'name' => 'x' })
      expect(a.authorize('GET', '/x', {}, node('good.example.test'))).to be_allowed
      expect(a.authorize('GET', '/x', {}, node('bad.example.test'))).not_to be_allowed
    end

    it 'uses the first rule by sort-order, then name' do
      a = rules({ 'match-request' => { 'path' => '/x' }, 'deny' => '*', 'sort-order' => 2, 'name' => 'a' },
                { 'match-request' => { 'path' => '/x' }, 'allow' => '*', 'sort-order' => 1, 'name' => 'z' })
      expect(a.authorize('GET', '/x', {}, node('n'))).to be_allowed
    end

    it 'matches *.domain only for strict subdomains' do
      a = rules({ 'match-request' => { 'path' => '/x' }, 'allow' => '*.example.test',
                  'sort-order' => 1, 'name' => 'x' })
      expect(a.authorize('GET', '/x', {}, node('web.example.test'))).to be_allowed
      expect(a.authorize('GET', '/x', {}, node('example.test'))).not_to be_allowed
      expect(a.authorize('GET', '/x', {}, node('webexample.test'))).not_to be_allowed
    end

    it 'supports regex certnames and query-params' do
      a = rules({ 'match-request' => { 'path' => '/x', 'query-params' => { 'env' => %w[prod test] } },
                  'allow' => '/^web\d+$/', 'sort-order' => 1, 'name' => 'x' })
      expect(a.authorize('GET', '/x', { 'env' => 'prod' }, node('web1'))).to be_allowed
      expect(a.authorize('GET', '/x', { 'env' => 'dev' }, node('web1'))).not_to be_allowed
      expect(a.authorize('GET', '/x', { 'env' => 'prod' }, node('db1'))).not_to be_allowed
    end

    it 'never grants RBAC entries' do
      a = rules({ 'match-request' => { 'path' => '/x' }, 'allow' => { 'rbac' => { 'permission' => 'a:b:c' } },
                  'sort-order' => 1, 'name' => 'x' })
      expect(a.authorize('GET', '/x', {}, node('n'))).not_to be_allowed
    end

    it 'rejects invalid configuration' do
      expect { described_class.new('authorization' => { 'version' => 2, 'rules' => [] }) }
        .to raise_error(described_class::ConfigError, /version/)
      expect { rules({ 'match-request' => { 'path' => '/' }, 'allow-unauthenticated' => true, 'allow' => '*',
                       'sort-order' => 1, 'name' => 'x' }) }
        .to raise_error(described_class::ConfigError, /combines/)
      expect { rules({ 'match-request' => { 'path' => '/' }, 'sort-order' => 1, 'name' => 'x' }) }
        .to raise_error(described_class::ConfigError, /neither/)
    end
  end
end
