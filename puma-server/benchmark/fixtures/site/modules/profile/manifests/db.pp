class profile::db (
  Hash[String, Hash] $databases,
) {
  class { 'mysql::server':
    root_password    => 'not-a-secret',
    override_options => { 'mysqld' => { 'max_connections' => 500, 'bind-address' => '0.0.0.0' } },
  }
  $databases.each |String $name, Hash $d| {
    mysql::db { $name:
      user     => $d['user'],
      password => $d['password'],
      host     => '%',
      grant    => ['SELECT', 'INSERT', 'UPDATE', 'DELETE'],
    }
  }
}
