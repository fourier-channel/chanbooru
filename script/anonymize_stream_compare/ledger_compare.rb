# Compares the filter's ledger (--ledger-out, one JSON [kind, value] per line)
# with anon_snapshot.ledger_scan, which verify phase=before built from the
# same rows of the sqlflow database. Run by run.sh inside the dev image, over
# the comparison's socket. Test data only: both sides hold the seeds' fake
# originals, so each difference is printed in full.
require "json"

mine = File.readlines(ARGV.fetch(0), chomp: true).to_set { JSON.parse(it) }
out = IO.popen(["psql", "-h", "/var/run/postgresql", "-U", "danbooru", "-d", "sqlflow", "-X", "-At", "-v", "ON_ERROR_STOP=1",
                "-c", "SELECT jsonb_build_array(kind, value)::text FROM anon_snapshot.ledger_scan"], &:read)
abort "FAIL: psql could not read anon_snapshot.ledger_scan on sqlflow" unless $?.success?
sql = out.lines(chomp: true).to_set { JSON.parse(it) }

only_sql = (sql - mine).sort
only_filter = (mine - sql).sort
only_sql.first(10).each { puts "   only in the SQL's ledger:    #{it.inspect}" }
only_filter.first(10).each { puts "   only in the filter's ledger: #{it.inspect}" }
kinds = sql.map(&:first).tally.sort.map { |k, n| "#{k} #{n}" }.join(", ")
puts "ledger: sql=#{sql.size} filter=#{mine.size} entries; only in sql: #{only_sql.size}, only in filter: #{only_filter.size} (#{kinds})"
exit((only_sql.empty? && only_filter.empty?) ? 0 : 1)
