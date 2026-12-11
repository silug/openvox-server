#!/usr/bin/env bash
# Creates a self-contained sandbox for running the JRuby openvox-server and
# the Puma server side by side from this checkout, without touching
# ~/.puppetlabs or /etc/puppetlabs.
#
#   puma-server/benchmark/setup-sandbox.sh [WORK_DIR]
#
# Both servers share one confdir (puppet.conf, ssldir), codedir and CA; each
# has its own vardir/rundir/logdir. The JRuby server is the CA.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "${HERE}/../.." && pwd)"
WORK="$(mkdir -p "${1:-${HERE}/work}" && cd "${1:-${HERE}/work}" && pwd)"
CERTNAME="${CERTNAME:-localhost}"
JRUBY_INSTANCES="${JRUBY_INSTANCES:-4}"
PUPPET_BIN="${PUPPET_BIN:-/opt/puppetlabs/bin/puppet}"

echo "Sandbox: ${WORK}"
mkdir -p "${WORK}"/{confdir,codedir/environments/production/{manifests,data,modules},cadir} \
         "${WORK}"/jruby/{conf.d,vardir,rundir,logdir,gem-home} \
         "${WORK}"/puma/{vardir,rundir,logdir}

cat > "${WORK}/confdir/puppet.conf" <<EOF
[main]
certname = ${CERTNAME}
server = ${CERTNAME}
cadir = ${WORK}/cadir
[server]
autosign = true
environment_timeout = unlimited
EOF

# ---- JRuby openvox-server configuration -----------------------------------
cp "${REPO}/ezbake/config/conf.d/auth.conf" "${WORK}/jruby/conf.d/auth.conf"
cat > "${WORK}/jruby/logback.xml" <<EOF
<configuration>
  <appender name="F1" class="ch.qos.logback.core.FileAppender">
    <file>${WORK}/jruby/logdir/puppetserver.log</file>
    <append>true</append>
    <encoder><pattern>%d{yyyy-MM-dd'T'HH:mm:ss.SSSXXX} %-5p [%t] [%c{2}] %m%n</pattern></encoder>
  </appender>
  <logger name="org.eclipse.jetty" level="INFO"/>
  <root level="info"><appender-ref ref="F1"/></root>
</configuration>
EOF
cat > "${WORK}/jruby/conf.d/puppetserver.conf" <<EOF
global: { logging-config: "${WORK}/jruby/logback.xml" }
webserver: {
  client-auth: want
  ssl-host: 0.0.0.0
  ssl-port: 8140
}
web-router-service: {
  "puppetlabs.services.ca.certificate-authority-service/certificate-authority-service": "/puppet-ca"
  "puppetlabs.services.master.master-service/master-service": "/puppet"
  "puppetlabs.services.puppet-admin.puppet-admin-service/puppet-admin-service": "/puppet-admin-api"
  "puppetlabs.services.legacy-routes.legacy-routes-service/legacy-routes-service": ""
  "puppetlabs.trapperkeeper.services.status.status-service/status-service": "/status"
  "puppetlabs.trapperkeeper.services.metrics.metrics-service/metrics-webservice": "/metrics"
}
jruby-puppet: {
  ruby-load-path: ["${REPO}/ruby/puppet/lib", "${REPO}/ruby/facter/lib", "${REPO}/ruby/hiera/lib", "${REPO}/ruby/resource_api/lib"]
  gem-home: "${WORK}/jruby/gem-home"
  gem-path: ["${WORK}/jruby/gem-home"]
  server-conf-dir: "${WORK}/confdir"
  server-code-dir: "${WORK}/codedir"
  server-var-dir: "${WORK}/jruby/vardir"
  server-run-dir: "${WORK}/jruby/rundir"
  server-log-dir: "${WORK}/jruby/logdir"
  max-active-instances: ${JRUBY_INSTANCES}
  max-requests-per-instance: 0
}
http-client: {}
profiler: { enabled: false }
metrics: { server-id: localhost, registries: { puppetserver: { reporters: { jmx: { enabled: false } } } } }
certificate-authority: {
  allow-subject-alt-names: true
  allow-authorization-extensions: true
  allow-auto-renewal: false
}
EOF

# ---- Code: a small role/profile control repo on real Forge modules --------
MODDIR="${WORK}/codedir/environments/production/modules"
if [ ! -d "${MODDIR}/apache" ]; then
  for mod in puppetlabs-apache puppetlabs-mysql puppetlabs-firewall saz-ssh puppet-chrony puppetlabs-motd; do
    "${PUPPET_BIN}" module install --modulepath "${MODDIR}" --confdir "${WORK}/confdir" "${mod}"
  done
fi
cp -r "${HERE}/fixtures/site/." "${WORK}/codedir/environments/production/"

echo "Sandbox ready. Start the JRuby server with: ${HERE}/run-jruby.sh ${WORK}"
