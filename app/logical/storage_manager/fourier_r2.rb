# frozen_string_literal: true

# The deployed booru's store: R2, through rclone (operator ruling 2026-08-11:
# the booru holds no media; R2 receives, holds and serves it). Tracked code
# since coordinator #2009; it lived in the untracked local config before, out
# of every gate's reach. The bucket's NAME is the deployment's, read from
# R2_BUCKET by Danbooru::Configuration#storage_manager, never written here.
#
# Rclone rather than Null. Null makes `store` a no-op, which silently
# discards the bytes of anything not already in R2 -- an upload here would
# get a post, no file, and a permanent 404. Null also makes `open` a no-op,
# which breaks IQDB indexing, `regenerate!` and the media controller; rclone
# reads back, so all three keep working.
#
# Keys are mapped onto fourier-sampling's layout so the bucket holds ONE
# scheme rather than two writers with two conventions:
#
#   /original/f2/b6/<md5>.png      -> media/<md5>.png
#   /180x180/f2/b6/<md5>.jpg       -> variants/<md5>/180x180.jpg
#   /720x720/f2/b6/<md5>.webp      -> variants/<md5>/720x720.webp
#   /sample/f2/b6/sample-<md5>.jpg -> variants/<md5>/sample.jpg
#
# The extension is carried through rather than fixed: convert_file renders
# 720x720 as webp and the rest as jpeg, and fourier-sampling matches that, so
# whichever side writes first, the other finds the object it expects. An
# UNRECOGNISED path falls through to rclone's plain layout rather than being
# force-mapped: a silent misroute is worse than an obvious one.
#
# The backend is configured by RCLONE_S3_* in the service's environment -- the
# backend-type form, NOT RCLONE_CONFIG_<NAME>_*: `key` emits `:s3:`, and the
# named-remote form fails with "didn't find backend called ...".
class StorageManager::FourierR2 < StorageManager::Rclone
  # --config /dev/null: the backend is configured entirely by the environment,
  # so there is no config file to read. Without it every rclone call logged
  # "Config file ... not found - using defaults": about 8,000 lines an hour
  # (measured 2026-11-03).
  #
  # --s3-no-check-bucket: R2 tokens cannot create or probe a bucket. Without
  # it every `store` is "AccessDenied ... 403" -- reads succeed and writes
  # fail, so it would look healthy until the first upload.
  #
  # --s3-no-head: after a PUT, rclone HEADs the object BY VERSION, which R2
  # answers 501 (measured 2026-10-09). The write was always fine; integrity
  # rests on the PUT's Content-MD5, which R2 checks and refuses on mismatch.
  OPTIONS = ["--config", "/dev/null", "--s3-no-check-bucket", "--s3-no-head"].freeze

  def initialize(bucket:, base_url:)
    super(remote: "s3", bucket: bucket, rclone_options: OPTIONS, base_url: base_url)
  end

  # Pass the door's own URLs through untouched. The base_url join is for files
  # this store serves; the door's are served by the gate or the homeserver, and
  # joining a base onto them made a URL with the booru's /data/ in front of the
  # homeserver's -- wrong in a way an <img> reports only as a broken image.
  def file_url(path)
    gate = Danbooru.config.fourier_gate_path
    return path if (gate.present? && path.to_s.start_with?("#{gate}/")) || path.to_s.start_with?("http://", "https://")

    super
  end

  # Never re-upload an object that is content-addressed. media/<md5>.<ext> is
  # keyed by the digest of its own bytes, so an object already there IS those
  # bytes. The booru was re-uploading every original it had just fetched from
  # that key (measured 2026-08-12), about 1.6MB per image. --ignore-existing
  # rather than a separate existence check, so it costs no round trip. media/
  # ONLY: a variant key is md5 plus a variant name, not a digest of its
  # contents, so re-rendering one must still overwrite it.
  def store(file, path)
    if fourier_key(path)&.start_with?("media/")
      rclone "copyto", "--ignore-existing", file.path, key(path)
    else
      super
    end
  end

  def key(path)
    mapped = fourier_key(path)
    return super if mapped.nil?

    ":#{remote}:#{bucket}/#{mapped}"
  end

  # nil when the path is not one this store recognises, so `key` falls back.
  def fourier_key(path)
    p = path.to_s
    if (m = %r{\A/original/\w{2}/\w{2}/(?<md5>[0-9a-f]{32})(?<ext>\.\w+)\z}.match(p))
      "media/#{m[:md5]}#{m[:ext]}"
    elsif (m = %r{\A/sample/\w{2}/\w{2}/sample-(?<md5>[0-9a-f]{32})(?<ext>\.\w+)\z}.match(p))
      "variants/#{m[:md5]}/sample#{m[:ext]}"
    elsif (m = %r{\A/(?<type>180x180|360x360|720x720)/\w{2}/\w{2}/(?<md5>[0-9a-f]{32})(?<ext>\.\w+)\z}.match(p))
      "variants/#{m[:md5]}/#{m[:type]}#{m[:ext]}"
    end
  end
end
