#!/usr/bin/env bash
# Checks that a server refuses what openvox-server refuses. Needs the
# certificates from make-admin.rb.
#   security-check.sh WORK_DIR PORT
set -uo pipefail
WORK="$(cd "${1:?}" && pwd)"; PORT="${2:?}"
SSL="${WORK}/confdir/ssl"; N="${WORK}/nodes"
URL="https://localhost:${PORT}"
req() { local c; c=$(curl -s -o /dev/null -w '%{http_code}' --cacert "${SSL}/certs/ca.pem" "$@" 2>/dev/null); [ "${c}" = "000" ] && echo "refused-at-TLS" || echo "${c}"; }
check() { printf '  %-58s %s\n' "$1" "$2"; }
echo "== ${URL}"
check "no client cert -> catalog" "$(req "${URL}/puppet/v3/catalog/node001.bench.test?environment=production" -H 'Accept: application/json')"
check "node002 cert -> node001's catalog" "$(req --cert "${N}/node002.bench.test/cert.pem" --key "${N}/node002.bench.test/key.pem" "${URL}/puppet/v3/catalog/node001.bench.test?environment=production" -H 'Accept: application/json')"
check "node001 cert -> node001's node object (control)" "$(req --cert "${N}/node001.bench.test/cert.pem" --key "${N}/node001.bench.test/key.pem" "${URL}/puppet/v3/node/node001.bench.test?environment=production" -H 'Accept: application/json')"
check "foreign-CA cert named node001 -> node object" "$(req --cert "${WORK}/foreign/cert.pem" --key "${WORK}/foreign/key.pem" "${URL}/puppet/v3/node/node001.bench.test?environment=production" -H 'Accept: application/json')"
check "node001 cert -> filebucket read (needs pp_cli_auth)" "$(req --cert "${N}/node001.bench.test/cert.pem" --key "${N}/node001.bench.test/key.pem" "${URL}/puppet/v3/file_bucket_file/md5/d41d8cd98f00b204e9800998ecf8427e?environment=production" -H 'Accept: application/octet-stream')"
check "node001 cert -> environment-cache flush (needs pp_cli_auth)" "$(req -X DELETE --cert "${N}/node001.bench.test/cert.pem" --key "${N}/node001.bench.test/key.pem" "${URL}/puppet-admin-api/v1/environment-cache")"
check "admin cert -> environment-cache flush" "$(req -X DELETE --cert "${WORK}/admin/cert.pem" --key "${WORK}/admin/key.pem" "${URL}/puppet-admin-api/v1/environment-cache")"
check "node024 cert (before revocation) -> node object" "$(req --cert "${N}/node024.bench.test/cert.pem" --key "${N}/node024.bench.test/key.pem" "${URL}/puppet/v3/node/node024.bench.test?environment=production" -H 'Accept: application/json')"
