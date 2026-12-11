# frozen_string_literal: true

# Compares two catalogs, ignoring fields that differ on every compile.
#   ruby compare-catalogs.rb A.json B.json
require 'json'

VOLATILE = %w[version catalog_uuid].freeze

def normalize(path)
  cat = JSON.parse(File.read(path))
  VOLATILE.each { |k| cat.delete(k) }
  cat
end

a = normalize(ARGV.fetch(0))
b = normalize(ARGV.fetch(1))
if a == b
  puts "identical (ignoring #{VOLATILE.join(', ')}): #{a['resources'].size} resources, #{a['edges'].size} edges"
else
  (a.keys | b.keys).each { |k| puts "differs: #{k}" unless a[k] == b[k] }
  exit 1
end
