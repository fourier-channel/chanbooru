#!/bin/bash
# script/anonymize_stream_compare/run.sh
#
# Proves script/anonymize_stream.rb (the streaming filter) gives the same
# result as script/anonymize_for_dev.sql (the in-database anonymizer) on the
# same rows, and runs each path's own proof:
#   1. seeds one database (seed_volume.sql, seed_rules.sql, any extra seeds);
#   2. plants canaries the drill's way: verify phase=canaries in an empty copy
#      of the schema, dumped as COPY data;
#   3. SQL side: a copy of the seeds plus the canary file, anonymized by the SQL;
#   4. stream side: the seeds' dump through the filter with --canary, loaded,
#      then post-data;
#   5. compares every public table of the two, row for row (compare.rb names
#      the differences that are random by design);
#   6. verify phase=stream on the stream side: column checks, the canary scan,
#      SQL shape = the filter's shape of its output = of its input, canaries
#      removed;
#   7. the SQL's own flow on another copy: verify before, then the filter's
#      ledger compared entry for entry with the one verify before built from
#      the same rows, then the SQL, verify after.
#
#   script/anonymize_stream_compare/run.sh [extra_seed.sql ...]
#
# Exit 0 equal; 1 a difference, a refusal or a failed step (printed); 2 could
# not run (docker, an image or the checkout missing).
#
# Where it runs: any box with docker, the postgres:16.16-bookworm image and the
# danbooru:development image. Everything runs with --network none and
# Postgres listens on a socket only (listen_addresses=''), which both
# anonymizers' guards require. It does NOT run inside the commit gate: the
# test container has no Postgres server binaries, and dev's Postgres listens on
# TCP, so the anonymizer's guard refuses there.
#
# Both sides use one fixed key (test_key), allowed only because the
# configuration below is a test one (matrix_server ends in .example).
set -u
CO=$(cd "$(dirname "$0")/../.." && pwd)
HERE="$CO/script/anonymize_stream_compare"
command -v docker >/dev/null || { echo "docker is not installed -- fix: run this on a box with docker"; exit 2; }
for img in postgres:16.16-bookworm danbooru:development; do
  docker image inspect "$img" >/dev/null 2>&1 || { echo "image $img is missing -- fix: docker pull postgres:16.16-bookworm, or build the dev image (bin/dev build)"; exit 2; }
done
W=$(mktemp -d "${TMPDIR:-/tmp}/anoncmp.XXXXXX") || exit 2
chmod 0755 "$W"
KEY=000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f
CFG='{"keep_names":["sample","gate"],"jail_names":["sample"],"matrix_server":"chat.example","jail_tag":"troll_jail","prefixes":[{"prefix":"4chan_","provenance":"Imageboard/web surface","target_kind":"site","action":"keep"},{"prefix":"41chan_","provenance":"Matrix","target_kind":"server","action":"pseudonymize"}]}'
echo "$CFG" > "$W/cfg.json"
VOL=anoncmp-sock-$$
docker volume create "$VOL" >/dev/null || exit 2
cid=$(docker run -d --rm --network none --memory 2g -e POSTGRES_USER=danbooru -e POSTGRES_HOST_AUTH_METHOD=trust \
  -v "$VOL:/var/run/postgresql" -v "$CO:/co:ro" -v "$W:/w" postgres:16.16-bookworm -c listen_addresses='') || exit 2
# The container is --rm: stopping it removes it, then its socket volume can go.
trap 'docker stop $cid >/dev/null; for i in 1 2 3 4 5; do docker volume rm $VOL >/dev/null 2>&1 && break; sleep 1; done; rm -rf "$W"' EXIT
for i in $(seq 1 60); do docker logs "$cid" 2>&1 | grep -q "init process complete" && docker exec "$cid" pg_isready -q && break; sleep 1; done
docker exec "$cid" pg_isready -q || { echo "postgres did not start in 60 s"; docker logs "$cid" 2>&1 | tail -5; exit 2; }
q() { local d=$1; shift; docker exec -i "$cid" psql -U danbooru -d "$d" -X -q -v ON_ERROR_STOP=1 "$@"; }
step() { echo "== $1"; }
fail() { echo "FAIL: $1"; grep -m3 -E "ERROR|HINT|refused" "$2"; exit 1; }

step "structure"
docker exec "$cid" createdb -U danbooru raw || exit 2
q raw -f /co/db/structure.sql > "$W/setup.log" 2>&1 || fail "db/structure.sql did not load" "$W/setup.log"
q raw -c "INSERT INTO ar_internal_metadata (key, value, created_at, updated_at) VALUES ('environment', 'production', now(), now()) ON CONFLICT (key) DO NOTHING"
HEAD=$(q raw -Atc "SELECT max(version) FROM schema_migrations")
for s in seed_volume.sql seed_rules.sql "$@"; do
  step "seed $s"
  case $s in /*) src=$s ;; *) src=$HERE/$s ;; esac
  cp "$src" "$W/seed.sql" || exit 2
  q raw -f /w/seed.sql > "$W/seed.log" 2>&1 || fail "seed $s did not load" "$W/seed.log"
done
step "foreign keys"
q raw -f /co/script/anonymize_stream_compare/fkcheck.sql > "$W/fk.log" 2>&1 || { echo "FAIL: the seeds break foreign keys"; grep -v "^psql:" "$W/fk.log"; exit 1; }
q raw -c "CREATE SCHEMA anon_guard; CREATE TABLE anon_guard.armed (at timestamptz NOT NULL DEFAULT now()); INSERT INTO anon_guard.armed DEFAULT VALUES;" >/dev/null

step "canaries (verify phase=canaries on an empty copy of the schema)"
docker exec "$cid" createdb -U danbooru canarydb || exit 2
q canarydb -c "CREATE EXTENSION IF NOT EXISTS pgcrypto" >/dev/null
q canarydb -f /co/db/structure.sql > "$W/canary-setup.log" 2>&1 || fail "structure into canarydb" "$W/canary-setup.log"
q canarydb -v phase=canaries -v cfg="$CFG" -f /co/script/anonymize_for_dev_verify.sql > "$W/canaries.log" 2>&1 || fail "verify canaries" "$W/canaries.log"
TOKEN=$(sed -n "s/^\[verify canaries\] committed. Canary token (fake, safe to note down): //p" "$W/canaries.log")
TABLES=$(sed -n "s/^\[verify canaries\] tables: //p" "$W/canaries.log")
[ -n "$TOKEN" ] && [ -n "$TABLES" ] || { echo "FAIL: phase=canaries printed no token or no tables"; tail -5 "$W/canaries.log"; exit 1; }
docker exec "$cid" sh -c "pg_dump -U danbooru --data-only $(for t in $TABLES; do printf -- '-t public.%s ' "$t"; done) canarydb" > "$W/canary.copy" || exit 1
echo "token $TOKEN; $(grep -c "^COPY " "$W/canary.copy") tables"

step "sql anonymizer (seeds + canaries)"
docker exec "$cid" createdb -U danbooru -T raw sqlside || exit 2
q sqlside -f /w/canary.copy > "$W/sql-canary.log" 2>&1 || fail "the canary file into sqlside" "$W/sql-canary.log"
q sqlside -v cfg="$CFG" -v expected_head="$HEAD" -v test_key="$KEY" -f /co/script/anonymize_for_dev.sql > "$W/sql.log" 2>&1 || fail "the SQL anonymizer" "$W/sql.log"

step "stream filter"
# pre-data as the drill loads it: the extensions first (pg_dump -n public does
# not carry them), then the schema without its CREATE SCHEMA line.
docker exec "$cid" createdb -U danbooru streamside || exit 2
q streamside -c "CREATE EXTENSION btree_gin; CREATE EXTENSION fuzzystrmatch; CREATE EXTENSION pg_trgm; CREATE EXTENSION pgcrypto; CREATE EXTENSION pgstattuple" >/dev/null || exit 2
docker exec "$cid" sh -c 'pg_dump -U danbooru -s --section=pre-data -n public raw | grep -vx "CREATE SCHEMA public;" | psql -U danbooru -X -q -v ON_ERROR_STOP=1 streamside' > "$W/pre.log" 2>&1 || fail "pre-data" "$W/pre.log"
docker run --rm --network none --memory 2g -v "$VOL:/var/run/postgresql" -v "$CO:/danbooru:ro" -v "$W:/w" -w /danbooru --entrypoint bash danbooru:development -c "
  D='pg_dump -h /var/run/postgresql -U danbooru --data-only -n public raw'
  bundle exec ruby script/anonymize_stream.rb --cfg /w/cfg.json --expected-head $HEAD --test-key $KEY --canary /w/canary.copy --report /w/report.json 3< <(\$D) < <(\$D) 2>/w/stream.err \
    | psql -h /var/run/postgresql -U danbooru -X -q -v ON_ERROR_STOP=1 streamside > /w/load.log 2>&1
  echo \"\${PIPESTATUS[0]} \${PIPESTATUS[1]}\" > /w/rc" || exit 2
read -r frc lrc < "$W/rc"
grep -v '^\[stream\] ' "$W/stream.err" | grep -v 'dev password' | head -20
[ "$frc" = 0 ] || fail "the filter exited $frc" "$W/stream.err"
[ "$lrc" = 0 ] || fail "psql loading the filter's output exited $lrc" "$W/load.log"
docker exec "$cid" sh -c 'pg_dump -U danbooru -s --section=post-data -n public raw | psql -U danbooru -X -q -v ON_ERROR_STOP=1 streamside' > "$W/post.log" 2>&1 || fail "post-data on the filter's output" "$W/post.log"

step "compare"
docker run --rm --network none -v "$VOL:/var/run/postgresql" -v "$CO:/co:ro" --entrypoint ruby danbooru:development /co/script/anonymize_stream_compare/compare.rb
crc=$?

step "verify stream (scan, shape, canaries removed)"
q streamside -v phase=stream -v cfg="$CFG" -v token="$TOKEN" -v report="$(cat "$W/report.json")" -f /co/script/anonymize_for_dev_verify.sql > "$W/stream-verify.log" 2>&1 || fail "verify stream" "$W/stream-verify.log"
grep -E "scan clean|shape equal|canary rows removed" "$W/stream-verify.log" | sed 's/^.*NOTICE: *//'

step "the SQL's own flow: verify before, anonymize, verify after"
docker exec "$cid" createdb -U danbooru -T raw sqlflow || exit 2
q sqlflow -v phase=before -v cfg="$CFG" -f /co/script/anonymize_for_dev_verify.sql > "$W/flow-before.log" 2>&1 || fail "verify before" "$W/flow-before.log"
step "ledger: the filter's against verify before's, built from the same rows"
# The filter reads sqlflow as verify before left it (seeds plus before's own
# canaries), writes its ledger, and checks its own output (thrown away)
# against it: a ledger hit there refuses. Pass 1 arrives through a FIFO
# (--pass1), as the drill feeds it; the stream filter step above uses fd 3.
docker run --rm --network none --memory 2g -v "$VOL:/var/run/postgresql" -v "$CO:/danbooru:ro" -v "$W:/w" -w /danbooru --entrypoint bash danbooru:development -c "
  D='pg_dump -h /var/run/postgresql -U danbooru --data-only -n public sqlflow'
  mkfifo /w/pass1.fifo && { \$D > /w/pass1.fifo & }
  bundle exec ruby script/anonymize_stream.rb --cfg /w/cfg.json --expected-head $HEAD --test-key $KEY --ledger-out /w/ledger.jsonl --pass1 /w/pass1.fifo < <(\$D) 2>/w/ledger.err >/dev/null
  echo \$? > /w/lrc; wait" || exit 2
[ "$(cat "$W/lrc")" = 0 ] || fail "the filter on sqlflow exited $(cat "$W/lrc")" "$W/ledger.err"
grep "^\[anon\] ledger:" "$W/ledger.err"
docker run --rm --network none -v "$VOL:/var/run/postgresql" -v "$CO:/co:ro" -v "$W:/w" --entrypoint ruby danbooru:development /co/script/anonymize_stream_compare/ledger_compare.rb /w/ledger.jsonl || { echo "FAIL: the two ledgers differ (above)"; exit 1; }
q sqlflow -v cfg="$CFG" -v expected_head="$HEAD" -f /co/script/anonymize_for_dev.sql > "$W/flow-sql.log" 2>&1 || fail "the SQL anonymizer after verify before" "$W/flow-sql.log"
q sqlflow -v phase=after -v cfg="$CFG" -f /co/script/anonymize_for_dev_verify.sql > "$W/flow-after.log" 2>&1 || fail "verify after" "$W/flow-after.log"
grep -E "scan clean|shape equal" "$W/flow-after.log" | sed 's/^.*NOTICE: *//'
[ "$crc" = 0 ] || { echo "FAIL: the two anonymizers differ (above)"; exit 1; }
echo "PASS"
