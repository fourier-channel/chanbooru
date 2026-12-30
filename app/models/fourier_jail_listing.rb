# frozen_string_literal: true

# THE JAIL LIST: fourier-sampling's jailed images, by md5, kept by the booru
# so the booru jails a matching post ITSELF, where the post lands -- when it
# is created (Post#jail_on_jail_list), when its generation record names a
# listed original (FourierGenerationMetadata), and when the list arrives
# (FourierJailController, jail_list) -- instead of the jail panel spotting it
# afterwards. Until this, a picture jailed in sampling and posted again under
# a new post was live until the panel's reconciler next looked.
#
# An md5 here is either kind sampling holds: the bytes the booru stores
# (posts.md5) or the original the tunnel was handed (a generation record's
# raw_md5). A post matches a listed md5 by its own md5 always, and by the
# other md5 of the same upload only through a generation record a pipeline
# account filed (FourierGenerationMetadata#filed_by, TagBanishment.pipeline?):
# a record any builder filed could otherwise tie a listed md5 to a post of
# their choosing and jail it.
#
# The list is the jail panel's to send, and nobody reads it back: GET
# answers its count and digest only (#state), so the sender can tell whether
# its copy and the booru's agree without the md5s leaving the booru. A full
# list may only grow: an entry leaves by a remove, or by the release that
# says its post may stand (#forget!), never by being left out of a send.
#
# What a list jailing never touches (Post#jail_by_list!): a post already
# deleted, a legal hold, and a post the jail released before -- a release is
# the panel's word that the post may stand, and the list does not overrule it.
class FourierJailListing < ApplicationRecord
  MD5 = /\A[0-9a-f]{32}\z/
  # The most md5s one full list may carry. Sampling's list was 75,461 on
  # 2026-12-30, about 2.6 MB as JSON; this is room for a dozenfold and still
  # refuses a body that is not a jail list, well inside the 100 MB a request
  # may carry.
  MAX_LIST = 1_000_000

  # A list that does not check out. `details` go into the 422 beside the
  # reason, for the sender to act on without parsing the text.
  class Invalid < StandardError
    attr_reader :details

    def initialize(message, **details)
      super(message)
      @details = details
    end
  end

  validates :md5, format: { with: MD5 }, uniqueness: true

  # The digest of a list: sha256 of its md5s, sorted, joined by "\n".
  def self.digest(md5s)
    Digest::SHA256.hexdigest(md5s.sort.join("\n"))
  end

  # What GET ?jail_list=1 answers.
  def self.state
    md5s = pluck(:md5)
    { count: md5s.size, digest: digest(md5s) }
  end

  # The whole list, added to the one held, then every live post it lists
  # jailed. Raises Invalid, having written nothing, for a list that does not
  # check out against its own count and digest, or that lacks an md5 the
  # booru holds (a full list may only grow).
  def self.replace!(md5s, count:, digest:)
    md5s = full_list!(md5s, count, digest)

    transaction do
      lock_list!
      missing = (pluck(:md5) - md5s).size
      raise Invalid.new("the list lacks #{missing} md5s the booru holds: nothing was written; a full list may only grow -- take an entry off with remove, or by a release", missing: missing) if missing > 0

      add_md5s!(md5s)
    end
    state.merge(jailed: jail_listed!)
  end

  # What a full list would do, writing nothing: how many md5s it adds and
  # how many held ones it lacks (a send that lacks any is refused), and how
  # many posts it matches, by what would become of each.
  def self.preview(md5s, count:, digest:)
    md5s = full_list!(md5s, count, digest)
    held = pluck(:md5)
    outcomes = matching_posts(md5s).map do |post|
      if post.legal_hold? then :legal_hold
      elsif post.is_deleted? then :already_deleted
      elsif post.released_from_jail? then :released
      else :would_jail
      end
    end.tally
    {
      count: md5s.size, digest: digest(md5s), adds: (md5s - held).size, missing: (held - md5s).size,
      would_jail: 0, already_deleted: 0, legal_hold: 0, released: 0, **outcomes,
    }
  end

  # Adds and removes, then every live post an add lists jailed. Raises
  # Invalid, having written nothing, for a malformed change.
  def self.change!(add, remove)
    add = checked!(add, "add")
    remove = checked!(remove, "remove")
    raise Invalid, "nothing to change: send add, remove, or both, each a list of md5s" if add.empty? && remove.empty?
    both = add & remove
    raise Invalid, "#{both.first} is both added and removed: send each md5 in one of the two" if both.any?

    transaction do
      lock_list!
      where(md5: remove).delete_all if remove.any?
      add_md5s!(add) if add.any?
    end
    state.merge(jailed: add.any? ? jail_listed!(add) : 0)
  end

  # Whether a post with this md5 is listed: by its own md5, or by the other
  # md5 of the same upload on a generation record a pipeline account filed.
  def self.lists?(md5)
    exists?(md5: md5) || exists?(md5: vouched_records(FourierGenerationMetadata.where(md5: md5).or(FourierGenerationMetadata.where(raw_md5: md5))).flat_map { |record| [record.md5, record.raw_md5] }.compact)
  end

  # Takes a released post off the list: the panel's release is its word that
  # the post may stand. It leaves by its own md5, the md5 the panel asked to
  # release, and the other md5 of its upload on a generation record a
  # pipeline account filed -- the md5s it is listed by (#lists?). A record
  # any builder filed takes nothing off: it could otherwise tie a jailed
  # post to any listed md5, and one release would unlist that md5 too.
  def self.forget!(post, asked_md5)
    records = FourierGenerationMetadata.where(md5: post.md5).or(FourierGenerationMetadata.where(raw_md5: post.md5))
    vouched = vouched_records(records).flat_map { |record| [record.md5, record.raw_md5] }
    where(md5: [post.md5, asked_md5, *vouched].compact.uniq).delete_all
  end

  # Jails every live post the list (or these listed md5s) names, each under
  # its own lock, and answers how many it jailed. Each jailing commits on its
  # own, so one that raises leaves those before it standing and the list in
  # place: the next send jails the rest.
  #
  # The posts are found by id first, with no order or limit: in ordered,
  # limited batches the planner walks every post by id instead of looking
  # up each listed md5, and a first send of the full list took 23.7 s in one
  # statement on a copy of the booru.
  def self.jail_listed!(md5s = nil)
    Post.where(id: matching_posts(md5s).where(is_deleted: false).ids).find_each.count { |post| post.with_lock { post.jail_by_list! } }
  end

  # The posts the list (or these md5s, whether held or not) names: by their
  # own md5, or through a generation record a pipeline account filed.
  def self.matching_posts(md5s = nil)
    listed = md5s.nil? ? select(:md5).to_sql : sanitize_sql(["SELECT unnest(ARRAY[?]::varchar[])", md5s])
    records = FourierGenerationMetadata.where("md5 IN (#{listed}) OR raw_md5 IN (#{listed})")
    through = vouched_records(records).flat_map { |record| [record.md5, record.raw_md5] }.compact
    # One IN, never two joined by OR: an OR keeps the planner from looking
    # each md5 up by the md5 index.
    names = through.empty? ? listed : "#{listed} UNION ALL #{sanitize_sql(["SELECT unnest(ARRAY[?]::varchar[])", through])}"
    Post.where("posts.md5 IN (#{names})")
  end

  # The generation records among these that a pipeline account filed.
  def self.vouched_records(records)
    records.where.not(filed_by_id: nil).includes(:filed_by).select { |record| TagBanishment.pipeline?(record.filed_by) }
  end
  private_class_method :vouched_records

  # A full list as sent, checked against its own count and digest.
  def self.full_list!(md5s, count, digest)
    md5s = checked!(md5s, "md5s")
    raise Invalid, "the list is empty: send at least one md5, or remove entries one by one with add/remove" if md5s.empty?
    raise Invalid, "the list has #{md5s.size} md5s, over the most one list may carry (#{MAX_LIST})" if md5s.size > MAX_LIST
    raise Invalid, "count is #{count.inspect} but the list has #{md5s.size} md5s: nothing was written; send the count of the list sent" unless count.to_s == md5s.size.to_s
    raise Invalid, "digest is #{digest.to_s.first(64).inspect} but the list's is #{digest(md5s)}: nothing was written; the digest is sha256 of the sorted md5s joined by a newline" unless digest.to_s == digest(md5s)

    md5s
  end
  private_class_method :full_list!

  # One writer at a time, so a full send's "lacks none" holds until it
  # commits. Readers are not blocked.
  def self.lock_list!
    connection.execute("LOCK TABLE #{quoted_table_name} IN EXCLUSIVE MODE")
  end
  private_class_method :lock_list!

  def self.add_md5s!(md5s)
    now = Time.current
    insert_all(md5s.map { |md5| { md5: md5, created_at: now, updated_at: now } }, unique_by: :md5) # rubocop:disable Rails/SkipsModelValidations -- every md5 was checked above, under the lock
  end
  private_class_method :add_md5s!

  # A list as sent: md5s, each lowercase 32 hex and listed once. Raises
  # Invalid naming the first entry that is not.
  def self.checked!(md5s, name)
    return [] if md5s.nil?
    raise Invalid, "#{name} must be a list of md5s" unless md5s.is_a?(Array)

    bad = md5s.find { |md5| !md5.is_a?(String) || !md5.match?(MD5) }
    raise Invalid, "#{name} has #{bad.to_s.first(64).inspect}, not an md5: each must be 32 lowercase hex characters; nothing was written" if bad
    twice = md5s.tally.find { |_, n| n > 1 }&.first
    raise Invalid, "#{name} lists #{twice} twice: send each md5 once; nothing was written" if twice

    md5s
  end
  private_class_method :checked!
end
