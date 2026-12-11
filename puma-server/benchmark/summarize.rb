# frozen_string_literal: true

# Summarizes run-matrix.sh output into a JSON file and a Markdown table.
#   ruby summarize.rb RAW_DIR OUT.json
#
# For each server/size it reports the median over repeats (and the min-max
# spread of throughput).

require 'json'

raw = ARGV.fetch(0)
out = ARGV.fetch(1)
env = JSON.parse(File.read(File.join(raw, 'environment.json')))
runs = Dir[File.join(raw, '*-run*.json')].map { |f| JSON.parse(File.read(f)) }

def median(values)
  v = values.compact.sort
  return nil if v.empty?

  v.size.odd? ? v[v.size / 2] : ((v[(v.size / 2) - 1] + v[v.size / 2]) / 2.0)
end

order = %w[jruby puma-yjit puma]
rows = runs.group_by { |r| [r['server'], r['size']] }
           .sort_by { |(server, size), _| [size, order.index(server) || 99] }
           .map do |(server, size), rs|
  tput = rs.map { |r| r['runs_per_s'] }
  {
    'server' => server, 'size' => size, 'concurrency' => rs.first['concurrency'], 'repeats' => rs.size,
    'runs_per_s' => median(tput).round(2), 'runs_per_s_min' => tput.min.round(2), 'runs_per_s_max' => tput.max.round(2),
    'run_p50_ms' => median(rs.map { |r| r['run_p50_ms'] }).round,
    'run_p95_ms' => median(rs.map { |r| r['run_p95_ms'] }).round,
    'catalog_p50_ms' => median(rs.map { |r| r.dig('requests', 'catalog', 'p50_ms') }).round,
    'catalog_p95_ms' => median(rs.map { |r| r.dig('requests', 'catalog', 'p95_ms') }).round,
    'pss_mib' => (median(rs.map { |r| r['pss_kb'] }) / 1024.0).round,
    'first_catalog_s' => rs.first['first_catalog_s'],
    'errors' => rs.sum { |r| r['errors'] },
    'loadgen_cpu_s' => median(rs.map { |r| r['loadgen_cpu_s'] }),
    'per_repeat_runs_per_s' => rs.sort_by { |r| r['repeat'] }.map { |r| r['runs_per_s'] },
  }
end

File.write(out, JSON.pretty_generate('environment' => env, 'results' => rows))

label = { 'jruby' => 'JRuby openvox-server', 'puma-yjit' => 'Puma, YJIT on', 'puma' => 'Puma, YJIT off' }
puts '| Size | Server | Agent runs/s (min–max) | Run p50 / p95 ms | Catalog p50 / p95 ms | Memory (PSS) MiB | First catalog s | Errors |'
puts '|---:|---|---:|---:|---:|---:|---:|---:|'
rows.each do |r|
  puts "| #{r['size']} | #{label.fetch(r['server'], r['server'])} | #{r['runs_per_s']} (#{r['runs_per_s_min']}–#{r['runs_per_s_max']}) | " \
       "#{r['run_p50_ms']} / #{r['run_p95_ms']} | #{r['catalog_p50_ms']} / #{r['catalog_p95_ms']} | " \
       "#{r['pss_mib']} | #{r['first_catalog_s']} | #{r['errors']} |"
end
