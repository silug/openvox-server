#!/usr/bin/env bash
# Runs the JRuby openvox-server from this checkout against a sandbox made by
# setup-sandbox.sh. Extra arguments are passed to trapperkeeper.
#   JRUBY_HEAP=2g puma-server/benchmark/run-jruby.sh WORK_DIR
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "${HERE}/../.." && pwd)"
WORK="$(cd "${1:?usage: run-jruby.sh WORK_DIR}" && pwd)"; shift
HEAP="${JRUBY_HEAP:-2g}"
cd "${REPO}"
# Same heap as the packaged default (-Xms2g -Xmx2g). project.clj puts its
# own -Xms/-Xmx after JVM_OPTS, so the heap must be set through
# PUPPETSERVER_HEAP_SIZE. trampoline so the JVM running the server is the
# only JVM.
export LEIN_JVM_OPTS="${LEIN_JVM_OPTS:-}"
export PUPPETSERVER_HEAP_SIZE="${HEAP}"
exec lein trampoline run -m puppetlabs.trapperkeeper.main -- \
  --config "${WORK}/jruby/conf.d" --bootstrap-config "${REPO}/dev/bootstrap.cfg" "$@"
