# frozen_string_literal: true

# A StorageManager that stores file on remote filesystem using rclone. Rclone
# can store files on most cloud storage systems. Requires the `rclone` binary to
# be installed and configured.
#
# @see https://rclone.org/
class StorageManager::Rclone < StorageManager
  class Error < StandardError; end
  attr_reader :remote, :bucket, :rclone_path, :rclone_options, :base_dir

  def initialize(remote:, bucket:, base_dir: nil, rclone_path: "rclone", rclone_options: {}, **options)
    @remote = remote
    @bucket = bucket
    @base_dir = base_dir.to_s
    @rclone_path = rclone_path
    @rclone_options = rclone_options
    super(**options)
  end

  def store(file, path)
    rclone "copyto", file.path, key(path)
  end

  # Fork: `deletefile`, not upstream's `delete`. `rclone delete <file>` lists
  # the file's whole parent first, and on R2 the parent of an original is
  # media/, millions of objects: one delete ran past 6.5 minutes (measured
  # 2026-12-07). `deletefile` asks for the one object. It exits 4 when there
  # is no such object, which is done, as StorageManager::Local's rm_f.
  def delete(path)
    return if system(rclone_path, *rclone_options, "deletefile", key(path))
    raise Error, "rclone deletefile #{key(path)}: #{$?}" unless $?.exitstatus == 4
  end

  # Returns the Tempfile itself, reopened on what rclone wrote (rclone replaces
  # the file, so the handle opened before the copy reads nothing). Returning
  # the bare File from `reopen` dropped the Tempfile, and its finalizer closed
  # the file at the next garbage collection while the caller still read it.
  def open(path)
    file = Danbooru::Tempfile.new(binmode: true)
    rclone "copyto", key(path), file.path
    file.reopen(file.path, "rb")
    file
  end

  def rclone(*args)
    success = system(rclone_path, *rclone_options, *args)
    raise Error, "rclone #{args.join(" ")}: #{$?}" if !success
  end

  def key(path)
    ":#{remote}:#{bucket}#{full_path(path)}"
  end

  def full_path(path)
    File.join(base_dir, path)
  end
end
