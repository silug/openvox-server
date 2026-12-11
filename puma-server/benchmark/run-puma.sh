#!/usr/bin/env bash
# Runs the Puma server against a sandbox made by setup-sandbox.sh, sharing
# the JRuby server's confdir, codedir, CA and auth.conf.
#   PUMA_WORKERS=4 PUMA_PORT=8141 puma-server/benchmark/run-puma.sh WORK_DIR
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(cd "${1:?usage: run-puma.sh WORK_DIR}" && pwd)"; shift
export OPENVOX_CONFDIR="${WORK}/confdir"
export OPENVOX_CODEDIR="${WORK}/codedir"
export OPENVOX_VARDIR="${WORK}/puma/vardir"
export OPENVOX_RUNDIR="${WORK}/puma/rundir"
export OPENVOX_LOGDIR="${WORK}/puma/logdir"
export OPENVOX_AUTH_CONF="${WORK}/jruby/conf.d/auth.conf"
export OPENVOX_CA_URL="${OPENVOX_CA_URL-https://localhost:8140}"
export OPENVOX_WORKERS="${PUMA_WORKERS:-4}"
export OPENVOX_BIND_PORT="${PUMA_PORT:-8141}"
export OPENVOX_LOG_LEVEL="${OPENVOX_LOG_LEVEL:-notice}"
cd "${HERE}/.."
exec bundle exec puma -C config/puma.rb "$@"
