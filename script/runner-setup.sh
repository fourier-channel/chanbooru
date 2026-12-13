#!/usr/bin/env bash
#
# Bring the test stack up on a cloud gate runner VM booted from the snapshot
# (coherence `runner_setup`, posts #1622, #1713). Run at the checkout root, as
# root. The VM has no way out, so nothing is pulled: every image is already
# on it, built by script/runner-build.sh or pulled as `runner_images`.
set -euo pipefail
ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT"

# The containers run as danbooru (uid 1000) and write into the mounted tree
# (public/packs-test, log/), as they do on vesper, where the checkout is
# uid 1000's. The gate then runs git here as root on a tree it does not own.
git config --global --add safe.directory "$ROOT"
chown -R 1000:1000 "$ROOT"

# .env is gitignored, so the shipped checkout has none, and without it compose
# falls back to upstream's ghcr.io development image. script/run-tests.sh
# reads the same line.
printf 'DANBOORU_DEV_IMAGE=danbooru:development\n' > .env

# Compose names iqdb by tag alone (evazion/iqdb), and a pull by digest leaves
# no tag, so name the one iqdb image on the VM.
if ! docker image inspect evazion/iqdb:latest > /dev/null 2>&1; then
  mapfile -t IQDB < <(docker images --no-trunc --format '{{.ID}}' evazion/iqdb | sort -u)
  if [[ "${#IQDB[@]}" -ne 1 ]]; then
    echo "FAIL: expected exactly one evazion/iqdb image on the runner, found ${#IQDB[@]}."
    echo "fix:  list evazion/iqdb by digest in runner_images, once."
    exit 2
  fi
  docker tag "${IQDB[0]}" evazion/iqdb:latest
fi

# The services the test network reaches, as on vesper; not the dev server,
# webpack, jobs, cron or nginx. `test` waits on migrations, which prepares
# the test databases.
docker compose -f docker-compose.dev.yaml up --detach --pull never \
  postgres redis iqdb sqs archives-service test
