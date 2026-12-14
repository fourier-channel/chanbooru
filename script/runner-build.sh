#!/usr/bin/env bash
#
# Build, on the cloud gate runner's builder VM, every image the test stack
# runs in that is not pulled: danbooru:development, chanbooru-elasticmq and
# chanbooru-archives (coherence `runner_build`, posts #1622, #1713). The VM
# then becomes the snapshot every runner boots from.
#
# Run at the checkout root, as root, on a fresh docker-ce VM whose only way
# out is the egress allowlist proxy in HTTP(S)_PROXY. Pulled images (postgres,
# redis, iqdb) are coherence's `runner_images`, not built here.
#
# NOT bin/build-docker-image: that builds in a buildx docker-container
# builder, a container of its own that does not see the proxy, limited to one
# stage at a time for vesper's memory. Here the daemon's own BuildKit builds,
# and the proxy reaches every RUN as the predefined proxy build args, which
# stay out of the image's history and its cache keys.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

HEAD_SHA="$(git rev-parse HEAD)"
REV="${DOCKER_IMAGE_REVISION:-$HEAD_SHA}"
if [[ "$REV" != "$HEAD_SHA" ]]; then
  echo "FAIL: DOCKER_IMAGE_REVISION is $REV, but the checkout is at $HEAD_SHA."
  echo "fix:  build at the commit the image is named for: check out $REV, or unset DOCKER_IMAGE_REVISION."
  exit 2
fi
DATE="$(TZ=UTC git show --no-patch --date=format-local:%Y-%m-%dT%H:%M:%SZ --format=%cd HEAD)"

# curl and apt read the lowercase names, other tools the uppercase ones.
export http_proxy="${http_proxy:-${HTTP_PROXY:-}}" https_proxy="${https_proxy:-${HTTPS_PROXY:-}}" no_proxy="${no_proxy:-${NO_PROXY:-}}"
export HTTP_PROXY="${HTTP_PROXY:-$http_proxy}" HTTPS_PROXY="${HTTPS_PROXY:-$https_proxy}" NO_PROXY="${NO_PROXY:-$no_proxy}"
PROXY_ARGS=()
for v in HTTP_PROXY HTTPS_PROXY NO_PROXY http_proxy https_proxy no_proxy; do
  if [[ -n "${!v}" ]]; then PROXY_ARGS+=(--build-arg "$v"); fi
done

echo "== danbooru:development from ${HEAD_SHA:0:12}"
git archive HEAD | docker build - --target development --tag danbooru:development \
  --build-arg DOCKER_IMAGE_REVISION="$REV" --build-arg DOCKER_IMAGE_BUILD_DATE="$DATE" \
  --build-arg JOBS="$(nproc)" "${PROXY_ARGS[@]}"

# Tagged as bin/chanbooru-image tags them: the tree hash of docker/<name>, the
# tag docker-compose.dev.yaml names with pull_policy: never.
for name in elasticmq archives; do
  tag="$(git rev-parse "HEAD:docker/$name" | cut -c1-12)"
  if ! grep -qx "    image: chanbooru-$name:$tag" docker-compose.dev.yaml; then
    echo "FAIL: docker-compose.dev.yaml does not name chanbooru-$name:$tag, the tree hash of docker/$name at HEAD."
    echo "fix:  set the service's image to chanbooru-$name:$tag in docker-compose.dev.yaml and commit it with docker/$name."
    exit 2
  fi
  # Promoted, not built where it runs (bin/chanbooru-image): coherence's
  # runner_load puts the promoted image on the builder, and that is the one
  # the tests use (coordinator #1823, #1825). Built here only when absent.
  if docker image inspect "chanbooru-$name:$tag" >/dev/null 2>&1; then
    echo "== chanbooru-$name:$tag is loaded (promoted); not built"
    continue
  fi
  echo "== chanbooru-$name:$tag"
  git archive "HEAD:docker/$name" | docker build - --tag "chanbooru-$name:$tag" \
    --label "org.opencontainers.image.revision=$REV" "${PROXY_ARGS[@]}"
done
