node default {
  $role = pick($facts['bench_role'], 'webserver')
  include "role::${role}"
}
