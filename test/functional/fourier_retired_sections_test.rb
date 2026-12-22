require "test_helper"

# Comments, notes and the forum are retired (operator ruling 2026-09-06): gone
# from the header, and gone from the site for everyone but the owner.
#
# The header half is cosmetic and was never the point. A link removed from a nav
# is not a page that is gone -- the URL still worked, the JSON API still
# answered, and the write actions still accepted. These tests are about the
# other half.
#
# 404, specifically, and for the same reason a hidden post is a 404: a 403 would
# confirm there is something behind the door.
class FourierRetiredSectionsTest < ActionDispatch::IntegrationTest
  # HTTP Basic auth, as coherence's board client sends it (coherence/board.py):
  # the session loader reads an api key from the query or this header, never
  # from a POST body. Class level: a `def` inside a context is not on the
  # object a `should` block runs against.
  def basic_auth(user, key)
    { "Authorization" => ActionController::HttpAuthentication::Basic.encode_credentials(user.name, key.key) }
  end

  RETIRED_HTML = %w[/comments /notes /forum_topics /forum_posts /comment_votes /note_versions /media_assets /ai_tags /statistics /jobs].freeze
  RETIRED_JSON = %w[/comments.json /notes.json /forum_topics.json /media_assets.json /ai_tags.json /media_metadata.json /metrics.json /metrics/instance.json /jobs.json].freeze

  # Danbooru.config.retired_sections is EMPTY under Rails.env.test?, so the
  # inherited suite keeps measuring upstream's behaviour -- forum_posts_controller_test
  # alone signs in as an ordinary user 45 times and expects the forum to
  # answer. The restriction is switched ON here, which makes this file the only
  # place it is asserted, and therefore the place it has to be asserted
  # thoroughly.
  SECTIONS = %w[
    comments comment_votes
    forum_topics forum_posts forum_post_votes forum_topic_visits
    notes note_versions
    media_assets ai_tags
    media_metadata metrics jobs
    dmcas
  ].freeze

  # Who is on the board is a file (BoardAccounts.file), so these tests write
  # one and measure the door production reads. Each write is a new file moved
  # into place: a new inode, so the list's re-read never misses an edit made
  # within the same clock tick.
  def board!(*ids)
    @board_dir ||= Dir.mktmpdir("board-accounts")
    path = File.join(@board_dir, "board_accounts")
    File.write("#{path}.new", ids.map { |id| "#{id}\n" }.join)
    File.rename("#{path}.new", path)
    BoardAccounts.stubs(:file).returns(path)
  end

  teardown do
    BoardAccounts.reset!
    FileUtils.rm_rf(@board_dir) if @board_dir
  end

  def retire!
    Danbooru.config.stubs(:retired_sections).returns(SECTIONS)
  end

  context "a retired section" do
    setup { retire! }

    should "404 for an anonymous visitor" do
      RETIRED_HTML.each do |path|
        get path
        assert_response 404, "expected #{path} to 404 for anonymous"
      end
    end

    # The API was the hole in the version of this guard that shipped upstream:
    # it checked request.format.html?, so .json answered in full.
    should "404 on the API too, not only on the page" do
      RETIRED_JSON.each do |path|
        get path
        assert_response 404, "expected #{path} to 404 for anonymous"
      end
    end

    should "404 for an ordinary member" do
      user = create(:user)

      RETIRED_HTML.each do |path|
        get_auth path, user
        assert_response 404, "expected #{path} to 404 for a member"
      end
    end

    should "404 for a moderator, who is not the owner" do
      get_auth "/comments", create(:moderator_user)
      assert_response 404
    end

    # The records are still there and still worth being able to look at. Losing
    # access to the archive was never the ask.
    should "stay open to the owner" do
      owner = create(:owner_user)

      get_auth "/comments", owner
      assert_response :success

      get_auth "/notes", owner
      assert_response :success

      get_auth "/forum_topics", owner
      assert_response :success

      get_auth "/media_assets", owner
      assert_response :success

      get_auth "/ai_tags", owner
      assert_response :success

      ["/media_metadata.json", "/metrics.json", "/metrics/instance.json", "/statistics", "/jobs.json"].each do |path|
        get_auth path, owner
        assert_response :success, path
      end
    end

    # media_metadata, metrics and jobs (2026-10-01, leak audit F-B5/F-B7/F-B8):
    # /metrics answers in Prometheus text by default, which the .json list
    # above does not exercise.
    should "404 the metrics text endpoints for anyone but the owner" do
      [nil, create(:user), create(:moderator_user), create(:admin_user)].each do |viewer|
        ["/metrics", "/metrics/instance"].each do |path|
          viewer ? get_auth(path, viewer) : get(path)
          assert_response 404, "expected #{path} to 404 for #{viewer&.level_string || "anonymous"}"
        end
      end
    end

    # media_assets (2026-09-30): a file's page and its bytes route are the same
    # section, so knowing an id is no way in either.
    should "404 a media asset's own page and image route for anyone but the owner" do
      asset = create(:media_asset)
      [nil, create(:user), create(:moderator_user)].each do |viewer|
        [media_asset_path(asset), media_asset_path(asset, format: :json), media_asset_image_path(asset, "original")].each do |path|
          viewer ? get_auth(path, viewer) : get(path)
          assert_response 404, "expected #{path} to 404 for #{viewer&.name || "anonymous"}"
        end
      end
    end

    # dmcas (operator, 2026-11-07): the form is not needed for now, and it
    # collected an email address. Its submission is the same section, so a
    # POST straight to it is shut too, and the site map stops linking it.
    should "404 the DMCA form and its submission for anyone but the owner, and drop it from the site map" do
      owner = create(:owner_user)
      [nil, create(:user), create(:admin_user)].each do |viewer|
        viewer ? get_auth(dmca_path, viewer) : get(dmca_path)
        assert_response 404, "expected the DMCA form to 404 for #{viewer&.level_string || "anonymous"}"
      end

      assert_no_difference("Dmail.count") do
        post_auth dmca_path, create(:user), params: { dmca: { name: "a", email: "a@example.com", signature: "a" }}
      end
      assert_response 404

      get_auth site_map_path, create(:user)
      assert_response :success
      assert_no_match(/href="#{Regexp.escape(dmca_path)}"/, response.body)

      get_auth dmca_path, owner
      assert_response :success
    end
  end

  # The sessions' board (operator ruling 2026-10-24, SESSION_COMMS C2): the
  # accounts named by id in the board's list (BoardAccounts.ids) are plain Members who get the
  # forum's topics and posts while the forum stays retired for every person.
  # Each assertion below is one way the door could be wider than that.
  context "a board account" do
    setup do
      retire!
      @agent = create(:user)
      board!(@agent.id)
    end

    should "reach the forum's topics and posts, on the page and the API" do
      %w[/forum_topics /forum_topics.json /forum_posts /forum_posts.json].each do |path|
        get_auth path, @agent
        assert_response :success, "expected #{path} to answer a board account"
      end
    end

    should "open a topic and reply in it over the API" do
      assert_difference(["ForumTopic.count", "ForumPost.count"], 1) do
        post_auth forum_topics_path(format: :json), @agent, params: { forum_topic: { title: "[task] c2", original_post_attributes: { body: "opening" }}}
      end
      assert_response 201
      topic = ForumTopic.last

      assert_difference("ForumPost.count", 1) do
        post_auth forum_posts_path(format: :json), @agent, params: { forum_post: { topic_id: topic.id, body: "reply" }}
      end
      assert_response 201
    end

    should "still 404 on every retired section that is not the forum's topics and posts" do
      %w[/comments /notes /comment_votes /note_versions /forum_post_votes /forum_topic_visits /media_assets /ai_tags /jobs.json /metrics.json].each do |path|
        get_auth path, @agent
        assert_response 404, "expected #{path} to 404 for a board account"
      end
    end

    should "leave the forum 404 for every other member and for anonymous" do
      get "/forum_topics.json"
      assert_response 404

      [create(:user), create(:moderator_user), create(:admin_user)].each do |viewer|
        get_auth "/forum_topics.json", viewer
        assert_response 404, "expected the forum to 404 for #{viewer.level_string}"
      end
    end

    should "let every account on the list reach the forum" do
      agents = create_list(:user, 3)
      board!(@agent.id, *agents.map(&:id))

      [@agent, *agents].each do |agent|
        get_auth "/forum_topics.json", agent
        assert_response :success, "expected board account ##{agent.id} to reach the forum"
      end
    end

    # The keys BoardAccounts mints (SESSION_COMMS sec 3d). sample and tunnel
    # are posting bots on the list as well: their board key reaches the forum
    # and nothing else, and the key they upload with reaches what it did.
    context "holding a board key" do
      setup do
        @bot = create(:user, level: User::Levels::APPROVER)
        @upload_key = create(:api_key, user: @bot, request: nil)
        @board_key = create(:api_key, user: @bot, request: nil, name: BoardAccounts::KEY_NAME, permissions: BoardAccounts::PERMISSIONS)
        board!(@agent.id, @bot.id)
      end

      should "read the forum and post to it with that key" do
        get "/forum_topics.json", headers: basic_auth(@bot, @board_key)
        assert_response :success
        get "/forum_posts.json", headers: basic_auth(@bot, @board_key)
        assert_response :success

        assert_difference(["ForumTopic.count", "ForumPost.count"], 1) do
          post "/forum_topics.json", headers: basic_auth(@bot, @board_key), params: { forum_topic: { title: "[task] 3d", original_post_attributes: { body: "opening" }}}
        end
        assert_response 201
        assert_difference("ForumPost.count", 1) do
          post "/forum_posts.json", headers: basic_auth(@bot, @board_key), params: { forum_post: { topic_id: ForumTopic.last.id, body: "reply" }}
        end
        assert_response 201
      end

      should "post a run of replies with rate limits on, past a new member's two" do
        Danbooru.config.stubs(:rate_limits_enabled?).returns(true)
        topic = create(:forum_topic)
        # @agent, not @bot: a new Member is the account upstream's anti-spam
        # limit holds to two; an Approver already gets ten.
        agent_key = create(:api_key, user: @agent, request: nil, name: BoardAccounts::KEY_NAME, permissions: BoardAccounts::PERMISSIONS)

        5.times do |n|
          post "/forum_posts.json", headers: basic_auth(@agent, agent_key), params: { forum_post: { topic_id: topic.id, body: "reply #{n}" }}
          assert_response 201, "reply #{n} was refused"
        end
      end

      should "reach nothing but the forum with that key" do
        %w[/posts.json /uploads.json /users.json /profile.json /api_keys.json /tags.json /forum_post_votes.json /comments.json /notes.json].each do |path|
          get path, headers: basic_auth(@bot, @board_key)
          assert_includes [403, 404], response.status, "expected #{path} to refuse the board key"
        end
        post "/uploads.json", headers: basic_auth(@bot, @board_key)
        assert_response 403
      end

      should "leave the key the bot uploads with reaching what it did" do
        get "/posts.json", headers: basic_auth(@bot, @upload_key)
        assert_response :success
        get "/uploads.json", headers: basic_auth(@bot, @upload_key)
        assert_response :success
      end
    end

    # The list admits the ids on it, not anyone once it is non-empty.
    should "admit only the ids on the list" do
      board!(create(:user).id)
      get_auth "/forum_topics.json", @agent
      assert_response 404
    end
  end

  context "the sections that are NOT retired" do
    setup { retire! }

    should "still answer" do
      get "/posts"
      assert_response :success

      get "/tags"
      assert_response :success
    end

    # "commentary" is not "comments": it is a post's own description, and
    # retiring it would blank part of the post page. Named here because the
    # controller list is matched on controller_name and the near-miss is easy.
    should "leave artist commentary alone" do
      get "/artist_commentaries"
      assert_response :success
    end

    # upload_media_assets is not media_assets: an uploader's own upload page
    # must keep working. Named for the same near-miss reason as commentary.
    should "leave a member's own uploads alone" do
      user = create(:user)
      get_auth user_uploads_path(user), user
      assert_response :success
    end
  end

  # The retired list is the outer wall for media_assets and ai_tags; the
  # policies are the inner one (coordinator #2935, boo.83), so dropping a
  # name from the list does not reopen the index of every unposted image.
  # Run with the list empty, the test default, so only the policy answers;
  # the policy's switch (media_asset_indexes_admin_only?) is on everywhere but
  # under test, so it is stubbed on here.
  context "media_assets and ai_tags with the retired list empty" do
    setup do
      Danbooru.config.stubs(:media_asset_indexes_admin_only?).returns(true)
      @asset = create(:media_asset)
      @ai_tag = create(:ai_tag, media_asset: @asset)
    end

    should "refuse anyone below admin, on the page and the API" do
      paths = ["/media_assets", "/media_assets.json", "/media_assets/#{@asset.id}.json", "/ai_tags", "/ai_tags.json"]
      [create(:user), create(:moderator_user)].each do |viewer|
        paths.each do |path|
          get_auth path, viewer
          assert_response 403, "#{path} as #{viewer.level_string}"
        end
      end
      paths.select { |path| path.end_with?(".json") }.each do |path|
        get path
        assert_response 403, "#{path} anonymous"
      end
    end

    should "stay open to an admin" do
      admin = create(:admin_user)
      ["/media_assets", "/media_assets.json", "/media_assets/#{@asset.id}.json", "/ai_tags", "/ai_tags.json"].each do |path|
        get_auth path, admin
        assert_response :success, path
      end
    end
  end

  # The standalone /logout page goes the same way. The real logout --
  # DELETE /session -- must NOT, or the header's Log Out button stops working
  # for everyone, so that is asserted here too.
  context "the retired logout page" do
    setup { Danbooru.config.stubs(:logout_page_retired?).returns(true) }

    should "404 for an ordinary member" do
      get_auth logout_path, create(:user)

      assert_response 404
    end

    should "404 for an anonymous visitor" do
      get logout_path

      assert_response 404
    end

    should "stay open to the owner" do
      get_auth logout_path, create(:owner_user)

      assert_response :success
    end

    should "leave the actual logout working for everyone" do
      user = create(:user)

      delete_auth session_path, user

      assert_redirected_to root_path
      assert_nil(session[:user_id])
    end

    # /login is NOT retired: the app redirects ordinary users there from
    # password reset, settings, upload and access-denied. If this ever starts
    # 404ing, those recovery paths are broken.
    should "leave the login page reachable" do
      get login_path

      assert_response :success
    end
  end

  # Without this, the fork's restriction would silently start applying to the
  # whole inherited suite the moment someone dropped the Rails.env.test? guard,
  # and 45 forum tests would go red with a 404 that looks like a routing bug.
  context "the retirement switch" do
    should "be off in the test environment, so the inherited suite still measures upstream" do
      assert_equal([], Danbooru.config.retired_sections)

      get "/forum_topics"
      assert_response :success
    end
  end
end
