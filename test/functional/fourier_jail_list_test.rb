require "test_helper"

# THE JAIL LIST: fourier-sampling's list of jailed images, by md5, held by
# the booru so the booru jails a matching post itself -- when it is saved
# new, with a new md5 or undeleted, when a pipeline account's generation
# record ties it to a listed original, and when the list is sent -- instead
# of the jail panel spotting it afterwards (FourierJailListing).
#
# Sent on the jail panel's own door, POST /fourier_jail/release, as the jail
# account alone: the whole list with its count and digest (or a preview of
# it), or adds and removes. GET ?jail_list=1 answers the count and digest,
# never the md5s.
class FourierJailListTest < ActionDispatch::IntegrationTest
  include TagQuarantineTestHelper

  JAIL_TAG = "troll_jail"
  REASON = "troll jail: jail list"
  CREATOR = "@alice:41chan.net"

  setup do
    banish_tags!("gore")
    @bot = create(:approver_user, name: "sample")
    @member = create(:user)
  end

  def real_md5
    SecureRandom.hex(16)
  end

  def digest(md5s)
    Digest::SHA256.hexdigest(md5s.sort.join("\n"))
  end

  def send_full(md5s, caller: @bot, count: md5s.size, digest: digest(md5s), preview: nil)
    list = { md5s: md5s, count: count, digest: digest, preview: preview }.compact
    post_auth fourier_jail_release_path(format: :json), caller, as: :json, params: { jail_list: list }
  end

  def send_changes(add: [], remove: [], caller: @bot)
    post_auth fourier_jail_release_path(format: :json), caller, as: :json, params: { jail_list: { add: add, remove: remove }}
  end

  # A generation record written the way the pipeline writes one, through
  # its own route, by `writer`.
  def file_record(md5, raw_md5, writer)
    post_auth "/fourier/generation_metadata.json", writer, as: :json, params: {
      md5: md5, raw_md5: raw_md5, source: "matrix", poster: CREATOR, fields: { "png:parameters" => "made-up text" },
    }
  end

  def live_post(md5 = real_md5)
    as(@member) { create(:post, uploader: @member, md5: md5, tag_string: "landscape") }
  end

  def assert_jailed_by_list(post)
    post.reload
    assert post.is_deleted?, "post ##{post.id} should be deleted"
    assert post.has_tag?(JAIL_TAG), "post ##{post.id} should carry #{JAIL_TAG}; tags: #{post.tag_string}"
    assert_equal REASON, post.flags.succeeded.order(:id).last&.reason
    assert ModAction.where(category: :post_jail, subject: post, creator: User.system).exists?(["description LIKE ?", "%#{REASON}"])
  end

  def assert_live(post)
    post.reload
    assert_not post.is_deleted?, "post ##{post.id} should be live"
    assert_not post.has_tag?(JAIL_TAG)
  end

  # Jailed and released by the panel, the way the panel releases one.
  def released_post
    post = as_the_jail { create(:post, uploader: @bot, md5: real_md5, tag_string: "landscape #{JAIL_TAG}") }
    as(@bot) { post.delete!("troll jail: shock", user: @bot) }
    post_auth fourier_jail_release_path(format: :json), @bot, params: { md5: post.md5 }
    assert_equal true, response.parsed_body["released"]
    post.reload
  end

  # A post deleted as a legal hold, then put back live by hand: a list
  # jailing must leave it alone all the same.
  def legal_hold_post
    hold = as_the_jail { create(:post, uploader: @bot, md5: real_md5, tag_string: "landscape #{JAIL_TAG}") }
    as(@bot) { hold.delete!(Post::LEGAL_HOLD_REASON, user: @bot) }
    hold.update_columns(is_deleted: false) # rubocop:disable Rails/SkipsModelValidations -- a hand put-back, past the jail's own refusal
    hold
  end

  def deleted_post
    post = live_post
    as(create(:moderator_user)) { post.delete!("off topic", user: CurrentUser.user) }
    post
  end

  # Deleted by the jail panel, as the panel jails one.
  def jailed_post
    post = as_the_jail { create(:post, uploader: @bot, md5: real_md5, tag_string: "landscape #{JAIL_TAG}") }
    as(@bot) { post.delete!("troll jail: shock", user: @bot) }
    post
  end

  # Deleted by the jail panel as a legal hold, and left deleted.
  def held_post
    hold = as_the_jail { create(:post, uploader: @bot, md5: real_md5, tag_string: "landscape #{JAIL_TAG}") }
    as(@bot) { hold.delete!(Post::LEGAL_HOLD_REASON, user: @bot) }
    hold
  end

  # The record tying one upload's two md5s together.
  def link(md5, raw_md5)
    FourierGenerationMetadata.create!(md5: md5, raw_md5: raw_md5, source: "matrix", fields: { "png:parameters" => "made-up text" })
  end

  def release(md5)
    post_auth fourier_jail_release_path(format: :json), @bot, params: { md5: md5 }
    response.parsed_body
  end

  context "the full list" do
    should "be stored and answer its count and digest" do
      md5s = [real_md5, real_md5, real_md5]
      send_full(md5s)

      assert_response :success
      assert_equal 3, response.parsed_body["count"]
      assert_equal digest(md5s), response.parsed_body["digest"]
      assert_equal md5s.sort, FourierJailListing.order(:md5).pluck(:md5)
    end

    should "add the md5s a larger list carries to the list held" do
      held = [real_md5, real_md5]
      send_full(held)
      grown = [*held, real_md5]
      send_full(grown)

      assert_response :success
      assert_equal 3, response.parsed_body["count"]
      assert_equal grown.sort, FourierJailListing.order(:md5).pluck(:md5)
    end

    should "be refused, writing nothing, when it lacks an md5 the booru holds" do
      held = [real_md5, real_md5]
      send_full(held)
      post = live_post
      send_full([held.first, post.md5])

      assert_response 422
      assert_equal 1, response.parsed_body["missing"]
      assert_match(/lacks 1 md5s/, response.parsed_body["reason"])
      assert_equal held.sort, FourierJailListing.order(:md5).pluck(:md5)
      assert_live(post)
    end

    should "jail the live posts it lists, by the post's md5 or a pipeline record's" do
      direct = live_post
      raw = real_md5
      stripped = live_post
      FourierGenerationMetadata.create!(md5: stripped.md5, raw_md5: raw, source: "matrix", fields: {}, filed_by: @bot)
      before_strip = live_post
      listed_stripped = real_md5
      FourierGenerationMetadata.create!(md5: listed_stripped, raw_md5: before_strip.md5, source: "matrix", fields: {}, filed_by: @bot)
      unlisted = live_post

      send_full([direct.md5, raw, listed_stripped])

      assert_response :success
      assert_equal 3, response.parsed_body["jailed"]
      [direct, stripped, before_strip].each { |post| assert_jailed_by_list(post) }
      assert_live(unlisted)
    end

    should "not follow a record no pipeline account filed" do
      builder = create(:builder_user)
      by_builder = live_post
      by_admin = live_post
      by_nobody = live_post
      raws = [real_md5, real_md5, real_md5]
      FourierGenerationMetadata.create!(md5: by_builder.md5, raw_md5: raws[0], source: "matrix", fields: {}, filed_by: builder)
      FourierGenerationMetadata.create!(md5: by_admin.md5, raw_md5: raws[1], source: "matrix", fields: {}, filed_by: create(:admin_user))
      FourierGenerationMetadata.create!(md5: by_nobody.md5, raw_md5: raws[2], source: "matrix", fields: {})

      send_full(raws)

      assert_response :success
      assert_equal 0, response.parsed_body["jailed"]
      [by_builder, by_admin, by_nobody].each { |post| assert_live(post) }
    end

    should "not jail a post released before, a legal hold, or a post already deleted" do
      released = released_post
      hold = legal_hold_post
      deleted = deleted_post

      send_full([released.md5, hold.md5, deleted.md5])

      assert_response :success
      assert_equal 0, response.parsed_body["jailed"]
      assert_live(released)
      assert_not hold.reload.is_deleted?
      assert_equal "off topic", deleted.reload.flags.succeeded.order(:id).last&.reason
      assert_not deleted.has_tag?(JAIL_TAG)
    end

    should "be refused, writing nothing, when the count does not match" do
      send_full([real_md5])
      kept = FourierJailListing.pluck(:md5)
      md5s = [*kept, real_md5]
      send_full(md5s, count: 3)

      assert_response 422
      assert_match(/count/, response.parsed_body["reason"])
      assert_equal kept, FourierJailListing.pluck(:md5)
    end

    should "be refused, writing nothing, when the digest does not match" do
      post = live_post
      send_full([post.md5], digest: digest([real_md5]))

      assert_response 422
      assert_match(/digest/, response.parsed_body["reason"])
      assert_equal 0, FourierJailListing.count
      assert_live(post)
    end

    should "be refused when it is empty" do
      send_full([])

      assert_response 422
      assert_match(/empty/, response.parsed_body["reason"])
    end

    should "be refused, naming the entry, for a malformed or repeated md5" do
      good = real_md5
      send_full([good, "NOT-AN-MD5"])
      assert_response 422
      assert_match(/NOT-AN-MD5/, response.parsed_body["reason"])

      send_full([good, good.upcase])
      assert_response 422
      assert_match(/#{good.upcase}/, response.parsed_body["reason"])

      send_full([good, good])
      assert_response 422
      assert_match(/#{good}/, response.parsed_body["reason"])
      assert_equal 0, FourierJailListing.count
    end

    should "be refused for every account but the jail panel's" do
      send_full([real_md5], caller: create(:admin_user))

      assert_response 403
      assert_equal 0, FourierJailListing.count
    end

    # Sampling's list measured 75,461 md5s on 2026-12-30. Made-up md5s, the
    # real count, through the real route: sent, then sent again unchanged
    # (what a resend does), then refused for one missing entry.
    should "look up the listed posts by md5, with no order or limit on the lookup" do
      md5s = Array.new(3) { real_md5 }
      post = live_post(md5s[1])
      raw = real_md5
      file_record(post.md5, raw, @bot)

      lookups = []
      gauge = ActiveSupport::Notifications.subscribe("sql.active_record") do |event|
        sql = event.payload[:sql].to_s
        lookups << sql if sql.include?('FROM "posts"') && sql.include?("fourier_jail_listings")
      end
      send_full(md5s)
      ActiveSupport::Notifications.unsubscribe(gauge)
      assert_response :success
      assert_equal 1, response.parsed_body["jailed"]

      # Ordered and limited (find_each), or two INs joined by OR, the
      # planner walks every post by id instead of looking up each listed md5:
      # 23.7 s for a first send at 75,461 md5s on a copy of the booru.
      assert_equal 1, lookups.size, lookups.join("\n")
      assert_no_match(/\bLIMIT\b|\bORDER BY\b|\bOR\b/, lookups.first)
    end

    should "take a list of the real size in one request" do
      md5s = Array.new(75_461) { real_md5 }
      post = live_post(md5s[40_000])

      # The jail account's level gives it a per-statement timeout in
      # production, so the longest single statement is the number to watch,
      # not the request's total. This copy holds a few posts; production's
      # statements over its posts take longer.
      longest = 0.0
      gauge = ActiveSupport::Notifications.subscribe("sql.active_record") { |event| longest = [longest, event.duration / 1000].max }
      took = Benchmark.realtime { send_full(md5s) }
      ActiveSupport::Notifications.unsubscribe(gauge)
      assert_response :success
      assert_equal 75_461, response.parsed_body["count"]
      assert_equal digest(md5s), response.parsed_body["digest"]
      assert_equal 1, response.parsed_body["jailed"]
      assert_jailed_by_list(post)

      again = Benchmark.realtime { send_full(md5s) }
      assert_response :success
      assert_equal 0, response.parsed_body["jailed"]

      short = md5s.drop(1)
      refused = Benchmark.realtime { send_full(short) }
      assert_response 422
      assert_equal 1, response.parsed_body["missing"]
      assert_equal 75_461, FourierJailListing.count

      puts format("\njail list, 75,461 made-up md5s: first send %.2f s (longest statement %.2f s), resend %.2f s, short list refused %.2f s", took, longest, again, refused)
    end
  end

  context "a preview of the full list" do
    should "answer what the send would do, writing nothing" do
      held = [real_md5, real_md5]
      send_full(held)
      live = live_post
      released = released_post
      hold = legal_hold_post
      deleted = deleted_post
      sent = [held.first, live.md5, released.md5, hold.md5, deleted.md5, real_md5]

      send_full(sent, preview: true)

      assert_response :success
      assert_equal({
        "count" => 6, "digest" => digest(sent), "adds" => 5, "missing" => 1,
        "would_jail" => 1, "already_deleted" => 1, "legal_hold" => 1, "released" => 1,
      }, response.parsed_body)
      assert_equal held.sort, FourierJailListing.order(:md5).pluck(:md5)
      assert_live(live)
    end

    should "be refused for a list that does not check out, and for a change" do
      send_full([real_md5], digest: "x", preview: true)
      assert_response 422
      assert_match(/digest/, response.parsed_body["reason"])

      post_auth fourier_jail_release_path(format: :json), @bot, as: :json, params: { jail_list: { add: [real_md5], preview: true }}
      assert_response 422
      assert_match(/preview is for a whole list/, response.parsed_body["reason"])
      assert_equal 0, FourierJailListing.count
    end
  end

  context "adds and removes" do
    should "change the list and answer the new count and digest" do
      a, b, c = real_md5, real_md5, real_md5
      send_full([a, b])
      send_changes(add: [c], remove: [a])

      assert_response :success
      assert_equal [b, c].sort, FourierJailListing.order(:md5).pluck(:md5)
      assert_equal 2, response.parsed_body["count"]
      assert_equal digest([b, c]), response.parsed_body["digest"]
    end

    should "jail the live posts an add lists" do
      post = live_post
      send_changes(add: [post.md5])

      assert_response :success
      assert_equal 1, response.parsed_body["jailed"]
      assert_jailed_by_list(post)
    end

    should "be refused, writing nothing, for a malformed md5 or one both added and removed" do
      good = real_md5
      send_changes(add: [good, "zz"])
      assert_response 422
      assert_match(/zz/, response.parsed_body["reason"])

      send_changes(add: [good], remove: [good])
      assert_response 422
      assert_match(/#{good}/, response.parsed_body["reason"])
      assert_equal 0, FourierJailListing.count
    end

    should "be refused when it changes nothing, or mixes in a full list" do
      send_changes
      assert_response 422

      post_auth fourier_jail_release_path(format: :json), @bot, as: :json, params: { jail_list: { md5s: [real_md5], count: 1, digest: "x", add: [real_md5] }}
      assert_response 422
      assert_equal 0, FourierJailListing.count
    end
  end

  context "reading the list" do
    should "answer the count and digest, never the md5s" do
      md5s = [real_md5, real_md5]
      send_full(md5s)

      get_auth fourier_jail_release_path(format: :json), @bot, params: { jail_list: 1 }

      assert_response :success
      assert_equal({ "count" => 2, "digest" => digest(md5s) }, response.parsed_body)
    end

    should "be refused for every account but the jail panel's" do
      get_auth fourier_jail_release_path(format: :json), create(:admin_user), params: { jail_list: 1 }

      assert_response 403
    end
  end

  context "a post saved with a listed md5" do
    should "be jailed in the same save when it is created" do
      md5 = real_md5
      send_changes(add: [md5])

      post = live_post(md5)

      assert_jailed_by_list(post)
    end

    should "be jailed when it comes through the upload route" do
      md5 = real_md5
      send_changes(add: [md5])
      upload = build(:upload, uploader: @member, media_asset_count: 1, status: "completed")
      asset = create(:upload_media_asset, upload: upload, media_asset: build(:media_asset, md5: md5))
      RateLimit.delete_all

      post_auth posts_path(format: :json), @member, params: { upload_media_asset_id: asset.id, post: { rating: "q", source: asset.canonical_url, tag_string: "landscape" }}

      post = Post.find_by!(md5: md5)
      assert_jailed_by_list(post)
    end

    should "be jailed when a replacement gives it a listed md5" do
      post = live_post
      replacement = "test/files/jpg/test.jpg"
      send_changes(add: [Digest::MD5.file(replacement).hexdigest])
      assert_live(post)

      post_auth post_replacements_path, create(:moderator_user), params: {
        post_id: post.id, post_replacement: { replacement_file: Rack::Test::UploadedFile.new(replacement), tags: "" },
      }

      assert_equal Digest::MD5.file(replacement).hexdigest, post.reload.md5
      assert_jailed_by_list(post)
    end

    should "be jailed when an approval undeletes it" do
      post = deleted_post
      send_changes(add: [post.md5])
      assert_equal 0, response.parsed_body["jailed"]

      post_auth post_approvals_path(post_id: post.id, format: :js), create(:approver_user)

      assert_jailed_by_list(post)
    end

    should "be jailed when it was posted before stripping and the stripped md5 is listed" do
      stripped = real_md5
      raw = real_md5
      FourierGenerationMetadata.create!(md5: stripped, raw_md5: raw, source: "matrix", fields: {}, filed_by: @bot)
      send_changes(add: [stripped])

      post = live_post(raw)

      assert_jailed_by_list(post)
    end

    should "stay live when only a record no pipeline account filed ties it to a listed md5" do
      stripped = real_md5
      raw = real_md5
      FourierGenerationMetadata.create!(md5: stripped, raw_md5: raw, source: "matrix", fields: {}, filed_by: create(:builder_user))
      send_changes(add: [stripped])

      assert_live(live_post(raw))
    end

    should "stay live when nothing lists it" do
      send_changes(add: [real_md5])

      assert_live(live_post)
    end
  end

  # The record route is where the original's md5 reaches the booru, often
  # after the post: the filer of the record decides whether the list may
  # follow it from one md5 of the upload to the other.
  context "a generation record naming a listed original" do
    setup do
      @tunnel = create(:builder_user, name: "tunnel")
      @builder = create(:builder_user)
      @raw = real_md5
      @stripped = live_post
      send_changes(add: [@raw])
    end

    should "jail the post when the pipeline files it" do
      file_record(@stripped.md5, @raw, @tunnel)

      assert_response :success
      assert_equal @tunnel, FourierGenerationMetadata.find_by!(md5: @stripped.md5).filed_by
      assert_jailed_by_list(@stripped)
    end

    should "jail the post when the pipeline writes a record a builder filed first" do
      file_record(@stripped.md5, @raw, @builder)
      assert_response :success
      assert_equal @builder, FourierGenerationMetadata.find_by!(md5: @stripped.md5).filed_by
      assert_live(@stripped)

      file_record(@stripped.md5, @raw, @tunnel)

      assert_response :success
      assert_equal @tunnel, FourierGenerationMetadata.find_by!(md5: @stripped.md5).filed_by
      assert_jailed_by_list(@stripped)
    end

    should "keep the pipeline as the filer when a builder writes after it" do
      file_record(@stripped.md5, @raw, @tunnel)
      file_record(@stripped.md5, @raw, @builder)

      assert_response :success
      assert_equal @tunnel, FourierGenerationMetadata.find_by!(md5: @stripped.md5).filed_by
    end

    should "leave the post live when a builder alone files it" do
      file_record(@stripped.md5, @raw, @builder)

      assert_response :success
      assert_live(@stripped)
    end

    should "leave the post live when an admin alone files it" do
      file_record(@stripped.md5, @raw, create(:admin_user))

      assert_response :success
      assert_live(@stripped)
    end

    should "leave the post live for a record with no filer" do
      FourierGenerationMetadata.create!(md5: @stripped.md5, raw_md5: @raw, source: "matrix", fields: { "png:parameters" => "made-up text" })

      send_changes(add: [real_md5])

      assert_live(@stripped)
    end

    should "never name the filer in an answer" do
      asset = create(:media_asset)
      shown = create(:post, uploader: @tunnel, md5: asset.md5, media_asset: asset)
      FourierPostCreator.create!(post: shown, mxid: CREATOR, recorded_by: @tunnel.id)
      raw = real_md5

      file_record(shown.md5, raw, @tunnel)
      assert_response :success
      bodies = [response.body]
      file_record(shown.md5, real_md5, @tunnel)
      assert_response 409
      bodies << response.body
      get_auth "/fourier/generation_metadata/raw/#{raw}.json", @tunnel
      assert_response :success
      bodies << response.body
      get post_generation_data_path(shown), headers: { "X-Fourier-Identity" => CREATOR }
      assert_response :success
      bodies << response.body

      bodies.each do |body|
        assert_no_match(/filed_by/, body)
        assert_not_includes body, @tunnel.id.to_s.then { |id| "\"#{id}\"" }
      end
    end
  end

  context "a release from the jail panel" do
    should "take the released md5 off the list and leave the post live" do
      post = as_the_jail { create(:post, uploader: @bot, md5: real_md5, tag_string: "landscape #{JAIL_TAG}") }
      as(@bot) { post.delete!("troll jail: shock", user: @bot) }
      send_changes(add: [post.md5, real_md5])

      post_auth fourier_jail_release_path(format: :json), @bot, params: { md5: post.md5 }

      assert_equal true, response.parsed_body["released"]
      assert_equal 1, FourierJailListing.count
      assert_not FourierJailListing.exists?(md5: post.md5)
      assert_not post.reload.is_deleted?
    end

    should "stand when a later full list still names the md5" do
      released = released_post
      others = FourierJailListing.pluck(:md5)
      send_full([*others, released.md5, real_md5])

      assert_response :success
      assert_equal 0, response.parsed_body["jailed"]
      assert_not released.reload.is_deleted?
    end

    should "leave an md5 listed that only a record no pipeline account filed ties to the post" do
      post = jailed_post
      unrelated = real_md5
      send_changes(add: [post.md5, unrelated])
      file_record(post.md5, unrelated, create(:builder_user))

      body = release(post.md5)

      assert_equal true, body["released"]
      assert_equal [unrelated], FourierJailListing.pluck(:md5)
    end

    should "take the post's other md5 off the list when a pipeline account filed the record" do
      post = jailed_post
      raw = real_md5
      other = real_md5
      file_record(post.md5, raw, @bot)
      send_changes(add: [raw, other])

      body = release(post.md5)

      assert_equal true, body["released"]
      assert_equal [other], FourierJailListing.pluck(:md5)
    end

    should "not release or touch a jailed post that only a record a non-pipeline account filed ties to the md5 asked" do
      post = jailed_post
      asked = real_md5
      file_record(post.md5, asked, create(:builder_user))
      send_changes(add: [post.md5, asked])
      state = lambda do
        post.reload
        [post.attributes, post.flags.order(:id).pluck(:id, :status), post.appeals.order(:id).pluck(:id, :status),
         post.versions.count, ModAction.where(subject: post).count, FourierJailListing.order(:md5).pluck(:md5)]
      end
      before = state.call

      body = release(asked)

      assert_response 422
      assert_equal false, body["released"]
      assert_equal true, body["refused_tie"]
      assert_match(/filed by an account outside the pipeline/, body["reason"])
      assert_equal [false, false, false], %w[post_id deleted jailed].map { |key| body.key?(key) }
      entry = body["posts"].sole
      assert_equal [post.id, false, true, true, true, false], entry.values_at("post_id", "released", "refused_tie", "deleted", "jailed", "stands")
      assert_match(/filed by an account outside the pipeline/, entry["reason"])
      assert_equal before, state.call
      assert_equal [asked, post.md5].sort, before.last
    end

    should "release the post a record naming no filer ties to a raw md5, not the one a refused record ties to it, though that one sorts first" do
      refused = jailed_post
      followed = jailed_post
      raw = real_md5
      file_record(refused.md5, raw, create(:builder_user))
      link(raw, followed.md5)
      assert_operator refused.id, :<, followed.id

      body = release(raw)

      assert_response :success
      assert_equal [true, followed.id], body.values_at("released", "post_id")
      assert_nil body["refused_tie"]
      assert_equal [[followed.id, true, nil], [refused.id, false, true]], body["posts"].map { |entry| entry.values_at("post_id", "released", "refused_tie") }
      assert_live(followed)
      assert refused.reload.is_deleted?
      assert refused.has_tag?(JAIL_TAG)
    end

    should "release the md5's own post and name a post a refused record ties to it beside it" do
      own = jailed_post
      tied = jailed_post
      file_record(tied.md5, own.md5, create(:builder_user))

      body = release(own.md5)

      assert_response :success
      assert_equal [true, own.id], body.values_at("released", "post_id")
      assert_nil body["refused_tie"]
      assert_equal [[own.id, true, nil], [tied.id, false, true]], body["posts"].map { |entry| entry.values_at("post_id", "released", "refused_tie") }
      assert_live(own)
      assert tied.reload.is_deleted?
    end

    should "release a jailed post by raw md5 through a record that names no filer" do
      post = jailed_post
      raw = real_md5
      link(post.md5, raw)

      body = release(raw)

      assert_equal true, body["released"]
      assert_live(post)
    end

    should "release a jailed post by raw md5 through a record a pipeline account filed" do
      post = jailed_post
      raw = real_md5
      file_record(post.md5, raw, @bot)

      body = release(raw)

      assert_equal true, body["released"]
      assert_live(post)
    end

    should "not release or touch a jailed post a record names a filer for that no account has" do
      post = jailed_post
      raw = real_md5
      record = link(post.md5, raw)
      record.update_columns(filed_by_id: User.maximum(:id) + 1000) # rubocop:disable Rails/SkipsModelValidations -- a filer whose account row is gone; the column has no foreign key
      assert_nil record.reload.filed_by
      state = lambda do
        post.reload
        [post.attributes, post.flags.order(:id).pluck(:id, :status), post.appeals.order(:id).pluck(:id, :status),
         post.versions.count, ModAction.where(subject: post).count]
      end
      before = state.call

      body = release(raw)

      assert_response 422
      assert_equal [false, true], body.values_at("released", "refused_tie")
      assert_equal [[post.id, false, true]], body["posts"].map { |entry| entry.values_at("post_id", "released", "refused_tie") }
      assert_equal before, state.call
    end

    should "take the asked md5 off the list when it reached the post through any record" do
      post = jailed_post
      raw = real_md5
      other = real_md5
      link(post.md5, raw)
      send_changes(add: [raw, other])

      body = release(raw)

      assert_equal true, body["released"]
      assert_equal [other], FourierJailListing.pluck(:md5)
      assert_live(post)
    end

    should "stand for a live post that carried the tag and was never deleted, past a later list" do
      post = as_the_jail { create(:post, uploader: @bot, md5: real_md5, tag_string: "landscape #{JAIL_TAG}") }
      raw = real_md5
      file_record(post.md5, raw, @bot)

      body = release(post.md5)

      assert_response :success
      assert_equal "already active", body["reason"]
      assert_live(post)
      assert post.released_from_jail?

      send_full([raw, real_md5])

      assert_response :success
      assert_equal 0, response.parsed_body["jailed"]
      assert_live(post)
    end
  end

  # One upload is two md5s, the bytes as they arrived and the stripped file
  # the booru holds, tied by a generation record; either may be the post's,
  # and a pair may be two posts. A release by md5 reaches every post that
  # holds it (Post.holds_matches), each decided on its own.
  context "a release by an md5 several posts hold" do
    should "release both posts of a pair and answer one result for each" do
      raw = jailed_post
      stripped = jailed_post
      link(stripped.md5, raw.md5)

      body = release(raw.md5)

      assert_response :success
      assert_equal true, body["released"]
      assert_equal raw.id, body["post_id"]
      assert_equal [raw.id, stripped.id], body["posts"].pluck("post_id")
      assert_equal [true, true], body["posts"].pluck("released")
      assert_equal [true, true], body["posts"].pluck("stands")
      assert_live(raw)
      assert_live(stripped)
    end

    should "reach the stripped post from the original's md5 through the record alone" do
      stripped = jailed_post
      raw = real_md5
      link(stripped.md5, raw)

      body = release(raw)

      assert_response :success
      assert_equal true, body["released"]
      assert_equal stripped.id, body["post_id"]
      assert_equal [stripped.id], body["posts"].pluck("post_id")
      assert_live(stripped)
    end

    should "reach the original's post from the stripped md5 through the record alone" do
      raw = jailed_post
      stripped = real_md5
      link(stripped, raw.md5)

      body = release(stripped)

      assert_response :success
      assert_equal true, body["released"]
      assert_equal raw.id, body["post_id"]
      assert_equal [raw.id], body["posts"].pluck("post_id")
      assert_live(raw)
    end

    should "release one post and leave a legal hold beside it" do
      hold = held_post
      stripped = jailed_post
      link(stripped.md5, hold.md5)

      body = release(stripped.md5)

      assert_response :success
      assert_equal true, body["released"]
      assert_equal stripped.id, body["post_id"]
      held = body["posts"].find { |result| result["post_id"] == hold.id }
      assert_equal false, held["released"]
      assert_equal true, held["hold"]
      assert_equal false, held["stands"]
      assert_live(stripped)
      assert hold.reload.is_deleted?
      assert hold.has_tag?(JAIL_TAG)
    end

    should "answer the asked md5's own post first, a legal hold included" do
      hold = held_post
      stripped = jailed_post
      link(stripped.md5, hold.md5)

      body = release(hold.md5)

      assert_response 422
      assert_equal true, body["hold"]
      assert_equal hold.id, body["post_id"]
      assert_equal [hold.id, stripped.id], body["posts"].pluck("post_id")
      assert_equal [false, true], body["posts"].pluck("released")
      assert_live(stripped)
    end

    should "take a listed pair off the list by both md5s, and keep it live past a later list" do
      raw = jailed_post
      stripped = jailed_post
      link(stripped.md5, raw.md5)
      other = real_md5
      send_changes(add: [raw.md5, stripped.md5, other])

      body = release(raw.md5)

      assert_equal [true, true], body["posts"].pluck("stands")
      assert_equal [other], FourierJailListing.pluck(:md5)

      send_full([other, stripped.md5, raw.md5])

      assert_response :success
      assert_equal 0, response.parsed_body["jailed"]
      assert_live(raw)
      assert_live(stripped)
    end

    should "keep today's answer for a post alone, with its one result" do
      post = jailed_post

      body = release(post.md5)

      assert_equal %w[post_id posts released], body.keys.sort
      assert_equal [{ "released" => true, "post_id" => post.id, "stands" => true }], body["posts"]
    end

    should "answer no such post with no results" do
      body = release(real_md5)

      assert_response :success
      assert_equal({ "released" => false, "reason" => "no such post", "posts" => [] }, body)
    end
  end

  context "the jail feed" do
    should "name a list jailing's actor as the jail list" do
      post = live_post
      send_changes(add: [post.md5])

      get_auth fourier_jail_release_path(format: :json), @bot, params: { since: 0 }

      event = response.parsed_body["events"].find { |row| row["post_id"] == post.id }
      assert_equal "jail list", event["actor"]
      assert_equal REASON, event["reason"]
    end
  end
end
