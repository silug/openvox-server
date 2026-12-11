#!/usr/bin/env bash
# Live checks of the Puma server's operational features against a sandbox:
#   1. worker recycling (OPENVOX_MAX_REQUESTS_PER_WORKER)
#   2. environment cache flush reaching every worker
#   3. CRL enforced in the TLS handshake after a restart
# Expects a revoked node's key and certificate in WORK_DIR/revoked/NAME
# (REVOKED_NODE, default node023.bench.test) and no server on port 8141.
#   puma-ops-check.sh WORK_DIR
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(cd "${1:?}" && pwd)"
CA="${WORK}/confdir/ssl/certs/ca.pem"; N="${WORK}/nodes"; URL=https://localhost:8141
SITE="${WORK}/codedir/environments/production/manifests/site.pp"
master() { ss -ltnpH 'sport = :8141' | grep -o 'pid=[0-9]*' | cut -d= -f2 | sort -n | head -1; }
workers() { pgrep -P "$(master)" | sort -n | tr '\n' ' '; }
start() { env "$@" OPENVOX_CA_URL="" PUMA_WORKERS=2 setsid "${HERE}/run-puma.sh" "${WORK}" > "${WORK}/puma/logdir/ops.log" 2>&1 < /dev/null &
          for _ in $(seq 1 60); do curl -s --cacert "${CA}" "${URL}/status/v1/simple" >/dev/null && return; sleep 0.5; done; }
stop() { local m; m="$(master)"; [ -n "${m}" ] && kill -TERM "${m}"; for _ in $(seq 1 60); do [ -z "$(master)" ] && return; sleep 0.5; done; }
node1() { curl -s --cacert "${CA}" --cert "${N}/node001.bench.test/cert.pem" --key "${N}/node001.bench.test/key.pem" -H 'Accept: application/json' "$@"; }

echo "== 1. worker recycling (limit 5 requests, 2 workers)"
start OPENVOX_MAX_REQUESTS_PER_WORKER=5
before="$(workers)"; fails=0
for _ in $(seq 1 40); do
  code=$(node1 -o /dev/null -w '%{http_code}' "${URL}/puppet/v3/node/node001.bench.test?environment=production")
  [ "${code}" = 200 ] || fails=$((fails + 1))
done
sleep 2
echo "  workers before: ${before}"
echo "  workers after:  $(workers)"
echo "  recycle log lines: $(grep -c 'recycling' "${WORK}/puma/logdir/ops.log")"
echo "  failed requests: ${fails} of 40"
stop

echo "== 2. environment cache flush reaches every worker"
start
cp "${SITE}" "${SITE}.orig"
catalog_has_marker() { node1 -X POST -H 'Content-Type: application/x-www-form-urlencoded' \
  --data-urlencode "facts=$(ruby -rjson -e 'puts JSON.generate("name" => "node001.bench.test", "values" => JSON.parse(File.read(ARGV[0])))' "${N}/node001.bench.test/facts.json")" \
  --data 'facts_format=application/json&environment=production' \
  "${URL}/puppet/v3/catalog/node001.bench.test?environment=production" | grep -c 'cache-flush-marker'; }
for _ in 1 2 3 4; do catalog_has_marker > /dev/null; done   # warm both workers' caches
printf '\nnotify { "cache-flush-marker": }\n' >> "${SITE}"
stale=0; for _ in 1 2 3 4 5 6; do [ "$(catalog_has_marker)" = 0 ] && stale=$((stale + 1)); done
echo "  after editing site.pp, before flush: ${stale}/6 catalogs still without the change (environment_timeout = unlimited)"
code=$(curl -s -o /dev/null -w '%{http_code}' -X DELETE --cacert "${CA}" --cert "${WORK}/admin/cert.pem" --key "${WORK}/admin/key.pem" "${URL}/puppet-admin-api/v1/environment-cache")
fresh=0; for _ in 1 2 3 4 5 6; do [ "$(catalog_has_marker)" != 0 ] && fresh=$((fresh + 1)); done
echo "  flush returned ${code}; after flush: ${fresh}/6 catalogs include the change"
echo "  workers that logged a flush: $(grep -c 'Environment cache flushed in worker' "${WORK}/puma/logdir/ops.log")"
mv "${SITE}.orig" "${SITE}"
stop

echo "== 3. CRL in the TLS handshake after a restart"
start
R="${REVOKED_NODE:-node023.bench.test}"
code=$(curl -s -o /dev/null -w '%{http_code}' --cacert "${CA}" --cert "${WORK}/revoked/${R}/cert.pem" \
  --key "${WORK}/revoked/${R}/key.pem" -H 'Accept: application/json' \
  "${URL}/puppet/v3/node/${R}?environment=production")
[ "${code}" = 000 ] && code="refused-at-TLS"
echo "  revoked ${R} after restart: ${code}"
stop
