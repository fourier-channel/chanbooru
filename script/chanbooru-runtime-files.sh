# What the production image carries that a release does not: Ruby, the system
# packages and the gems. A commit touching any of these needs a new image;
# anything else ships as a release (bin/chanbooru-release). Sourced by
# bin/chanbooru-deploy, which rebuilds the image when one of these changed
# since it was built, and by script/change-tests.sh, which runs every test when
# one changed.
# Kept to what changes the image's CONTENTS: the build script and the builder's
# config change how it is built, not what it holds.
# shellcheck disable=SC2034
RUNTIME_FILES=(Dockerfile Gemfile Gemfile.lock lib/dtext_rb .ruby-version config/openresty-patches)

# What the DEV image the tests run in carries that the checked-out tree does
# not: the runtime above, plus /node_modules, built from the JS manifest and
# lockfile. Production builds its packs per release (bin/chanbooru-release), so
# those two are not in RUNTIME_FILES. script/run-tests.sh warns when the dev
# image was built from other inputs than HEAD's, and the cloud gate runner keys
# its stored test image on this list, so a change outside it reuses the image.
# shellcheck disable=SC2034
DEV_RUNTIME_FILES=("${RUNTIME_FILES[@]}" package.json package-lock.json)
