# Puma server vs JRuby openvox-server: results

Measured 2026-12-11 on one VM. This is an experiment, not a capacity
plan: read the [limits](#limits) before quoting any number.

## Summary

* For the same number of workers / JRuby instances, the Puma server with
  YJIT completed **2.0–2.6× as many agent runs per second** as the JRuby
  openvox-server, with **half the median agent-run latency or less** (about a third at
  size 4), and with **16–27 % of the memory** (PSS).
* Even with YJIT off, MRI was 1.5–1.8× faster than JRuby in this test.
* Catalogs were identical, and every security check gave the same result
  on both servers (with one difference in how a revoked certificate is
  refused, below).
* JRuby compiled its first catalog after ~17 s; Puma after 1.5–2.6 s.

## Environment

| | |
|---|---|
| Host | VM, 6 vCPU AMD EPYC-Turin, 29 GB RAM, Fedora, kernel 7.3.6 |
| OpenVox | 9.3.0 (the `ruby/puppet` submodule; both servers load the same tree) |
| Puma server | MRI 4.0.10, Puma 8.2.0, cluster mode, 1 thread per worker, `preload_app!` |
| JRuby server | openvox-server 9.3.1-SNAPSHOT from this branch's base, `lein trampoline run` (dev mode), JRuby 10.1.3.1, OpenJDK 25.0.5.1. Effective JVM flags (read from the running process): `-XX:+UseG1GC -Xms1G -Xmx2G` (project.clj's dev defaults; the packaged default is `-Xms2g -Xmx2g`), default tiered JIT |
| Workload | 23 nodes with certificates, facts from a real agent; three roles of 104, 370 and 411 resources (Forge apache, mysql, firewall, ssh, chrony, motd modules + Hiera) |

## Method

`run-matrix.sh` runs one server at a time on the same sandbox
(`setup-sandbox.sh`). For each size (JRuby `max-active-instances` = Puma
workers = 1, 2, 4):

1. start the server, time until the first catalog compiles;
2. discard a warm-up (240 s JRuby, 60 s Puma);
3. three measured 60 s runs of `loadgen.rb --mode agent` with 2 × size
   concurrent simulated agents (closed loop, no think time).

One simulated agent run is what `puppet agent -t` sends: GET node,
file_metadatas for pluginfacts and plugins, POST catalog (with facts),
PUT report, over one new TLS connection with keep-alive. Agents rotate
through the 23 node certificates. The load generator runs on the same
host and used at most 12 % of one CPU.

Memory is the PSS of the server process tree (JVM, or Puma master +
workers), sampled at the end of each run. Numbers are medians of the
three runs; the range is min–max of runs/s.

## Results

| Size | Server | Agent runs/s (min–max) | Run p50 / p95 ms | Catalog p50 / p95 ms | Memory (PSS) MiB | First catalog s | Errors |
|---:|---|---:|---:|---:|---:|---:|---:|
| 1 | JRuby openvox-server | 3.22 (3.22–3.22) | 590 / 829 | 325 / 390 | 1571 | 17.0 | 0 |
| 1 | Puma, YJIT on | 6.47 (6.45–6.67) | 294 / 450 | 168 / 264 | 256 | 2.5 | 0 |
| 1 | Puma, YJIT off | 4.77 (4.73–4.83) | 387 / 591 | 280 / 524 | 189 | 1.5 | 0 |
| 2 | JRuby openvox-server | 5.65 (5.57–5.68) | 686 / 1035 | 391 / 622 | 1811 | 16.6 | 0 |
| 2 | Puma, YJIT on | 12.65 (12.58–12.68) | 304 / 509 | 170 / 246 | 422 | 2.6 | 0 |
| 2 | Puma, YJIT off | 8.92 (8.90–9.15) | 401 / 712 | 247 / 337 | 305 | 1.5 | 0 |
| 4 | JRuby openvox-server | 9.25 (8.92–9.30) | 866 / 1253 | 478 / 756 | 2799 | 17.5 | 0 |
| 4 | Puma, YJIT on | 23.63 (23.38–23.67) | 308 / 635 | 184 / 294 | 761 | 2.6 | 0 |
| 4 | Puma, YJIT off | 16.70 (15.98–17.47) | 422 / 942 | 262 / 494 | 539 | 2.2 | 0 |

Raw per-run JSON (including per-endpoint latency) is written to
`results/raw/`; `summarize.rb` produces this table and
`results/summary.json`.

### Checks on the numbers

* **Warm-up.** JRuby's third run was within 4.3 % of its first at every
  size (identical at size 1), so the 240 s warm-up reached a plateau.
* **Server-side compile time.** The servers' own "Compiled catalog … in N
  seconds" log lines agree with the client-side catalog latency at the median: over the
  last 1000 compiles at size 4, JRuby p50 0.40 s / p95 0.57 s, Puma (YJIT
  off) p50 0.23 s / p95 0.28 s. The gap is in catalog compilation, not in
  TLS or the HTTP layer.
* **Heap.** At size 4 with `-Xms4g -Xmx4g` (two runs, flags confirmed in
  the running process), JRuby did 9.58 and 9.72 runs/s (run p50 ~835 ms),
  4–5 % more than the 9.25 runs/s with a 2 GiB maximum, at a PSS of about
  4.5 GiB. A larger heap does not close the gap.
* **Scaling.** From 1 to 4 workers Puma YJIT scaled 3.65× and JRuby 2.87×
  on 6 vCPUs. JRuby's latency grew with size (run p50 590 → 866 ms) while
  Puma's stayed flat (294 → 308 ms).

## Correctness and security

| Check | JRuby (8140) | Puma (8141) |
|---|---|---|
| Catalogs for the three roles (ignoring `version`, `catalog_uuid`) | identical | identical |
| Real agent (openvox-agent 9.5.0): bootstrap via CA, pluginsync, catalog, report | works | works (bootstrap forwarded to the JRuby CA) |
| No client certificate, catalog request | 403 | 403 |
| node002's certificate requesting node001's catalog | 403 | 403 |
| `node` parameter spoofed in the query | not tested | ignored (integration spec) |
| Certificate from a foreign CA | refused at TLS | refused at TLS |
| Filebucket read without `pp_cli_auth` | 403 | 403 |
| Environment-cache flush without / with `pp_cli_auth` | 403 / 204 | 403 / 204 |
| Certificate revoked while the server runs | refused at TLS (Jetty reloads the CRL) | 403 at once (application re-reads `hostcrl`); refused at TLS after a restart |
| `bench.test` or `x.node001.bench.test` certificate against a `node001.bench.test` rule | 403 | 403 |

### Puma operational checks

`puma-ops-check.sh` (2 workers) and a manual CA-forwarding check:

* **Worker recycling.** With `OPENVOX_MAX_REQUESTS_PER_WORKER=5`, 40
  requests caused 8 recycles, both worker pids changed, and none of the 40
  requests failed.
* **Environment-cache flush.** After `site.pp` changed, 6 of 6 catalogs
  were still stale (`environment_timeout = unlimited`); after one
  `DELETE /puppet-admin-api/v1/environment-cache` (204), both workers
  logged a flush and 6 of 6 catalogs had the change.
* **CRL at TLS.** node023, revoked through the JRuby CA, was refused in
  the TLS handshake by a restarted Puma server.
* **CA forwarding** (to the JRuby CA on 8140): `certificate/ca` and
  `certificate_revocation_list/ca` 200; `certificate_status` with the
  admin certificate and `certificate_renewal` 404; an encoded `../` in
  the name 400. A new openvox-agent 9.5.0 (`agent2.bench.test`) got its
  certificate through Puma, then ran pluginsync and applied a catalog
  (`--noop`, as non-root).

## Not implemented in the Puma server

* The CA itself. Only the agent bootstrap endpoints
  (`certificate`, `certificate_request`, `certificate_revocation_list`)
  are forwarded to a CA; renewal and certificate management go to the CA
  directly.
* `/puppet/v3/environment_classes`, `environment_modules`,
  `environment_transports`, the v4 catalog and compile APIs,
  `static_file_content`, code-id / versioned code, the status API beyond
  `simple`/`services`, metrics, legacy (Puppet 3) routes.
* Per-environment cache flush (a flush clears every environment).
* Hot reload of the TLS trust bundle: restart Puma to pick up a new CA or
  certificate.

## Limits

* One 6-vCPU VM, with the load generator on the same host.
* JRuby ran from source in dev mode (`lein trampoline run`) on JDK 25 (one
  of the CI-tested JDKs), not from the package; JVM flags were only the
  heap size. A tuned JVM (GC choice, `compile-mode`, larger heap) may do
  better; the heap check above is the only tuning tried.
* Small catalogs (100–400 resources), one environment,
  `environment_timeout = unlimited`, no PuppetDB, `reports = none` (both
  servers parse and discard reports), no exported resources.
* A single-level CA, so CRL chains with an intermediate were not tested.
* Puma ran with one thread per worker, so a slow request (a large file
  download, a slow function) blocks its worker, as a slow request holds a
  JRuby instance.
* The memory comparison is at a 2 GiB maximum JVM heap; how much of it
  is live data was not measured.
