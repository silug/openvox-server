# OpenVox Rack server (Puma) — experimental

A pure-MRI OpenVox server: OpenVox's own HTTP request handler behind a
small Rack application, run by [Puma](https://puma.io) in cluster mode.
It is an experiment to compare against the JRuby/Clojure openvox-server,
not a supported product. See [benchmark/RESULTS.md](benchmark/RESULTS.md)
for the comparison.

## How it works

openvox-server runs OpenVox inside a pool of JRuby instances and does
TLS, authorization (`auth.conf`), the CA and several endpoints in Clojure.
This server replaces those parts:

| openvox-server (JRuby/Clojure) | This server (MRI/Puma) |
|---|---|
| Jetty, TLS with client certs and CRL | Puma `ssl_bind`, `verify_mode: peer`, CRL check in the handshake **and** an application-level CRL check that re-reads `hostcrl` when it changes |
| `auth.conf` via trapperkeeper-authorization | `OpenVox::RackServer::Authorizer`: the same HOCON `auth.conf` and rule semantics (see below) |
| JRuby pool, `max-active-instances` | Puma workers (forked processes, one thread each), `OPENVOX_WORKERS` |
| `max-requests-per-instance` | `OPENVOX_MAX_REQUESTS_PER_WORKER`: the worker exits after its response and Puma starts a new one |
| `Puppet::Server::Master#handleRequest` | `OpenVox::RackServer::Handler` (same `Puppet::Network::HTTP::Handler` interface) |
| Environment cache flush in every JRuby | `DELETE /puppet-admin-api/v1/environment-cache` bumps a generation file that every worker checks per request |
| Built-in CA | No CA: the agent bootstrap endpoints of `/puppet-ca/v1/` are forwarded to `OPENVOX_CA_URL` (for example an openvox-server CA) |

OpenVox, OpenFact, Hiera and resource_api are loaded from the same git
submodules under `../ruby` that openvox-server uses, so both servers run
identical Ruby code.

### Supported endpoints

* `/puppet/v3/*`: everything OpenVox's own v3 API serves (catalog, node,
  facts, file_content, file_metadata(s), file_bucket_file, report,
  environments)
* `GET`/`PUT` `/puppet-ca/v1/{certificate,certificate_request,certificate_revocation_list}/<name>`:
  forwarded only if `OPENVOX_CA_URL` is set, over HTTPS verified against
  `localcacert`, without presenting any client certificate (so the CA
  applies its own unauthenticated rules). Every other CA endpoint
  (`certificate_status`, `certificate_renewal`, `sign`, `clean`, `expirations`, ...)
  returns 404: agents renew and admins manage certificates against the CA directly
* `/status/v1/simple`, `/status/v1/services` (minimal)
* `DELETE /puppet-admin-api/v1/environment-cache` (all environments, even
  with `?environment=`)

**Not implemented** (they are Clojure code in openvox-server): the v4
catalog and `/puppet/v3/compile` APIs, `static_file_content` and code-id /
versioned code, `environment_classes`, `environment_modules`,
`environment_transports`, the tasks and plans APIs, the JRuby pool admin
API, metrics, the legacy (Puppet 3) routes, the CA itself and
`track-lookups`/the profiler.

### Authorization

`OpenVox::RackServer::Authorizer` reads openvox-server's `auth.conf`
(version 1). It follows trapperkeeper-authorization: rules sorted by
`sort-order` then `name`, the first rule matching path (`type: path` or
`regex`), `method` and `query-params` decides; `allow-unauthenticated`
allows anyone; otherwise a verified client certificate is required, `deny`
is checked before `allow`, and a request no rule matches is denied.
Supported ACEs: `"*"`, exact names, `"*.domain"`, `/regex/`, `$1`
back-references and `{extensions: {...}}` (short names such as
`pp_cli_auth` or dotted OIDs). Differences, all stricter: `*.domain` does
not match `domain` itself, subject-alt-names are never used as the
certname, and RBAC entries never match.

The requester's identity comes only from the certificate Puma verified
(`env['puma.peercert']`). OpenVox refuses any request unless an external
authorizer is registered, which this server does at boot.

## Running

Requires Ruby >= 3.2 (tested with 4.0) and the `ruby/*` submodules
(`git submodule update --init`).

```sh
cd puma-server
bundle config set --local path vendor/bundle
bundle install
OPENVOX_CONFDIR=/etc/puppetlabs/puppet \
OPENVOX_AUTH_CONF=/etc/puppetlabs/puppetserver/conf.d/auth.conf \
OPENVOX_CA_URL=https://ca.example.com:8140 \
  bundle exec puma -C config/puma.rb
```

The server uses `Puppet[:hostcert]`, `Puppet[:hostprivkey]`,
`Puppet[:localcacert]` and `Puppet[:hostcrl]` from `puppet.conf`, so the
host must already have a certificate from the CA.

| Variable | Default | Meaning |
|---|---|---|
| `OPENVOX_CONFDIR`, `OPENVOX_CODEDIR`, `OPENVOX_VARDIR`, `OPENVOX_LOGDIR`, `OPENVOX_RUNDIR` | OpenVox defaults | Directory overrides |
| `OPENVOX_AUTH_CONF` | `/etc/puppetlabs/puppetserver/conf.d/auth.conf` | `auth.conf` to enforce |
| `OPENVOX_CA_URL` | unset (CA endpoints 404) | CA to forward the agent bootstrap endpoints to |
| `OPENVOX_WORKERS` | CPUs - 1, between 1 and 4 | Worker processes (concurrent compiles) |
| `OPENVOX_MAX_REQUESTS_PER_WORKER` | `0` (never recycle) | Recycle a worker after this many requests |
| `OPENVOX_BIND_HOST`, `OPENVOX_BIND_PORT` | `0.0.0.0`, `8140` | Listen address |
| `OPENVOX_WORKER_TIMEOUT` | `600` | Seconds before Puma kills a stuck worker |
| `OPENVOX_LOG_LEVEL` | `notice` | OpenVox log level (logs go to stdout) |

Set `RUBY_YJIT_ENABLE=1` to enable YJIT.

### Operational notes

* **CRL updates.** A newly revoked certificate is refused (HTTP 403) as
  soon as `hostcrl` changes on disk. Puma's own handshake check uses the
  CRL from startup; a hot restart (`SIGUSR2`) reloads it. Something must
  still keep `hostcrl` current on a server that is not the CA.
* **Restarts.** `preload_app!` makes phased restarts unavailable; use a hot
  restart (`SIGUSR2`) after upgrading code or OpenVox.
* **Threads.** Workers are single-threaded on purpose: OpenVox compiles
  are not thread-safe.

## Tests

```sh
bundle exec rspec
```

The integration specs boot OpenVox in a temporary directory and send
requests through the whole Rack application (TLS is not exercised there;
see `benchmark/security-check.sh` for the TLS-level checks).
