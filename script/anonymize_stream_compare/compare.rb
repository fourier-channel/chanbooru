# Compares every public table of sqlside (anonymized by the SQL) with
# streamside (loaded from the streaming filter), as sorted row text.
# Run by run.sh inside the dev image, over the comparison's socket.
#
# NAMED differences, random by design on both sides and so left out of the
# row text (each is checked for shape instead, below):
#   users.bcrypt_password_hash        a fresh bcrypt salt per account and run
#   ar_internal_metadata created_at, updated_at, and the anonymized_for_dev
#                                     row's value: the run's own time
NAMED = {
  "users" => %w[bcrypt_password_hash],
  "ar_internal_metadata" => %w[created_at updated_at],
}.freeze
ROWS_LEFT_OUT = { "ar_internal_metadata" => "key <> 'anonymized_for_dev'" }.freeze

def psql(db, sql)
  out = IO.popen(["psql", "-h", "/var/run/postgresql", "-U", "danbooru", "-d", db, "-X", "-At", "-0", "-v", "ON_ERROR_STOP=1", "-c", sql], &:read)
  raise "psql on #{db} failed: #{sql[0, 200]}" unless $?.success?

  out
end

tables = psql("sqlside", "SELECT tablename FROM pg_tables WHERE schemaname = 'public' ORDER BY 1").split("\0")
stables = psql("streamside", "SELECT tablename FROM pg_tables WHERE schemaname = 'public' ORDER BY 1").split("\0")
abort "FAIL: the two sides have different tables: #{(tables - stables) | (stables - tables)}" if tables != stables

results = tables.map do |t|
  skip = (NAMED[t] || []).map { "'#{it}'" }.join(",")
  cols = psql("sqlside", "SELECT string_agg(quote_ident(column_name), ',' ORDER BY ordinal_position) FROM information_schema.columns " \
                         "WHERE table_schema = 'public' AND table_name = '#{t}'#{" AND column_name NOT IN (#{skip})" unless skip.empty?}").strip
  where = ROWS_LEFT_OUT[t] ? " WHERE #{ROWS_LEFT_OUT[t]}" : ""
  sql = "SELECT r FROM (SELECT ROW(#{cols})::text AS r FROM public.#{t}#{where}) s ORDER BY r COLLATE \"C\""
  a = psql("sqlside", sql).split("\0")
  b = psql("streamside", sql).split("\0")
  next [t, a.size, nil] if a == b

  only_a = a - b
  only_b = b - a
  [t, a.size, ["DIFF #{t}: sql=#{a.size} stream=#{b.size} rows; only in sql: #{only_a.size}, only in stream: #{only_b.size}",
               *only_a.first(3).map { "   sql:    #{it[0, 300]}" }, *only_b.first(3).map { "   stream: #{it[0, 300]}" }]]
end
diffs = results.filter_map { _3 }
diffs.each { puts it }

shape = %w[sqlside streamside].map do |db|
  n = psql(db, "SELECT count(*) FROM users WHERE bcrypt_password_hash !~ '^\\$2a\\$10\\$.{53}$'").strip
  puts "#{db}: users whose hash is not a cost-10 bcrypt: #{n}"
  marker = psql(db, "SELECT count(*) FROM ar_internal_metadata WHERE key = 'anonymized_for_dev' AND value ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T'").strip
  puts "#{db}: anonymized_for_dev marker rows: #{marker}"
  n == "0" && marker == "1"
end

puts "#{tables.size} tables, #{results.sum { _2 }} rows compared, #{diffs.size} differing"
exit((diffs.empty? && shape.all?) ? 0 : 1)
