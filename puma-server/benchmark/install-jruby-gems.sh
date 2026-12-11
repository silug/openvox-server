#!/usr/bin/env bash
# Installs openvox-server's vendored JRuby gems into the sandbox gem-home
# (the sandbox equivalent of ./dev-setup).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "${HERE}/../.." && pwd)"
WORK="$(cd "${1:?usage: install-jruby-gems.sh WORK_DIR}" && pwd)"
cd "${REPO}"
gems=()
for list in resources/ext/build-scripts/jruby-gem-list.txt resources/ext/build-scripts/jruby-stdlib-gem-list.txt; do
  while read -r name version _; do
    [[ -z "${name}" || "${name}" == "#"* ]] && continue
    gems+=("${name}:${version}")
  done < "${list}"
done
lein trampoline run -m puppetlabs.puppetserver.cli.gem --config "${WORK}/jruby/conf.d" -- install --no-document "${gems[@]}"
