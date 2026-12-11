#!/usr/bin/env bash
# Benchmarks the JRuby openvox-server and the Puma server, one at a time,
# with matching concurrency (JRuby instances = Puma workers).
#
#   run-matrix.sh WORK_DIR [OUT_DIR]
#
# Environment:
#   SIZES="1 2 4"            instances / workers to test
#   REPEATS=3                measured runs per configuration
#   DURATION=60              seconds per measured run
#   JRUBY_WARMUP=240         seconds of discarded load before measuring JRuby
#   PUMA_WARMUP=60           ... before measuring Puma
#   SERVERS="jruby puma-yjit puma"
#   MODE=agent               loadgen mode (agent|catalog)
#   JAVA_CMD=/path/to/java   JVM for the JRuby server (Leiningen honours it)
#
# Concurrency (virtual agents) is 2 x size so the server is always busy.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(cd "${1:?usage: run-matrix.sh WORK_DIR [OUT_DIR]}" && pwd)"
OUT="${2:-${HERE}/results/raw}"
mkdir -p "${OUT}"
SIZES="${SIZES:-1 2 4}"; REPEATS="${REPEATS:-3}"; DURATION="${DURATION:-60}"
JRUBY_WARMUP="${JRUBY_WARMUP:-240}"; PUMA_WARMUP="${PUMA_WARMUP:-60}"
SERVERS="${SERVERS:-jruby puma-yjit puma}"; MODE="${MODE:-agent}"
CA="${WORK}/confdir/ssl/certs/ca.pem"
FIRST_NODE="$(basename "$(ls -d "${WORK}"/nodes/* | head -1)")"

log() { echo "$(date +%H:%M:%S) $*"; }

# Sum of PSS (kB) over a process and all its descendants.
pss_tree() {
  local pids=("$1") all=() p
  while [ ${#pids[@]} -gt 0 ]; do
    p="${pids[0]}"; pids=("${pids[@]:1}"); all+=("$p")
    for c in $(pgrep -P "$p" || true); do pids+=("$c"); done
  done
  for p in "${all[@]}"; do awk '/^Pss:/ {print $2}' "/proc/${p}/smaps_rollup" 2>/dev/null; done | awk '{s+=$1} END {print s+0}'
}

server_pid() { # the process listening on the server's port (java, or the Puma master)
  local port=8141; [ "$1" = jruby ] && port=8140
  # Puma workers share the master's socket; the master is the oldest (lowest) pid.
  ss -ltnpH "sport = :${port}" | grep -o 'pid=[0-9]*' | cut -d= -f2 | sort -n | head -1 || true
}

wait_first_catalog() { # seconds until a catalog compiles, or fail after 600s
  local port="$1" start; start=$(date +%s.%N)
  for _ in $(seq 1 1200); do
    if ruby "${HERE}/loadgen.rb" dump --url "https://localhost:${port}" --work "${WORK}" --node "${FIRST_NODE}" >/dev/null 2>&1; then
      awk -v a="$(date +%s.%N)" -v b="${start}" 'BEGIN {printf "%.1f\n", a - b}'; return 0
    fi
    sleep 0.5
  done
  return 1
}

stop_server() {
  local pid; pid="$(server_pid "$1")"
  [ -n "${pid}" ] || return 0
  kill -TERM "${pid}"; for _ in $(seq 1 120); do kill -0 "${pid}" 2>/dev/null || return 0; sleep 0.5; done
  kill -KILL "${pid}" 2>/dev/null || true
}

start_server() { # $1 kind, $2 size; echoes port
  local kind="$1" size="$2"
  case "${kind}" in
    jruby)
      sed -i -E "s/max-active-instances: [0-9]+/max-active-instances: ${size}/" "${WORK}/jruby/conf.d/puppetserver.conf"
      setsid "${HERE}/run-jruby.sh" "${WORK}" > "${WORK}/jruby/logdir/stdout.log" 2>&1 < /dev/null &
      echo 8140 ;;
    puma-yjit|puma)
      local yjit=0; [ "${kind}" = puma-yjit ] && yjit=1
      RUBY_YJIT_ENABLE=${yjit} PUMA_WORKERS="${size}" OPENVOX_CA_URL="" \
        setsid "${HERE}/run-puma.sh" "${WORK}" > "${WORK}/puma/logdir/puma.log" 2>&1 < /dev/null &
      echo 8141 ;;
  esac
}

cat > "${OUT}/environment.json" <<EOF
{"cpu": "$(lscpu | sed -n 's/^Model name: *//p')", "cpus": $(nproc),
 "mem_gb": $(free -g | awk '/^Mem:/ {print $2}'), "kernel": "$(uname -r)",
 "mri": "$(ruby -v)", "java": "$("${JAVA_CMD:-java}" -version 2>&1 | head -1 | tr -d '"')",
 "openvox": "$(cd "${HERE}/../../ruby/puppet" && git describe --tags)",
 "mode": "${MODE}", "duration_s": ${DURATION}, "repeats": ${REPEATS},
 "jruby_warmup_s": ${JRUBY_WARMUP}, "puma_warmup_s": ${PUMA_WARMUP}}
EOF

for kind in ${SERVERS}; do
  for size in ${SIZES}; do
    tag="${kind}-${size}"
    conc=$((size * 2))
    log "== ${tag}: starting"
    stop_server jruby; stop_server puma
    port="$(start_server "${kind}" "${size}")"
    first="$(wait_first_catalog "${port}")" || { log "${tag}: server did not come up"; continue; }
    log "${tag}: first catalog after ${first}s"
    warm="${PUMA_WARMUP}"; [ "${kind}" = jruby ] && warm="${JRUBY_WARMUP}"
    ruby "${HERE}/loadgen.rb" run --url "https://localhost:${port}" --work "${WORK}" --mode "${MODE}" \
      --concurrency "${conc}" --duration "${warm}" > /dev/null
    log "${tag}: warmed up for ${warm}s"
    for r in $(seq 1 "${REPEATS}"); do
      ruby "${HERE}/loadgen.rb" run --url "https://localhost:${port}" --work "${WORK}" --mode "${MODE}" \
        --concurrency "${conc}" --duration "${DURATION}" --json "${OUT}/${tag}-run${r}.json" > /dev/null
      pid="$(server_pid "${kind}")"
      pss="$(pss_tree "${pid}")"
      ruby -rjson -e 'f = ARGV[0]; d = JSON.parse(File.read(f)); d.merge!("server" => ARGV[1], "size" => ARGV[2].to_i,
        "pss_kb" => ARGV[3].to_i, "first_catalog_s" => ARGV[4].to_f, "repeat" => ARGV[5].to_i)
        File.write(f, JSON.pretty_generate(d))' "${OUT}/${tag}-run${r}.json" "${kind}" "${size}" "${pss}" "${first}" "${r}"
      log "${tag} run ${r}: $(ruby -rjson -e 'd = JSON.parse(File.read(ARGV[0])); puts "#{d["runs_per_s"]} runs/s, p50 #{d["run_p50_ms"]}ms, p95 #{d["run_p95_ms"]}ms, errors #{d["errors"]}, pss #{d["pss_kb"] / 1024}MiB, loadgen cpu #{d["loadgen_cpu_s"]}s"' "${OUT}/${tag}-run${r}.json")"
    done
  done
done
stop_server jruby; stop_server puma
log "done"
