class profile::base (
  Hash[String, Hash] $admins,
  Hash[String, Scalar] $sysctl_settings,
  Array[Integer] $allowed_ports,
) {
  include ssh
  include chrony

  class { 'motd':
    content => epp('profile/motd.epp', {
      'role'  => $facts['bench_role'],
      'os'    => $facts['os'],
      'cpus'  => $facts['processors']['count'],
      'mem'   => $facts['memory']['system']['total'],
    }),
  }

  $admins.each |String $name, Hash $attrs| {
    user { $name:
      ensure     => present,
      uid        => $attrs['uid'],
      shell      => $attrs['shell'],
      managehome => true,
    }
    file { "/etc/sudoers.d/${name}":
      ensure  => file,
      mode    => '0440',
      content => "${name} ALL=(ALL) NOPASSWD: ALL\n",
    }
  }

  file { '/etc/sysctl.d/90-bench.conf':
    ensure  => file,
    content => epp('profile/sysctl.epp', { 'settings' => $sysctl_settings }),
  }

  $allowed_ports.each |Integer $port| {
    firewall { "100 allow tcp ${port}":
      dport => $port,
      proto => 'tcp',
      jump  => 'accept',
    }
  }

  # Per-interface config derived from facts, like typical site code.
  $facts['networking']['interfaces'].each |String $iface, Hash $info| {
    file { "/etc/bench/interfaces/${iface}.conf":
      ensure  => file,
      content => "name=${iface}\nmtu=${info['mtu']}\nmac=${info['mac']}\n",
    }
  }
  file { ['/etc/bench', '/etc/bench/interfaces']:
    ensure => directory,
  }
}
