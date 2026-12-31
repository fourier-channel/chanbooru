# frozen_string_literal: true

require "test_helper"

# The junk purge (JunkPurge), on POST /fourier_jail/release.json
# {"purge": {"md5s": [...]}} by the jail panel's account, which is the
# sampling account (coordinator, 2026-12-06). It removes the post and every
# byte the booru holds for each md5 -- the trash/ copies upstream's expunge
# leaves and the full rendition included -- and only for the caller's own
# uploads: never a post a person uploaded, never a legal hold.
class JunkPurgeTest < ActionDispatch::IntegrationTest
  def purge(md5s, caller: @bot)
    post_auth fourier_jail_release_path(format: :json), caller, params: { purge: { md5s: md5s }}, as: :json
  end

  def storage
    Danbooru.config.storage_manager
  end

  # Every file the asset's variants are stored at, and their trash copies,
  # that exist on disk now.
  def files_of(asset)
    asset.variants.flat_map { |variant| [variant.file_path, "/trash/#{variant.file_path}"] }
         .map { |path| storage.send(:full_path, path) }
         .select { |path| File.exist?(path) }
  end

  # A completed upload by `uploader` of the asset (the factory's, whose
  # source is only a record: a completed upload fetches nothing).
  def upload_of(asset, uploader)
    create(:completed_source_upload, uploader: uploader, upload_media_assets: [build(:upload_media_asset, media_asset: asset, source_url: "https://example.com/#{asset.md5}.jpg", status: "active")])
  end

  # A post uploaded by `uploader` from a real file, so its variants are on disk.
  def post_from(uploader, filename = "jpg/test.jpg")
    post = create(:post_with_file, filename: filename, uploader: uploader)
    upload_of(post.media_asset, uploader)
    post.reload
  end

  setup do
    # The jail panel's account, by the real list (fourier_jail_release_names).
    @bot = create(:approver_user, name: "sample")
    @person = create(:user)
  end

  should "expunge the sampling account's post and delete every file and row it held" do
    post = post_from(@bot)
    as(@bot) { post.delete!("troll jail: junk", user: @bot) }
    asset = post.media_asset
    FourierTagSource.create!(post: post, tag: "tagme", source: FourierTagSource::AUTO, status: FourierTagSource::APPROVED, public: true, created_at: Time.current)
    assert_not_empty(files_of(asset), "fixture: the post's files are on disk")

    purge([post.md5])

    assert_response :success
    assert_equal([{ "md5" => post.md5, "expunged" => true, "post_id" => post.id }], response.parsed_body["purged"])
    assert_not(Post.exists?(post.id), "the post row is still there")
    assert_not(MediaAsset.exists?(asset.id), "the media asset row is still there")
    assert_not(UploadMediaAsset.exists?(media_asset_id: asset.id))
    assert_not(FourierTagSource.exists?(post_id: post.id))
    assert_empty(files_of(asset), "a purge left files behind; fix: JunkPurge#purge_asset! deletes every variant and its trash copy")
    assert(ModAction.exists?(category: :post_permanent_delete, description: "permanently deleted post ##{post.id} (md5=#{post.md5})"), "the expunge was not logged")
  end

  # The upload rows: one left holding no file goes; one that still holds
  # another file stays (JunkPurge#purge_asset!, the NOT EXISTS anti join --
  # post #846: a NOT IN over every upload_media_assets row took a second).
  should "delete an upload left with no file, and keep one that still holds another" do
    post = post_from(@bot)
    as(@bot) { post.delete!("troll jail: junk", user: @bot) }
    alone = Upload.where(id: UploadMediaAsset.where(media_asset_id: post.media_asset.id).select(:upload_id)).sole
    other = create(:media_asset)
    shared = create(:completed_source_upload, uploader: @bot, upload_media_assets: [
      build(:upload_media_asset, media_asset: post.media_asset, source_url: "https://example.com/a.jpg", status: "active"),
      build(:upload_media_asset, media_asset: other, source_url: "https://example.com/b.jpg", status: "active"),
    ])

    purge([post.md5])

    assert_response :success
    assert_not(Upload.exists?(alone.id), "an upload holding no file was left behind")
    assert(Upload.exists?(shared.id), "an upload that still holds another file was deleted")
    assert_equal([other.id], UploadMediaAsset.where(upload_id: shared.id).pluck(:media_asset_id))
  end

  # fourier-sampling deletes the file from storage first, then calls this.
  should "purge a post whose files are already gone from storage" do
    post = post_from(@bot)
    asset = post.media_asset
    asset.variants.each(&:delete_file!)

    purge([post.md5])

    assert_equal([{ "md5" => post.md5, "expunged" => true, "post_id" => post.id }], response.parsed_body["purged"], "fix: JunkPurge expunges with files: :keep, since trashing copies a file that is gone")
    assert_not(Post.exists?(post.id))
    assert_not(MediaAsset.exists?(asset.id))
  end

  should "never touch a post a person uploaded, and name it" do
    post = post_from(@person)
    asset = post.media_asset

    purge([post.md5])

    assert_response :success
    result = response.parsed_body["purged"].first
    assert_equal(false, result["expunged"])
    assert_match(/uploaded by someone else \(post ##{post.id}\)/, result["reason"])
    assert(Post.exists?(post.id), "a person's post was purged; fix: JunkPurge#refusal_for checks the uploader")
    assert(MediaAsset.exists?(asset.id))
    assert_not_empty(files_of(asset), "a person's files were deleted")
  end

  should "never remove a legal hold" do
    post = post_from(@bot)
    as(@bot) { post.delete!("troll jail: radioactive", user: @bot) }

    purge([post.md5])

    assert_match(/legal hold/, response.parsed_body["purged"].first["reason"])
    assert(Post.exists?(post.id))
  end

  should "remove the trash copies an earlier expunge left, when the post is already gone" do
    post = post_from(@bot)
    asset = post.media_asset
    as(create(:admin_user)) { post.expunge! }
    assert_not_empty(files_of(asset), "fixture: upstream's expunge leaves trash copies")

    purge([post.md5])

    assert_equal(true, response.parsed_body["purged"].first["expunged"])
    assert_empty(files_of(asset), "the trash copies are still there; fix: JunkPurge#purge_asset! deletes /trash/<variant path>")
    assert_not(MediaAsset.exists?(asset.id))
  end

  should "not purge a file whose post is gone when anyone else uploaded it too" do
    post = post_from(@bot)
    asset = post.media_asset
    upload_of(asset, @person)
    as(create(:admin_user)) { post.expunge! }

    purge([post.md5])

    assert_equal(false, response.parsed_body["purged"].first["expunged"])
    assert(MediaAsset.exists?(asset.id))
  end

  should "delete the full rendition of a static WebP" do
    post = post_from(@bot, "webp/fjord.webp")
    asset = post.media_asset
    assert(asset.has_variant?(:full), "fixture: a static WebP has a full rendition")
    full = storage.send(:full_path, asset.variant(:full).file_path)
    assert(File.exist?(full), "fixture: the full rendition is on disk")

    purge([post.md5])

    assert_not(File.exist?(full), "the full rendition is still there")
  end

  should "answer an unknown md5 in the body, and refuse a malformed request" do
    purge(["0" * 32])
    assert_response :success
    assert_equal([{ "md5" => "0" * 32, "expunged" => false, "reason" => "no such post or file" }], response.parsed_body["purged"])

    purge(["not-an-md5"])
    assert_response 422

    purge([])
    assert_response 422

    purge(Array.new(JunkPurge::MAX_MD5S + 1) { SecureRandom.hex(16) })
    assert_response 422
  end

  # nginx gives up on the app at 60 s and the app cuts itself at 65 s, so a
  # request that ran on would be cut mid-purge (a 504, 2026-12-07). Past the
  # budget no new md5 starts; the first always does, so every request moves.
  context "past its time budget" do
    should "start no new md5 and answer the rest as not reached, to resend" do
      first = post_from(@bot)
      second = post_from(@bot, "png/test.png")

      purged = JunkPurge.new(@bot, budget: 0).purge!([first.md5, second.md5])

      assert_equal({ "md5" => first.md5, "expunged" => true, "post_id" => first.id }, purged.first.stringify_keys)
      assert_equal(second.md5, purged.second[:md5])
      assert_equal(false, purged.second[:expunged])
      assert_equal(true, purged.second[:resend], "fix: JunkPurge#purge! marks an md5 past the budget resend: true")
      assert_match(/\Anot reached/, purged.second[:reason])
      assert(Post.exists?(second.id), "an md5 past the budget was purged anyway")
    end

    should "be 40 seconds on the route, under nginx's 60" do
      assert_equal(40.seconds, JunkPurge::TIME_BUDGET)
      first = post_from(@bot)
      second = post_from(@bot, "png/test.png")

      purge([first.md5, second.md5])

      assert_response :success
      assert_equal([true, true], response.parsed_body["purged"].pluck("expunged"))
    end
  end

  # fourier-sampling uploads a purged picture again when it sees it again in a
  # thread that is not junked (#4706). The booru takes it as a new post under
  # a new id; the purged id stays gone. Nothing here refuses a purged md5: the
  # md5 check on media assets covers processing and active rows only, and the
  # purge deleted the row.
  should "take a purged file uploaded again as a new post under a new id" do
    purged = post_from(@bot)
    old_asset = purged.media_asset
    as(@bot) { purged.delete!("troll jail: junk", user: @bot) }
    purge([purged.md5])
    assert_equal(true, response.parsed_body["purged"].first["expunged"], "fixture: the purge ran")

    create_upload!("test/files/jpg/test.jpg", user: @bot)
    assert_response 201
    upload = Upload.last
    assert_equal("completed", upload.status, "the upload of a purged md5 did not complete: #{upload.error}")
    upload_asset = upload.upload_media_assets.sole
    assert_equal(purged.md5, upload_asset.media_asset.md5, "fixture: the same file was uploaded")
    assert_not_equal(old_asset.id, upload_asset.media_asset_id, "the upload reused the purged media asset row")

    post_auth posts_path(format: :json), @bot, params: { upload_media_asset_id: upload_asset.id, post: { rating: "g", tag_string: "tagme" }}
    assert_response 201, "the post for a purged md5 was refused: #{response.body}"
    fresh = Post.find(response.parsed_body["id"])
    assert_equal(purged.md5, fresh.md5)
    assert_not_equal(purged.id, fresh.id, "the new post took the purged post's id")
    assert_not(Post.exists?(purged.id), "the purged post came back")
    assert_not(fresh.is_deleted?, "the new post was born deleted")
    assert_not_empty(files_of(fresh.media_asset), "the new post's files are not on disk")
  end

  should "answer the jail panel's account alone" do
    post = post_from(@bot)

    purge([post.md5], caller: create(:admin_user))

    assert_response 403
    assert(Post.exists?(post.id))
  end
end
