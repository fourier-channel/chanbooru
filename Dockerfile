# syntax=docker/dockerfile:1

# Build:
#
#   git archive HEAD | docker buildx build - --tag danbooru --load --build-arg SOURCE_COMMIT=$(git rev-parse HEAD)
#
# Run:
#
#   # Run the Danbooru webserver. Run Postgres first because a database is necessary for Danbooru to function.
#   docker run --rm -it --network host -e POSTGRES_USER=danbooru -e POSTGRES_HOST_AUTH_METHOD=trust -v $PWD/danbooru-postgres:/var/lib/postgresql/data ghcr.io/danbooru/postgres:14.1 -c listen_addresses=localhost
#   docker run --rm -it --network host -v $PWD:/danbooru danbooru
#
#   # Run a Bash or Ruby shell inside the Danbooru container (for development or debugging).
#   docker run --rm -it --network host -v $PWD:/danbooru danbooru bash
#   docker run --rm -it --network host -v $PWD:/danbooru danbooru bin/rails console
#
# See https://github.com/danbooru/danbooru/wiki/Docker-Guide for more details.

# You must also update .ruby-version and the Gemfile when updating the Ruby version.
# These versions are used by bin/danbooru-dev-entrypoint to detect whether the current installed docker containers are outdated
ARG RUBY_VERSION="4.0.10"
ARG RUBY_MAJOR_VERSION="4.0"

# The comments above these ARGs help renovate figure out where to check for new versions of these dependencies.
# github: mozilla/mozjpeg
ARG MOZJPEG_VERSION="4.1.5"
# github: libvips/libvips
ARG VIPS_VERSION="8.18.5"
# github: FFmpeg/FFmpeg
ARG FFMPEG_VERSION="9.0.2"
# github: exiftool/exiftool
ARG EXIFTOOL_VERSION="13.55"
# github: openresty/openresty
ARG OPENRESTY_VERSION="1.29.2.5"
# Fork: sha256 of openresty-$OPENRESTY_VERSION.tar.gz, checked before it is built
# (signature by the OpenResty release key checked when pinned). Update with the version.
ARG OPENRESTY_SHA256="3195e665c97023419051dc51d195e9f774a3d00ed6e7cd8a3751c4722ea0a8c1"
ARG NODE_VERSION="24.19.0"
ARG UBUNTU_VERSION="resolute-20261006@sha256:c098726dd9b9733f3e885f8de0ef375206a311b0a317eadc40d347b1115fb944"
# Remember to update the UBUNTU_SNAPSHOT ARG below when UBUNTU_VERSION is updated
ARG UBUNTU_SNAPSHOT="20261028T000000Z"
# Fork: rclone's own static build, not Ubuntu's package. Ubuntu's rclone 1.60 is
# built with go1.26.0 and carried 1 critical and 25 highs with a fix (scan of
# 2026-10-24); no newer one is packaged. Only the binary is copied.
# docker: rclone/rclone
ARG RCLONE_IMAGE="rclone/rclone:1.76.0@sha256:7cbeec24a44f206067597c0368be4de90ae19a64d5113c7d1938bd737a81e466"


# The base layer for everything.
FROM ubuntu:$UBUNTU_VERSION AS base
SHELL ["/bin/bash", "-xeuo", "pipefail", "-O", "globstar", "-O", "dotglob", "-c"]

ARG RUBY_MAJOR_VERSION
ARG UBUNTU_SNAPSHOT
ENV DEBIAN_FRONTEND="noninteractive"
ENV LANG=C.UTF-8
ENV GEM_HOME=/home/danbooru/bundle
ENV GEM_PATH=/home/danbooru/bundle/ruby/${RUBY_MAJOR_VERSION}.0:/usr/local/lib/ruby/gems/${RUBY_MAJOR_VERSION}.0
ENV PATH=$GEM_HOME/bin:$PATH

RUN <<EOS
  userdel ubuntu
  # 0755, not login.defs' 0750: the test runner's lookup watcher runs as root
  # with every capability dropped, and the daemon's own builder (the cloud
  # runner's) keeps the 0750, which hides every gem from it.
  useradd --user-group danbooru --create-home --shell /bin/bash --key HOME_MODE=0755

  cat > /etc/apt/apt.conf.d/local <<EOF
    Dpkg::Options {
      "--force-confnew";
      "--force-confdef";
      "--log=/dev/null";
    }

    Dir::Log::History "/dev/null";
    Dir::Log::Terminal "/dev/null";

    # FORK CHANGE (coordinator #1095, 2026-12-10): ride out a degraded Ubuntu
    # snapshot service, which answers 502/503 on a share of cold fetches. Ten
    # tries per file, backing off up to 30 s between them.
    Acquire::Retries "10";
    Acquire::Retries::Delay "true";
    Acquire::Retries::Delay::Maximum "30";
EOF

  apt-get install --update -y --no-install-recommends ca-certificates

  cat > /etc/apt/apt.conf.d/50snapshot <<EOF
    APT::Snapshot "$UBUNTU_SNAPSHOT";
    Acquire::Snapshots::URI::Host::ports.ubuntu.com "https://snapshot.ubuntu.com/ubuntu/@SNAPSHOTID@/";
EOF

  rm -rf /var/lib/apt/lists/*
  # libheif-plugin-libde265 (HEIC) is left out on purpose. We only accept AVIF, and libde265 has a history of security bugs.
  apt-get install --update -y --no-install-recommends \
    postgresql-client mkvtoolnix openssl perl perl-modules-5.40 libpq5 libpcre2-8-0 libsodium23 \
    libgmpxx4ldbl zlib1g libfftw3-bin libwebp7 libwebpmux3 libwebpdemux2 liborc-0.4-0t64 liblcms2-2 libpng16-16t64 libexpat1 \
    libglib2.0-0t64 libgif7 libexif12 libheif1 libheif-plugin-dav1d libx264-165 libx265-215 libsvtav1enc2 \
    libvpx12 libdav1d7 libseccomp-dev libjemalloc2 libarchive13t64 libyaml-0-2 libffi8 \
    libreadline8t64 libarchive-zip-perl tini busybox less ncdu curl

  apt-get purge -y --allow-remove-essential pkg-config e2fsprogs mount procps python3 tzdata
  apt-get autoremove -y
  rm -rf /etc/gnutls/config /var/{lib,cache,log} /usr/share/{doc,info}/* /usr/local/*
  # Fork: the ubuntu image ships pebble, an unpackaged Go service manager nothing
  # here runs, and its Go runtime carries a critical the scanner reports.
  rm -f /usr/bin/pebble
  mkdir -p /var/{lib,cache,log}/apt /var/lib/dpkg
  ln -sf /dev/null /var/log/alternatives.log

  busybox --install -s
EOS



# The base layer for building dependencies. All builds take place inside /build.
FROM base AS build-base
WORKDIR /build

RUN <<EOS
  apt-get update
  apt-get install -y --no-install-recommends ca-certificates g++ make pkg-config git
EOS



# Build Ruby. Output is in /usr/local.
FROM build-base AS build-ruby
ARG JOBS
ARG RUBY_VERSION
ARG RUBY_MAJOR_VERSION
ARG RUBY_BUILD_DEPS="rustc libssl-dev libgmp-dev libyaml-dev libffi-dev libreadline-dev zlib1g-dev"
RUN <<EOS
  apt-get install -y --no-install-recommends $RUBY_BUILD_DEPS
  curl -L "https://cache.ruby-lang.org/pub/ruby/${RUBY_MAJOR_VERSION}/ruby-${RUBY_VERSION}.tar.gz" | tar --strip-components=1 -xzvf -

  ./configure --enable-yjit --enable-shared --disable-install-doc
  make -j$JOBS install

  find /usr/local -type f -executable -exec strip --strip-unneeded {} \;
  rm -rf *

  ruby --version
EOS

# Fork: Ruby as the image ships it. Ruby's default json (2.18.0) carries a high
# with a fix; the bundle's json (Gemfile.lock) is what loads, so the default
# copy is only scanner surface. It is removed here, not in danbooru-base: a
# deletion there, on top of COPY --link layers, breaks the development stage
# ("failed to delete during apply", BuildKit 0.32). build-gems keeps the full
# build-ruby. The production layer checks what `require "json"` loads.
FROM build-ruby AS ruby
ARG RUBY_MAJOR_VERSION
RUN rm -rf /usr/local/lib/ruby/gems/$RUBY_MAJOR_VERSION.0/specifications/default/json-*.gemspec \
  /usr/local/lib/ruby/$RUBY_MAJOR_VERSION.0/json /usr/local/lib/ruby/$RUBY_MAJOR_VERSION.0/json.rb \
  /usr/local/lib/ruby/$RUBY_MAJOR_VERSION.0/*-linux/json



# Build MozJPEG. Output is in /usr/local.
# TODO: remove -DCMAKE_POLICY_VERSION_MINIMUM=3.5 once MozJPEG is updated
FROM build-base AS build-mozjpeg
ARG JOBS
ARG MOZJPEG_VERSION
ARG MOZJPEG_BUILD_DEPS="cmake nasm libpng-dev zlib1g-dev"
RUN <<EOS
  apt-get install -y --no-install-recommends $MOZJPEG_BUILD_DEPS
  # FORK CHANGE: every source archive comes from codeload, never github.com,
  # which on https also carries git clone and push; the cloud gate's builder
  # proxy allows codeload only (coordinator #1819). libvips builds from its
  # tagged source archive (meson) rather than the release tarball, which only
  # github.com's redirect reaches.
  curl -L "https://codeload.github.com/mozilla/mozjpeg/tar.gz/refs/tags/v${MOZJPEG_VERSION}" | tar --strip-components=1 -xzvf -

  cmake -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DCMAKE_INSTALL_PREFIX=/usr/local -DENABLE_STATIC=0 -DWITH_ARITH_ENC=1 -DWITH_ARITH_DEC=1 .
  make -j$JOBS install/strip

  rm -rf * /usr/local/share /usr/local/man

  cjpeg -version
EOS



# Build libvips. Output is in /usr/local.
FROM build-mozjpeg AS build-vips
ARG VIPS_VERSION
ARG VIPS_BUILD_DEPS="meson libgirepository1.0-dev libfftw3-dev libwebp-dev liborc-dev liblcms2-dev libpng-dev libexpat1-dev libglib2.0-dev libgif-dev libexif-dev libheif-dev"
RUN <<EOS
  apt-get install -y --no-install-recommends $VIPS_BUILD_DEPS
  curl -L "https://codeload.github.com/libvips/libvips/tar.gz/refs/tags/v${VIPS_VERSION}" | tar --strip-components=1 -xzvf -

  meson setup build --prefix /usr/local --buildtype release --strip -Dcplusplus=false
  meson compile -C build
  meson install -C build

  rm -rf * /usr/local/share /usr/local/man

  ldconfig
  vips --version
EOS



# Build FFmpeg. Output is in /usr/local.
FROM build-base AS build-ffmpeg
ARG JOBS
ARG FFMPEG_VERSION
ARG FFMPEG_BUILD_DEPS="nasm libx264-dev libx265-dev libsvtav1enc-dev libvpx-dev libdav1d-dev zlib1g-dev"
ARG FFMPEG_BUILD_OPTIONS="\
  --disable-ffplay --disable-network --disable-doc --disable-static --enable-shared --enable-gpl \
  --enable-libx264 --enable-libx265 --enable-libsvtav1 --enable-libvpx --enable-libdav1d --enable-zlib \
  --disable-muxers \
    --enable-muxer=mp4 --enable-muxer=webm --enable-muxer=matroska --enable-muxer=image2 --enable-muxer=null \
  --disable-demuxers \
    --enable-demuxer=mov,mp4,m4a,3gp,3g2,mj2 --enable-demuxer=matroska,webm --enable-demuxer=image2 \
    --enable-demuxer=apng --enable-demuxer=gif --enable-demuxer=concat --enable-demuxer=ogg \
  --disable-filters \
    --enable-filter=scale --enable-filter=thumbnail --enable-filter=silencedetect --enable-filter=ebur128 \
    --enable-filter=aresample --enable-filter=anull --enable-filter=null --enable-filter=copy \
    --enable-filter=pad --enable-filter=fillborders --enable-filter=showwavespic \
  --disable-encoders \
    --enable-encoder=libvpx_vp8 --enable-encoder=libvpx_vp9 --enable-encoder=libx264 --enable-encoder=libx265 --enable-encoder=libsvtav1 \
    --enable-encoder=png --enable-encoder=null --enable-encoder=wrapped_avframe --enable-encoder=pcm_s16le \
  --disable-decoders \
    --enable-decoder=vp8 --enable-decoder=vp9 --enable-decoder=h264 --enable-decoder=hevc --enable-decoder=libdav1d \
    --enable-decoder=mpeg4 --enable-decoder=mjpeg --enable-decoder=png --enable-decoder=apng --enable-decoder=gif \
    --enable-decoder=webp --enable-decoder=aac --enable-decoder=mp3 --enable-decoder=mp2 --enable-decoder=opus \
    --enable-decoder=vorbis --enable-decoder=ac3 \
  --disable-protocols \
    --enable-protocol=file \
  --disable-bsfs \
"

RUN <<EOS
  apt-get install -y --no-install-recommends $FFMPEG_BUILD_DEPS
  curl -L "https://codeload.github.com/FFmpeg/FFmpeg/tar.gz/refs/tags/n${FFMPEG_VERSION}" | tar --strip-components=1 -xzvf -

  ./configure $FFMPEG_BUILD_OPTIONS
  make -j$JOBS install

  rm -rf * /usr/local/include /usr/local/share

  ldconfig
  ffmpeg -version
  ffprobe -version
EOS



# Build ExifTool. Output is in /usr/local.
FROM build-base AS build-exiftool
ARG JOBS
ARG EXIFTOOL_VERSION
ARG EXIFTOOL_BUILD_DEPS="perl perl-modules-5.40 libarchive-zip-perl"
RUN <<EOS
  apt-get install -y --no-install-recommends $EXIFTOOL_BUILD_DEPS
  curl -L "https://codeload.github.com/exiftool/exiftool/tar.gz/refs/tags/${EXIFTOOL_VERSION}" | tar --strip-components=1 -xzvf -

  perl Makefile.PL
  make -j$JOBS install

  rm -rf * /usr/local/man /usr/local/share/**/*.pod

  exiftool -ver
  perl -e 'require Compress::Zlib'
  perl -e 'require Archive::Zip'
  perl -e 'require Digest::MD5'
EOS



# Build OpenResty. Output is in /usr/local.
#
# Fork: its bundled nginx 1.29.2 is patched with the nginx security fixes no
# OpenResty release carries. Its newest tarballs, 1.29.2.5 and 1.31.1.1 (nginx
# 1.31.1), have none of what nginx shipped in 1.30.3 to 1.30.6; 1.31.7.1 and
# later exist only on its master branch, with no tarball. One upstream commit
# per file in config/openresty-patches, applied in name order before
# ./configure; each file is headed with its commit, its URL and any backport
# note. nginx/: CVE-2026-42055, -48142, -42533 (five parts and a follow-up),
# -93479, -60005, -56434, -15176, -97629, -97205. ngx_devel_kit/: the NDK side
# of -42533, which emits the new complex-value end code so an NDK set-var after
# a value with variables gets a valid stack entry. Not patched because the code
# is not built (no --with-http_v3_module below): CVE-2026-95101 and
# CVE-2026-90439, both HTTP/3. CVE-2026-42530 is 1.31.0-1.31.1 only. The
# scanner matches nginx by the version string, so it still reports 1.29.2 for
# every one of these. Fixes with no CVE are not carried; of 1.30.4-1.30.6's
# security-relevant ones, the chunked-parser overflow is in code newer than
# 1.29.2, the complex-value bounds check reads only this image's own config,
# and the HTTP/2 proxying one needs an HTTP/2 listener, which nginx.conf has
# none of. The patch directory is in RUNTIME_FILES, so changing it rebuilds.
# A failed hunk, or a patch already present, fails the build. When an OpenResty
# release bundling nginx >= 1.30.6 (or >= 1.31.7) is past the cooldown, bump
# OPENRESTY_VERSION and its sha256, and delete config/openresty-patches, the
# COPY below, the patch loops and "patch" from the build deps.
FROM build-base AS build-openresty
ARG JOBS
ARG OPENRESTY_VERSION
ARG OPENRESTY_SHA256
ARG OPENRESTY_BUILD_DEPS="patch libssl-dev libpcre2-dev zlib1g-dev"
ARG OPENRESTY_BUILD_OPTIONS="\
 --with-threads --with-compat --with-pcre-jit --with-file-aio \
 --with-http_gunzip_module --with-http_gzip_static_module \
 --with-http_realip_module --with-http_ssl_module \
 --with-http_stub_status_module --with-http_v2_module \
"
COPY --link config/openresty-patches/ /tmp/openresty-patches/

RUN <<EOS
  apt-get install -y --no-install-recommends $OPENRESTY_BUILD_DEPS
  curl -fL -o /tmp/openresty.tar.gz "https://openresty.org/download/openresty-${OPENRESTY_VERSION}.tar.gz"
  echo "$OPENRESTY_SHA256  /tmp/openresty.tar.gz" | sha256sum -c -
  tar --strip-components=1 -xzvf /tmp/openresty.tar.gz
  rm /tmp/openresty.tar.gz

  for patch in /tmp/openresty-patches/nginx/*.patch; do
    patch -d bundle/nginx-${OPENRESTY_VERSION%.*} -p1 --forward --batch --fuzz=0 --no-backup-if-mismatch < "$patch"
  done
  for patch in /tmp/openresty-patches/ngx_devel_kit/*.patch; do
    patch -d bundle/ngx_devel_kit-* -p1 --forward --batch --fuzz=0 --no-backup-if-mismatch < "$patch"
  done

  ./configure -j$JOBS --prefix=/usr/local $OPENRESTY_BUILD_OPTIONS
  make -j$JOBS install

  find /usr/local -type f -executable -exec strip --strip-unneeded {} \;
  rm -rf * /usr/local/{site,pod,COPYRIGHT}

  openresty -version
EOS



# Install NodeJS. Output is in /usr/local.
FROM build-base AS build-node
ARG NODE_VERSION
ARG TARGETARCH
RUN <<EOS
  apt-get install -y --no-install-recommends xz-utils

  case "$TARGETARCH" in
    amd64) NODE_ARCH="x64" ;;
    arm64) NODE_ARCH="arm64" ;;
    *) echo "Unsupported architecture: $TARGETARCH" >&2; exit 1 ;;
  esac

  curl -L "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-${NODE_ARCH}.tar.xz" | tar --strip-components=1 -xJvf -

  cp -rdv ./bin /usr/local
  cp -rdv ./lib /usr/local
  find /usr/local -type f -executable -exec strip --strip-unneeded {} \;
  rm -rf ./*

  node --version
  npm --version
EOS



# Build Ruby gems. Output is in /home/danbooru/bundle.
FROM build-ruby AS build-gems
WORKDIR /danbooru

RUN apt-get install -y --no-install-recommends libpq-dev ragel

COPY --chown=danbooru:danbooru lib/dtext_rb/ lib/dtext_rb/
USER danbooru

RUN <<EOS
  cd lib/dtext_rb
  bin/install
EOS

COPY --link Gemfile Gemfile.lock ./

ARG JOBS
RUN <<EOS
  BUNDLE_FROZEN=1 bundle install --no-cache --jobs $JOBS

  cd $GEM_HOME
  find . -regextype egrep -regex '.*\.(o|a|c|h|hh|hpp|exe|java|md|po|log|out|gem|rdoc)$' -delete
  find . -regextype egrep -regex '^.*/(Change|CHANGE|NEWS|LICENSE|COPYING|LEGAL|AUTHORS|CONTRIBUTORS|THANK|README|INSTALL|NOTICE|TODO|.github).*$' -delete
  find . -type f -executable -exec strip --strip-unneeded {} \;
EOS



# Build Javascript and CSS assets. Output is in /danbooru/public/packs and /danbooru/node_modules.
FROM build-node AS build-assets
WORKDIR /danbooru

COPY --link package.json package-lock.json ./

RUN <<EOS
  mkdir -p node_modules public/packs public/packs-dev
  chown danbooru:danbooru /danbooru node_modules public/packs public/packs-dev
EOS

USER danbooru
RUN npm ci

COPY --link postcss.config.js babel.config.json ./
COPY --link config/shakapacker.yml ./config/
COPY --link config/webpack/ ./config/webpack/
COPY --link public/images ./public/images
COPY --link public/logos ./public/logos
COPY --link public/fonts ./public/fonts
COPY --link app/components/ ./app/components
COPY --link app/interfaces/ ./app/interfaces
COPY --link app/javascript/ ./app/javascript

RUN <<EOS
  RAILS_ENV=production NODE_ENV=production npx webpack --mode production -c config/webpack/webpack.config.js
  rm -f public/packs/**/*.{gz,br}
EOS



# The base layer for the production and development layers. Contains everything but the /danbooru directory.
# FORK CHANGE: the compiled assets alone, for a release (bin/chanbooru-release,
# fourier-basis docs/design/CHANBOORU_RELEASES.md). A deploy that ships code
# without rebuilding the image takes its public/packs from here with
# `--output type=local`; BuildKit's cache keys it on the asset inputs above, so
# a commit that touches no JS or CSS costs a cache hit and the serving box
# needs no node of its own.
FROM scratch AS packs
COPY --link --from=build-assets /danbooru/public/packs /

FROM $RCLONE_IMAGE AS rclone

FROM base AS danbooru-base
WORKDIR /danbooru

COPY --link --from=build-ffmpeg /usr/local /usr/local
COPY --link --from=build-exiftool /usr/local /usr/local
COPY --link --from=build-openresty /usr/local /usr/local
COPY --link --from=build-vips /usr/local /usr/local
COPY --link --from=ruby /usr/local /usr/local
COPY --link --from=build-gems $GEM_HOME $GEM_HOME
COPY --link --from=build-assets /danbooru/public/packs /danbooru/public/packs
COPY --link --from=rclone /usr/local/bin/rclone /usr/bin/rclone

# http://jemalloc.net/jemalloc.3.html#tuning
ENV LD_PRELOAD=libjemalloc.so.2
ENV MALLOC_CONF=background_thread:true,narenas:2,dirty_decay_ms:1000,muzzy_decay_ms:0,tcache:false

# https://github.com/ruby/ruby/blob/master/doc/yjit/yjit.md
ENV RUBY_YJIT_ENABLE=1

# Disable libvips warning messages
ENV VIPS_WARNING=0

# https://github.com/shopify/bootsnap#environment-variables
ENV BOOTSNAP_CACHE_DIR=/home/danbooru/bootsnap
ENV BOOTSNAP_READONLY=true

ENV DOCKER=true

RUN <<EOS
  ldconfig

  mkdir -p /images
  chown danbooru:danbooru /danbooru /images /home/danbooru public/packs $GEM_HOME
EOS

ENTRYPOINT ["tini", "-g", "--"]
CMD ["bin/rails", "server"]



# The production layer. Contains the final /danbooru directory on top of the base Danbooru layer.
FROM danbooru-base AS production

# Fork: apt cannot run in the served image -- base empties /var/lib/dpkg, so it
# has no package database -- and nothing here calls it, but its binaries carry
# ELF package notes (FDO_PACKAGING_METADATA) that the nightly scanner reads as
# an installed apt with its CVEs (CVE-2026-109518, 2026-11-18). Production only:
# the development stage below runs apt-get on top of danbooru-base.
RUN rm -rf /usr/bin/apt /usr/bin/apt-* /usr/lib/apt /usr/lib/*-linux-gnu*/libapt-*

USER danbooru

COPY --chown=danbooru:danbooru . /danbooru

RUN <<EOS
  mkdir -p public/data public/packs-dev
  ln -s packs public/packs-test
  ln -s /tmp tmp

  bundle exec bootsnap precompile --gemfile app test

  # Test that everything works
  vips --version
  ruby --version
  cjpeg -version
  ffmpeg -version
  ffprobe -version
  exiftool -ver
  openresty -version
  rclone version
  ruby -e 'require "json"; puts "json #{JSON::VERSION}"; exit Gem::Version.new(JSON::VERSION) >= Gem::Version.new("2.19.2")'
  bin/good_job --help > /dev/null
  bin/rails runner -e production 'puts "#{Danbooru.config.app_name}/#{Rails.application.config.x.git_hash}"'
EOS

ARG DOCKER_IMAGE_REVISION=""
ARG DOCKER_IMAGE_BUILD_DATE=""
ENV DOCKER_IMAGE_REVISION=$DOCKER_IMAGE_REVISION
ENV DOCKER_IMAGE_BUILD_DATE=$DOCKER_IMAGE_BUILD_DATE



# The development layer. Contains the production layer, plus enables passwordless sudo, includes nodejs and node_modules
# for building JS/CSS files, and includes tools and libraries needed for building certain Ruby gems.
FROM danbooru-base AS development

RUN <<EOS
  apt-get update
  apt-get install -y --no-install-recommends g++ make ragel git sudo gpg socat libyaml-dev libpq-dev gh

  # FORK CHANGE (operator ruling 2026-09-05): the Postgres CLIENT must match
  # the PG16 servers this stack runs -- and that upstream itself pins. Ubuntu
  # resolute ships client 18, whose structure.sql dumps open with
  # `SET transaction_timeout` (17+-only syntax), which a 16 server refuses
  # to load. Pinned HERE rather than in the base stage because the
  # development image is where migrations run and dumps get written; a base
  # -stage change would invalidate every build stage under it for a tool
  # production never uses to write (prod backups run the postgres
  # container's own 16 binaries).
  install -d /usr/share/postgresql-common/pgdg
  curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc -o /usr/share/postgresql-common/pgdg/apt.postgresql.org.asc
  echo "deb [signed-by=/usr/share/postgresql-common/pgdg/apt.postgresql.org.asc] https://apt.postgresql.org/pub/repos/apt resolute-pgdg main" > /etc/apt/sources.list.d/pgdg.list
  apt-get update
  # The base stage's slimming rm -rf /var/lib nukes the dpkg DATABASE, so the
  # client-18 files it installed are orphans no apt remove can see -- and
  # postgresql-common's pg_wrapper picks the newest /usr/lib/postgresql/*
  # present. Evict the orphaned tree directly; 16 must be the only major.
  rm -rf /usr/lib/postgresql/18
  apt-get install -y --no-install-recommends postgresql-client-16

  groupadd admin -U danbooru
  passwd -d danbooru

  touch /home/danbooru/.sudo_as_admin_successful
EOS

COPY --link --from=build-node /usr/local /usr/local
COPY --link --from=build-assets /danbooru/node_modules /node_modules
COPY --link --from=production /home/danbooru/bootsnap /home/danbooru/bootsnap
COPY --link --from=production /danbooru /danbooru

RUN chown danbooru:danbooru /danbooru /node_modules /home/danbooru /home/danbooru/bootsnap /home/danbooru/.sudo_as_admin_successful

ARG DOCKER_IMAGE_REVISION=""
ARG DOCKER_IMAGE_BUILD_DATE=""
ENV DOCKER_IMAGE_REVISION=$DOCKER_IMAGE_REVISION
ENV DOCKER_IMAGE_BUILD_DATE=$DOCKER_IMAGE_BUILD_DATE

ARG RUBY_VERSION
ARG RUBY_MAJOR_VERSION
ARG MOZJPEG_VERSION
ARG VIPS_VERSION
ARG FFMPEG_VERSION
ARG EXIFTOOL_VERSION
ARG OPENRESTY_VERSION
ARG NODE_VERSION
ARG UBUNTU_VERSION

ENV RUBY_VERSION=$RUBY_VERSION
ENV RUBY_MAJOR_VERSION=$RUBY_MAJOR_VERSION
ENV MOZJPEG_VERSION=$MOZJPEG_VERSION
ENV VIPS_VERSION=$VIPS_VERSION
ENV FFMPEG_VERSION=$FFMPEG_VERSION
ENV EXIFTOOL_VERSION=$EXIFTOOL_VERSION
ENV OPENRESTY_VERSION=$OPENRESTY_VERSION
ENV NODE_VERSION=$NODE_VERSION
ENV UBUNTU_VERSION=$UBUNTU_VERSION

USER danbooru
