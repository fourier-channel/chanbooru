# frozen_string_literal: true

require "test_helper"

# THE CANARY'S DOORS (coordinator #1785, approved #1800). Every way someone
# other than the creator opens or changes a creator's gallery is logged, and
# the log tells the creator (CreatorCanaryAlert). Each door is walked here as
# an admin, which must tell the creator, and as the creator, which must not.
class CreatorCanaryDoorsTest < ActionDispatch::IntegrationTest
  MAPLE = { "X-Fourier-Identity" => "@maple:41chan.net" }.freeze

  setup do
    CreatorPrefixes.reset!
    @spool = Dir.mktmpdir("creator-canary")
    Danbooru.config.stubs(:creator_canary_spool).returns(@spool)
    @admin = create(:admin_user, name: "rowan")
    @maple = create(:user, name: "maple", matrix_id: "@maple:41chan.net")
    @gallery = CreatorGallery.create!(matrix_id: "@maple:41chan.net", slug: "maple", user: @maple)
    @post = as(@maple) { create(:post, uploader: @maple, tag_string: "night rain") }
    FourierPostCreator.create!(post: @post, mxid: "@maple:41chan.net", recorded_by: @maple.id)
  end

  teardown do
    FileUtils.rm_rf(@spool)
  end

  def bodies = CreatorCanaryAlert.order(:id).pluck(:body)

  context "Opening the gallery's editor" do
    should "tell the creator once per session when an admin opens it" do
      get_auth edit_creator_gallery_path(@gallery), @admin
      assert_response :success
      get_auth edit_creator_gallery_path(@gallery, view: "identity"), @admin
      assert_response :success

      assert_equal(1, ModAction.where(category: "creator_gallery_editor_open").count)
      assert_equal(1, bodies.size)
      assert_match(/\AAn admin, rowan, opened your gallery's editor at \d\d:\d\d UTC on \d+ \w+\. Nothing was changed by opening it; I'll tell you if anything is\.\z/, bodies.sole)
    end

    should "tell nobody when the creator opens their own" do
      get_auth edit_creator_gallery_path(@gallery), @maple, headers: MAPLE
      assert_response :success
      get_auth edit_creator_gallery_path(@gallery, view: "identity"), @maple, headers: MAPLE
      assert_response :success

      assert_equal(0, ModAction.where(category: "creator_gallery_editor_open").count)
      assert_equal(0, CreatorCanaryAlert.count)
    end
  end

  context "Changing the gallery" do
    setup do
      @message = @gallery.creator_gallery_messages.create!(body: "hello")
    end

    should "tell the creator each change an admin makes, naming no address" do
      put_auth creator_gallery_path(@gallery), @admin, params: { creator_gallery: { title: "Renamed" }}
      post_auth creator_gallery_add_post_path(@gallery), @admin, params: { post_id: @post.id, band: "hero", format: :json }
      assert_response :success
      delete_auth creator_gallery_remove_post_path(@gallery, @post.id), @admin, params: { format: :json }
      post_auth creator_gallery_add_message_path(@gallery), @admin, params: { creator_gallery_message: { body: "hi" }, format: :json }
      delete_auth creator_gallery_remove_message_path(@gallery, @message.id), @admin, params: { format: :json }
      harmonic = @gallery.creator_gallery_harmonics.create!(site: "civitai", url: "https://civitai.com/user/maple", title: "Maple", places: CreatorGalleryHarmonic::CONFIG["presets"].first.last)
      put_auth creator_gallery_path(@gallery), @admin, params: { harmonic_hide: harmonic.id }

      whats = bodies.map { |body| body[/: they (.*)\.\z/, 1] }
      assert_equal(["changed its title", "added post ##{@post.id} to it", "removed post ##{@post.id} from it",
                    "posted a message on it", "deleted a message from it", "hid one of your channels"], whats)
      assert(bodies.all? { |body| body.start_with?("An admin, rowan, changed your gallery at ") })
      assert(bodies.none? { |body| body.include?("civitai") }, "a channel is never named by its address")
    end

    should "tell the creator when an admin saves the editor's layout" do
      posts = as(@maple) { create_list(:post, 5, uploader: @maple, rating: "g", tag_string: "night rain snow neon") }
      posts.each { |post| FourierPostCreator.create!(post: post, mxid: "@maple:41chan.net", recorded_by: @maple.id) }
      look = {
        headline: "Changed", subline: "", banner: { post_id: posts[0].id, y: 50 }, depth: { blur: 18, dim: 45, parallax: 40 },
        hero: { tags: %w[night], effect: "glide", dir: "left", hold: 5, cells: 5, posts: posts.map(&:id) },
        layout: "1-2",
        minis: [{ tag: "rain", effect: "slide", dir: "left", hold: 4, posts: [posts[0].id] },
                { tag: "snow", effect: "fade", dir: "up", hold: 4, posts: [posts[1].id] },
                { tag: "neon", effect: "drift", dir: "down", hold: 4, posts: [posts[2].id] }],
      }
      put_auth creator_gallery_path(@gallery), @admin, params: { layout: look }, as: :json
      assert_response :success, response.body

      assert_match(/: they saved the editor's layout, its bands and its page\.\z/, bodies.sole)
    end

    should "tell nobody when the creator changes their own" do
      put_auth creator_gallery_path(@gallery), @maple, params: { creator_gallery: { title: "Mine" }}, headers: MAPLE
      post_auth creator_gallery_add_post_path(@gallery), @maple, params: { post_id: @post.id, band: "hero", format: :json }, headers: MAPLE
      assert_response :success
      post_auth creator_gallery_add_message_path(@gallery), @maple, params: { creator_gallery_message: { body: "hi" }, format: :json }, headers: MAPLE

      assert_equal(0, ModAction.where(category: "creator_gallery_change").count)
      assert_equal(0, CreatorCanaryAlert.count)
    end
  end

  context "The self-test" do
    should "send the creator a test alert and come back to the page they asked from" do
      back = post_path(@post, view_as: "member")
      put_auth creator_gallery_path(@gallery), @maple, params: { canary_test: "1", post_id: @post.id, view_as: "member" }, headers: MAPLE

      assert_redirected_to back
      alert = CreatorCanaryAlert.sole
      assert_equal(%w[self_test @maple:41chan.net], [alert.kind, alert.recipient])
      assert_equal([alert.id.to_s], Dir.children(@spool).map { |name| File.basename(name, ".json") })
    end

    should "be the creator's alone" do
      put_auth creator_gallery_path(@gallery), @admin, params: { canary_test: "1", post_id: @post.id, view_as: "member" }
      assert_response 403
      put_auth creator_gallery_path(@gallery), create(:user), params: { canary_test: "1", post_id: @post.id, view_as: "member" }
      assert_response 403

      assert_equal(0, CreatorCanaryAlert.count)
    end
  end
end
