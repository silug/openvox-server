# frozen_string_literal: true

# Closed-loop load generator that behaves like a fleet of agents.
#
#   ruby loadgen.rb run  --url https://localhost:8141 --work WORK_DIR \
#        --concurrency 8 --duration 60 [--warmup 30] [--mode agent|catalog] \
#        [--json results.json]
#   ruby loadgen.rb dump --url https://localhost:8141 --work WORK_DIR --node NAME
#
# Each virtual agent loops over its nodes using that node's client
# certificate over a new TLS connection per run, kept alive within the run. In "agent" mode one
# iteration is what `puppet agent -t` sends: node, pluginfacts and plugin
# file_metadatas, catalog, report. In "catalog" mode it is the catalog POST
# only.

require 'json'
require 'time'
require 'net/http'
require 'openssl'
require 'optparse'
require 'securerandom'
require 'uri'

opts = { concurrency: 8, duration: 60, warmup: 0, mode: 'agent' }
cmd = ARGV.shift
OptionParser.new do |o|
  o.on('--url URL') { |v| opts[:url] = v }
  o.on('--work DIR') { |v| opts[:work] = File.expand_path(v) }
  o.on('--concurrency N', Integer) { |v| opts[:concurrency] = v }
  o.on('--duration SECONDS', Float) { |v| opts[:duration] = v }
  o.on('--warmup SECONDS', Float) { |v| opts[:warmup] = v }
  o.on('--mode MODE', %w[agent catalog]) { |v| opts[:mode] = v }
  o.on('--json FILE') { |v| opts[:json] = v }
  o.on('--node NAME') { |v| opts[:node] = v }
end.parse!(ARGV)

uri = URI(opts.fetch(:url))
work = opts.fetch(:work)
ca_file = File.join(work, 'confdir/ssl/certs/ca.pem')
nodes = Dir[File.join(work, 'nodes', '*')].sort.map do |dir|
  { name: File.basename(dir),
    cert: OpenSSL::X509::Certificate.new(File.read(File.join(dir, 'cert.pem'))),
    key: OpenSSL::PKey.read(File.read(File.join(dir, 'key.pem'))),
    facts: JSON.parse(File.read(File.join(dir, 'facts.json'))) }
end
raise "No nodes in #{work}/nodes; run make-nodes.rb" if nodes.empty?

ACCEPT_JSON = 'application/vnd.puppet.rich+json, application/json, application/vnd.puppet.rich+msgpack, ' \
              'application/x-msgpack, text/pson'
ENV_Q = 'environment=production'

def connect(uri, node, ca_file)
  http = Net::HTTP.new(uri.host, uri.port)
  http.use_ssl = true
  http.ca_file = ca_file
  http.cert = node[:cert]
  http.key = node[:key]
  http.verify_mode = OpenSSL::SSL::VERIFY_PEER
  http.keep_alive_timeout = 300
  http.read_timeout = 600
  http.start
end

def catalog_request(node)
  body = URI.encode_www_form(
    'environment' => 'production',
    'facts_format' => 'application/json',
    'facts' => JSON.generate('name' => node[:name], 'values' => node[:facts],
                             'timestamp' => Time.now.utc.iso8601, 'expiration' => (Time.now.utc + 1800).iso8601),
    'transaction_uuid' => SecureRandom.uuid,
    'job_id' => '', 'static_catalog' => 'true', 'checksum_type' => 'sha256.sha384.sha512.sha224.md5',
    'configured_environment' => 'production'
  )
  req = Net::HTTP::Post.new("/puppet/v3/catalog/#{node[:name]}?#{ENV_Q}")
  req['Accept'] = ACCEPT_JSON.sub(', application/vnd.puppet.rich+msgpack, application/x-msgpack', '')
  req['Content-Type'] = 'application/x-www-form-urlencoded'
  req.body = body
  req
end

def report_body(node, catalog_version)
  now = Time.now.utc.iso8601
  JSON.generate(
    'host' => node[:name], 'time' => now, 'configuration_version' => catalog_version,
    'transaction_uuid' => SecureRandom.uuid, 'report_format' => 12, 'puppet_version' => '9.3.0',
    'status' => 'unchanged', 'transaction_completed' => true, 'noop' => true, 'noop_pending' => false,
    'environment' => 'production', 'logs' => [], 'metrics' => {}, 'resource_statuses' => {},
    'corrective_change' => false, 'catalog_uuid' => SecureRandom.uuid, 'cached_catalog_status' => 'not_used',
    'kind' => 'apply', 'code_id' => nil, 'job_id' => nil, 'server_used' => 'localhost:8140'
  )
end

# One agent run; returns [[label, seconds, status], ...]
def agent_run(http, node, mode)
  results = []
  timed = lambda do |label, req|
    t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    res = http.request(req)
    results << [label, Process.clock_gettime(Process::CLOCK_MONOTONIC) - t, res.code.to_i]
    res
  end
  if mode == 'agent'
    node_req = Net::HTTP::Get.new("/puppet/v3/node/#{node[:name]}?#{ENV_Q}&configured_environment=production&transaction_uuid=#{SecureRandom.uuid}&fail_on_404=true")
    node_req['Accept'] = ACCEPT_JSON
    timed.call('node', node_req)
    %w[pluginfacts plugins].each do |mount|
      q = "#{ENV_Q}&links=follow&recurse=true&source_permissions=ignore&ignore=.hg&checksum_type=sha256"
      req = Net::HTTP::Get.new("/puppet/v3/file_metadatas/#{mount}?#{q}")
      req['Accept'] = ACCEPT_JSON
      timed.call("file_metadatas/#{mount}", req)
    end
  end
  res = timed.call('catalog', catalog_request(node))
  if mode == 'agent'
    version = res.code == '200' ? JSON.parse(res.body)['version'].to_s : ''
    req = Net::HTTP::Put.new("/puppet/v3/report/#{node[:name]}?#{ENV_Q}")
    req['Accept'] = ACCEPT_JSON
    req['Content-Type'] = 'application/json'
    req.body = report_body(node, version)
    timed.call('report', req)
  end
  results
end

def percentile(sorted, pct)
  return nil if sorted.empty?

  sorted[[(pct / 100.0 * sorted.size).ceil - 1, 0].max]
end

case cmd
when 'dump'
  node = nodes.find { |n| n[:name] == opts.fetch(:node) } or abort "unknown node #{opts[:node]}"
  http = connect(uri, node, ca_file)
  res = http.request(catalog_request(node))
  abort "HTTP #{res.code}: #{res.body[0, 500]}" unless res.code == '200'
  puts res.body
when 'run'
  conc = opts[:concurrency]
  stop_warmup = Process.clock_gettime(Process::CLOCK_MONOTONIC) + opts[:warmup]
  stop_at = stop_warmup + opts[:duration]
  samples = Queue.new
  runs = Queue.new
  cpu_start = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
  threads = Array.new(conc) do |t|
    mine = nodes.select.with_index { |_, i| i % conc == t }
    mine = [nodes[t % nodes.size]] if mine.empty?
    # Block-local variables: `node`, `http` and `res` also exist at the top
    # level of this script, and threads must not share them.
    Thread.new do |; i, now, node, http, started, res, finished|
      i = 0
      loop do
        now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        break if now >= stop_at

        node = mine[i % mine.size]
        i += 1
        http = nil
        begin
          started = now
          # Like an agent: a new TLS connection per run, kept alive within it.
          http = connect(uri, node, ca_file)
          res = agent_run(http, node, opts[:mode])
          finished = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          # Only count runs that started after warmup and ended before the stop time.
          if started >= stop_warmup && finished <= stop_at
            res.each { |r| samples << r }
            runs << (finished - started)
          end
        rescue StandardError => e
          samples << ['error', 0, 0]
          warn "#{node[:name]}: #{e.class}: #{e.message}"
        ensure
          http&.finish if http&.started?
        end
      end
    end
  end
  threads.each(&:join)
  cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID) - cpu_start

  all = []
  all << samples.pop until samples.empty?
  run_times = []
  run_times << runs.pop until runs.empty?
  by_label = all.group_by(&:first)
  summary = {
    'url' => opts[:url], 'mode' => opts[:mode], 'concurrency' => conc, 'duration_s' => opts[:duration],
    'warmup_s' => opts[:warmup], 'nodes' => nodes.size,
    'runs' => run_times.size, 'runs_per_s' => (run_times.size / opts[:duration]).round(3),
    'run_p50_ms' => ((percentile(run_times.sort, 50) || 0) * 1000).round,
    'run_p95_ms' => ((percentile(run_times.sort, 95) || 0) * 1000).round,
    'loadgen_cpu_s' => cpu.round(2),
    'errors' => all.count { |l, _, s| l == 'error' || s >= 400 },
    'requests' => by_label.reject { |l, _| l == 'error' }.to_h do |label, rows|
      lat = rows.map { |r| r[1] }.sort
      [label, { 'count' => rows.size, 'non_2xx' => rows.count { |r| r[2] >= 300 },
                'p50_ms' => (percentile(lat, 50) * 1000).round, 'p95_ms' => (percentile(lat, 95) * 1000).round,
                'max_ms' => (lat.last * 1000).round }]
    end,
  }
  puts JSON.pretty_generate(summary)
  File.write(opts[:json], JSON.pretty_generate(summary)) if opts[:json]
else
  abort 'usage: loadgen.rb run|dump [options]'
end
