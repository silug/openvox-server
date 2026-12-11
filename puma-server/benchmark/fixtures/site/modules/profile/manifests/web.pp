class profile::web (
  Hash[String, Hash] $vhosts,
) {
  class { 'apache':
    default_vhost => false,
    mpm_module    => 'event',
  }
  include apache::mod::ssl
  include apache::mod::headers
  include apache::mod::rewrite

  $vhosts.each |String $name, Hash $v| {
    file { $v['docroot']:
      ensure => directory,
    }
    apache::vhost { $name:
      port     => $v['port'],
      docroot  => $v['docroot'],
      ssl      => true,
      headers  => ['always set Strict-Transport-Security "max-age=63072000"'],
      rewrites => [{ 'rewrite_rule' => ['^/old/(.*)$ /new/$1 [R=301,L]'] }],
    }
  }
}
