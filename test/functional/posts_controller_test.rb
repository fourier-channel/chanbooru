require "test_helper"

class PostsControllerTest < ActionDispatch::IntegrationTest
  def assert_seo_canonical_url_equals(expected)
    assert_equal(expected, response.parsed_body.css("link[rel=canonical]").attribute("href").value)
  end

  def assert_post_source_equals(expected_source, source_url, page_url = nil)
    post = create_post!(source_url: source_url, page_url: page_url)

    assert_response :redirect
    assert_equal(expected_source, post.source)
  end

  # The post ids on the listed page, in page order. At class level: a def
  # inside a shoulda context is not a method of the test.
  def listed_post_ids
    css_select(".post-preview").filter_map { it["id"]&.delete_prefix("post_")&.to_i }
  end

  def create_post!(user: create(:user), media_asset: build(:media_asset), rating: "q", tag_string: "tagme", source_url: nil, page_url: nil, **params)
    upload = build(:upload, uploader: user, media_asset_count: 1, status: "completed")
    asset = create(:upload_media_asset, upload: upload, media_asset: media_asset, **{ source_url: source_url, page_url: page_url }.compact_blank)

    RateLimit.delete_all
    post_auth posts_path, user, params: { upload_media_asset_id: asset.id, post: { rating: rating, source: asset.canonical_url, tag_string: tag_string, **params }}

    Post.last
  end

  context "The posts controller" do
    setup do
      @user = travel_to(1.month.ago) { create(:user) }
      @post = as(@user) { create(:post, tag_string: "aaaa") }
      Danbooru.config.stubs(:canonical_url).returns("http://www.example.com")
    end

    context "index action" do
      setup do
        mock_post_search_rankings(Date.today, [["1girl", 100], ["original", 50]])
        create_list(:post, 2)
      end

      # ORIGINAL_DATES.md section 4: the HTML listing reads newest by the
      # original date; the API keeps id order, which its clients page by.
      context "with no order: in the search" do
        setup do
          # Inserted first, posted last.
          @late = as(@user) { create(:post, tag_string: "dotest", source_created_at: 1.minute.ago) }
          @early = as(@user) { create(:post, tag_string: "dotest", source_created_at: 1.day.ago) }
        end

        should "list the HTML page by the original date, newest first" do
          get_auth posts_path(tags: "dotest"), @user
          assert_response :success
          assert_equal [@late.id, @early.id], listed_post_ids, "fix: PostsController#post_set passes default_order: PostQuery::LISTING_DEFAULT_ORDER for HTML"
        end

        should "list the API by id, newest first" do
          get_auth posts_path(tags: "dotest", format: :json), @user
          assert_response :success
          assert_equal [@early.id, @late.id], response.parsed_body.pluck("id"), "the JSON default left id_desc; fourier-sampling pages by it"
        end

        should "keep the insert order one search away as order:id_desc" do
          get_auth posts_path(tags: "dotest order:id_desc"), @user
          assert_response :success
          assert_equal [@early.id, @late.id], listed_post_ids
        end
      end

      # Fork: as a Member. Below full browsing (signed out, Restricted) a
      # cursor page is refused like page 2 (PaginationExtension#paginate):
      # "b123".to_i read as page 1 and walked past the cursor.
      context "when using sequential pagination" do
        should "work with page=a0" do
          get_auth posts_path(page: "a0"), @user
          assert_response :success
          assert_select ".post-preview", count: 3
          assert_select "a.paginator-prev", count: 0
          assert_select "a.paginator-next", count: 1
        end

        should "work with page=b0" do
          get_auth posts_path(page: "b0"), @user
          assert_response :success
          assert_select ".post-preview", count: 0
          assert_select "a.paginator-prev", count: 0
          assert_select "a.paginator-next", count: 0
        end

        # Fork: a cursor past the newest post, not upstream's fixed 100000.
        # The per-worker test databases keep their id sequences between runs,
        # and by 2026-10-24 two had passed 100000, so "a100000" found posts.
        should "work with page=b<past the newest post>" do
          get_auth posts_path(page: "b#{Post.maximum(:id) + 1}"), @user
          assert_response :success
          assert_select ".post-preview", count: 3
          assert_select "a.paginator-prev", count: 1
          assert_select "a.paginator-next", count: 0
        end

        should "work with page=a<past the newest post>" do
          get_auth posts_path(page: "a#{Post.maximum(:id) + 1}"), @user
          assert_response :success
          assert_select ".post-preview", count: 0
          assert_select "a.paginator-prev", count: 0
          assert_select "a.paginator-next", count: 0
        end
      end

      context "for an empty search" do
        should "render the first page" do
          get root_path
          assert_response :success
          assert_seo_canonical_url_equals(root_url)

          get posts_path
          assert_response :success
          assert_seo_canonical_url_equals(root_url)

          get posts_path(page: 1)
          assert_response :success
          assert_seo_canonical_url_equals(root_url)
        end

        should "render the second page" do
          # Signed in because this fork restricts browsing below
          # Danbooru.config.full_browsing_level, and an anonymous viewer is
          # below it. What this test is about -- the paginator and the canonical
          # URL on page 2 -- is unchanged; it just needs an account that is
          # allowed to reach page 2 at all. The restriction itself is covered in
          # modulation_preset_test.rb.
          get_auth posts_path(page: 2, limit: 1), create(:user)
          assert_response :success
          assert_seo_canonical_url_equals(posts_url(page: 2, limit: 1))
        end
      end

      context "with a single tag search" do
        should "render for an empty tag" do
          get posts_path, params: { tags: "does_not_exist" }
          assert_response :success
          assert_select "#show-excerpt-link", count: 0
          assert_seo_canonical_url_equals(posts_url(tags: "does_not_exist"))
        end

        should "render for an artist tag" do
          as(@user) { create(:post, tag_string: "artist:bkub", rating: "s") }
          get posts_path, params: { tags: "bkub" }
          assert_response :success
          assert_select "#show-excerpt-link", count: 1, text: "Artist"

          artist = create(:artist, name: "bkub")
          get posts_path, params: { tags: "bkub" }
          assert_response :success
          assert_select "#show-excerpt-link", count: 1, text: "Artist"
          assert_select "#view-wiki-link", count: 0
          assert_select "#view-artist-link", count: 1

          artist.update(is_banned: true)
          get posts_path, params: { tags: "bkub" }
          assert_response 451

          artist.update(is_banned: false, is_deleted: true)
          get posts_path, params: { tags: "bkub" }
          assert_response :success
          assert_select "#show-excerpt-link", count: 1, text: "Artist"

          as(@user) { create(:wiki_page, title: "bkub") }
          get posts_path, params: { tags: "bkub" }
          assert_response :success
          assert_select "#show-excerpt-link", count: 1, text: "Artist"
          assert_select "#view-wiki-link", count: 0
          assert_select "#view-artist-link", count: 0
        end

        should "render for a banned artist tag" do
          artist = create(:artist, is_banned: true)
          create(:post, tag_string: artist.name)
          get posts_path, params: { tags: artist.name }

          assert_response 451
        end

        should "render for a tag with a wiki page" do
          as(@user) { create(:post, tag_string: "char:fumimi", rating: "s") }
          get posts_path, params: { tags: "fumimi" }
          assert_response :success
          assert_select "#show-excerpt-link", count: 1, text: "Wiki"

          @wiki = as(@user) { create(:wiki_page, title: "fumimi") }
          get posts_path, params: { tags: "fumimi" }
          assert_response :success
          assert_select "#show-excerpt-link", count: 1, text: "Wiki"

          as(@user) { @wiki.update(is_deleted: true) }
          get posts_path, params: { tags: "bkub" }
          assert_response :success
          assert_select "#show-excerpt-link", count: 0
        end

        should "render for an aliased tag" do
          create(:tag_alias, antecedent_name: "lav", consequent_name: "looking_at_viewer")
          as(@user) { create(:wiki_page, title: "looking_at_viewer") }
          @post = create(:post, tag_string: "looking_at_viewer", rating: "s")

          get posts_path, params: { tags: "lav" }
          assert_response :success
          assert_select "#post_#{@post.id}", count: 1
          assert_select "#excerpt .wiki-link[href='/wiki_pages/looking_at_viewer']", count: 1
        end

        should "render for a wildcard tag search" do
          create(:post, tag_string: "1girl solo")
          get posts_path(tags: "*girl*")
          assert_response :success
          assert_select "#show-excerpt-link", count: 0
        end

        should "render for a search:all search" do
          create(:saved_search, user: @user)
          get posts_path(tags: "search:all")
          assert_response :success
        end

        should "show the wiki excerpt for a wiki page without a tag" do
          as(@user) { create(:wiki_page, title: "no_tag") }
          get posts_path(tags: "no_tag")
          assert_select "#show-excerpt-link", count: 1
          assert_select "#excerpt", count: 1
        end

        should "show a notice for a single tag search with a pending BUR" do
          create(:post, tag_string: "foo")
          create(:bulk_update_request, script: "create alias foo -> bar")
          get_auth posts_path(tags: "foo"), @user
          assert_select ".tag-change-notice"
        end

        should "show a notice for a single tag search with multiple pending BURs in multiple topics" do
          topic1 = create(:forum_topic)
          topic2 = create(:forum_topic)
          create(:post, tag_string: "foo")
          create(:bulk_update_request, script: "create alias foo -> bar", forum_topic: topic1)
          create(:bulk_update_request, script: "create alias foo -> baz", forum_topic: topic1)
          create(:bulk_update_request, script: "create alias foo -> qux", forum_topic: topic2)
          create(:bulk_update_request, script: "create alias foo -> blah", forum_topic: topic2)

          get_auth posts_path(tags: "foo"), @user
          assert_select ".tag-change-notice"
        end

        should "show deleted posts for a status:DELETED search" do
          create(:post, is_deleted: true)
          get_auth posts_path(tags: "status:DELETED"), @user
          assert_select ".post-preview.post-status-deleted", count: 1
        end
      end

      context "with a multi-tag search" do
        should "render" do
          as(create(:user)) do
            create(:post, tag_string: "1girl solo", rating: "s")
            create(:wiki_page, title: "1girl")
          end

          get posts_path, params: { tags: "1girl solo" }
          assert_response :success
          assert_select "#show-excerpt-link", count: 0
        end

        should "show the wiki excerpt if the search has a tag with a wiki" do
          as(@user) { create(:wiki_page, title: "1girl") }
          create(:post, tag_string: "1girl rating:s")
          get posts_path, params: { tags: "1girl rating:s" }

          assert_response :success
          assert_select "a.wiki-excerpt-link", count: 1
        end

        should "show the blank wiki excerpt if the search has tag without a wiki" do
          create(:post, tag_string: "1girl rating:s")
          get posts_path, params: { tags: "1girl rating:s" }

          assert_response :success
          assert_select "a.blank-wiki-excerpt-link", count: 1
        end

        should "render an error when searching for too many tags" do
          get posts_path, params: { tags: "1 2 3" }

          assert_response 422
          assert_select "h1", "Search Error"
        end

        # A Member: the 1000-page limit itself. Signed out, page 2 is already
        # past the browsing tier (browsing_tier_surfaces_test.rb).
        should "render an error when exceeding the page limit" do
          get_auth posts_path, create(:user), params: { page: 1001 }

          assert_response 410
          assert_select "h1", "Search Error"
          assert_match(/beyond page 1000/, response.body)
        end

        should "refuse a signed-out page past the first by the browsing tier" do
          get posts_path, params: { page: 1001 }

          assert_response 410
          assert_match(/one page of each list/, response.body)
        end

        should "render if the search count times out" do
          PostQuery.any_instance.stubs(:exact_count).returns(nil)
          get posts_path, params: { tags: "1girl", safe_mode: "true" }

          assert_response :success
        end
      end

      context "with a pool: search" do
        setup do
          CurrentUser.user = create(:user)
        end

        teardown do
          CurrentUser.user = nil
        end

        should "render for a pool: search" do
          pool1 = create(:pool)
          pool2 = create(:pool)
          create(:post, tag_string: "solo pool:#{pool1.id}", rating: "s")
          create(:wiki_page, title: "solo")

          get posts_path(tags: "pool:#{pool1.id}")
          assert_response :success
          assert_select "#show-excerpt-link", count: 1, text: "Pool"

          get posts_path(tags: "pool:#{pool1.id} rating:s")
          assert_response :success
          assert_select "#show-excerpt-link", count: 1, text: "Pool"

          get posts_path(tags: "pool:#{pool1.id} solo")
          assert_response :success
          assert_select "#show-excerpt-link", count: 1, text: "Wiki"

          get posts_path(tags: "pool:#{pool1.id} -pool:#{pool2.id}")
          assert_response :success
          assert_select "#show-excerpt-link", count: 0
        end
      end

      context "with a favgroup: search" do
        setup do
          CurrentUser.user = create(:user)
        end

        teardown do
          CurrentUser.user = nil
        end

        should "render for a favgroup: search" do
          wiki = create(:wiki_page, title: "solo")
          post1 = create(:post, tag_string: "solo", rating: "s")
          favgroup1 = create(:favorite_group, post_ids: [post1.id])
          favgroup2 = create(:favorite_group)

          get posts_path(tags: "favgroup:#{favgroup1.id}")
          assert_response :success
          assert_select "#show-excerpt-link", count: 1, text: "Favorite Group"

          get posts_path(tags: "favgroup:#{favgroup1.id} rating:s")
          assert_response :success
          assert_select "#show-excerpt-link", count: 1, text: "Favorite Group"

          get posts_path(tags: "favgroup:#{favgroup1.id} solo")
          assert_response :success
          assert_select "#show-excerpt-link", count: 1, text: "Wiki"

          get posts_path(tags: "favgroup:#{favgroup1.id} -favgroup:#{favgroup2.id}")
          assert_response :success
          assert_select "#show-excerpt-link", count: 0
        end
      end

      context "with an md5 param" do
        should "render" do
          get posts_path, params: { md5: @post.md5 }
          assert_redirected_to(@post)
        end

        should "return error on nonexistent md5" do
          get posts_path(md5: "foo")
          assert_response 404
        end
      end

      context "searching for the md5 of a post the user can't see" do
        setup do
          @hidden_post = create(:post, is_banned: true)
        end

        should "not allow range searches on the md5: and pixelhash: metatags by non-moderators" do
          %w[md5 pixelhash].each do |metatag|
            get posts_path(tags: "id:#{@hidden_post.id} #{metatag}:>=#{"0" * 32}"), as: :json
            assert_equal([], response.parsed_body.pluck("id"), metatag)

            get posts_path(tags: "id:#{@hidden_post.id} #{metatag}:#{"0" * 32}..#{"f" * 32}"), as: :json
            assert_equal([], response.parsed_body.pluck("id"), metatag)
          end
        end

        should "allow range searches on the md5: metatag by moderators" do
          get_auth posts_path(tags: "id:#{@hidden_post.id} md5:>=#{"0" * 32}"), create(:moderator_user), as: :json
          assert_equal([@hidden_post.id], response.parsed_body.pluck("id"))
        end

        should "allow exact searches on the md5: metatag by non-moderators" do
          get posts_path(tags: "id:#{@hidden_post.id} md5:#{@hidden_post.md5}"), as: :json
          assert_equal([@hidden_post.id], response.parsed_body.pluck("id"))
        end

        should "not allow partial md5 searches through nested searches by non-moderators" do
          %w[like ilike regex not_like not_ilike not_regex].each do |op|
            right, wrong = [@hidden_post.md5.first(4), "!!!!"].map { |prefix| op.end_with?("regex") ? "^#{prefix}" : "#{prefix}*" }

            get users_path(search: { posts: { id: @hidden_post.id, "md5_#{op}": right }}), as: :json
            right_ids = response.parsed_body.pluck("id")
            get users_path(search: { posts: { id: @hidden_post.id, "md5_#{op}": wrong }}), as: :json

            assert_equal(right_ids, response.parsed_body.pluck("id"), op)
          end
        end

        should "allow exact md5 searches through nested searches by non-moderators" do
          get users_path(search: { posts: { md5: @hidden_post.md5 }}), as: :json
          assert_equal([@hidden_post.uploader_id], response.parsed_body.pluck("id"))
        end

        should "allow partial md5 searches through nested searches by moderators" do
          get_auth users_path(search: { posts: { md5_like: "#{@hidden_post.md5.first(4)}*" }}), create(:moderator_user), as: :json
          assert_equal([@hidden_post.uploader_id], response.parsed_body.pluck("id"))
        end
      end

      context "with a random search" do
        should "render" do
          get posts_path, params: { tags: "order:random" }
          assert_response :success

          get posts_path(tags: "random:1")
          assert_response :success

          get posts_path(random: "1")
          assert_redirected_to posts_path(tags: "random:20", format: :html)

          get posts_path(random: "1"), as: :json
          assert_redirected_to posts_path(tags: "random:20", format: :json)

          get posts_path(tags: "touhou", random: "true")
          assert_redirected_to posts_path(tags: "touhou random:20", format: :html)
        end

        should "render with multiple posts" do
          @posts = create_list(:post, 2)

          get posts_path(random: "1")
          assert_redirected_to posts_path(tags: "random:20", format: :html)
        end

        should "return all posts for a .json response" do
          create_list(:post, 2, tag_string: "honk_honk")
          get posts_path, params: { tags: "honk_honk order:random" }, as: :json

          assert_response :success
          assert_equal(true, response.parsed_body.is_a?(Array))
          assert_equal(2, response.parsed_body.size)
        end
      end

      context "with the .atom format" do
        should "render without tags" do
          get posts_path(format: :atom)

          assert_response :success
          assert_select "entry", 3
        end

        should "render with tags" do
          get posts_path(format: :atom), params: { tags: "aaaa" }

          assert_response :success
          assert_select "entry", 1
        end

        should "hide restricted posts" do
          Post.update(is_banned: true)
          get posts_path(format: :atom)

          assert_response :success
          assert_select("entry", 0)
          assert_equal(3, Post.count)
        end
      end

      context "with the .sitemap format" do
        should "render" do
          get posts_path(format: :sitemap)
          assert_response :success
          assert_equal(Post.count, response.parsed_body.css("urlset url loc").size)
        end
      end

      context "with deleted posts" do
        setup do
          @post.update!(is_deleted: true)
        end

        should "not show deleted posts normally" do
          get posts_path
          assert_response :success
          assert_select "#post_#{@post.id}", 0
        end

        should "show deleted posts when searching for status:deleted" do
          get posts_path(tags: "status:deleted")
          assert_response :success
          assert_select "#post_#{@post.id}", 1
        end

        should 'show deleted posts when searching for status:"deleted"' do
          get posts_path(tags: 'status:"deleted"')
          assert_response :success
          assert_select "#post_#{@post.id}", 1
        end

        should "show deleted posts when searching for -status:active" do
          get posts_path(tags: "-status:active")
          assert_response :success
          assert_select "#post_#{@post.id}", 1
        end
      end

      context "with restricted posts" do
        setup do
          as(@user) { @post.update!(tag_string: "tagme") }
        end

        should "not show restricted posts if user doesn't have permission" do
          Post.any_instance.stubs(:levelblocked?).returns(true)
          get posts_path
          assert_response :success
          assert_select "#post_#{@post.id}", 0
        end

        should "show restricted posts if user has permission" do
          Post.any_instance.stubs(:levelblocked?).returns(false)
          get_auth posts_path, create(:gold_user)
          assert_response :success
          assert_select "#post_#{@post.id}", 1
        end
      end

      context "with banned paid_reward posts" do
        setup do
          as(@user) { @post.update!(tag_string: "paid_reward", is_banned: true) }
        end

        should "show banned paid_rewards to approvers" do
          get_auth posts_path, create(:approver)
          assert_response :success
          assert_select "#post_#{@post.id}", 1
        end

        should "not show banned paid_rewards to non-approvers" do
          get_auth posts_path, create(:gold_user)
          assert_response :success
          assert_select "#post_#{@post.id}", 0
        end
      end

      context "in safe mode" do
        # Safe mode withholds Questionable and Explicit, for the account's
        # own setting and the age-check lock alike (Developer, 2026-12-12,
        # safe-mode-sensitive).
        # A withheld post is absent, as if hidden (CONTENT_GATING.md 10):
        # the page answers 404, as for any post the viewer may not open.
        should "draw a Sensitive post and answer a Questionable one as absent" do
          sensitive, questionable = %w[s q].map { |rating| create(:post, rating: rating) }

          [create(:user, enable_safe_mode: true), create(:user, age_check_pending: true)].each do |user|
            get_auth post_path(sensitive), user
            assert_response :success
            assert_select "#image", 1

            get_auth post_path(questionable), user
            assert_response 404
          end
        end

        should "not include the rating:s tag in the page title" do
          Danbooru.config.stubs(:app_name).returns("Safebooru")

          get posts_path(tags: "fate/grand_order", safe_mode: true)
          assert_select "title", text: "Fate/Grand Order | Safebooru"
        end
      end

      context "for a search that times out" do
        context "during numbered pagination" do
          should "show the search timeout error page" do
            PostSets::Post.any_instance.stubs(:posts).raises(ActiveRecord::QueryCanceled)

            get posts_path(page: "1")
            assert_response 500
            assert_select "h1", text: "Search Timeout"
          end
        end

        context "during sequential pagination" do
          should "show the search timeout error page" do
            PostSets::Post.any_instance.stubs(:posts).raises(ActiveRecord::QueryCanceled)

            get posts_path(page: "a0")
            assert_response 500
            assert_select "h1", text: "Search Timeout"
          end
        end
      end
    end

    # One hop through the search, by PostNeighbors: a walk, so a full
    # account's; below full browsing it is refused (410).
    context "show_seq action" do
      should "render" do
        posts = create_list(:post, 3)

        get_auth show_seq_post_path(posts[1].id), @user, params: { seq: "prev" }
        assert_redirected_to(posts[2])

        get_auth show_seq_post_path(posts[1].id), @user, params: { seq: "next" }
        assert_redirected_to(posts[0])
      end

      should "follow the search's order" do
        posts = [5, 9, 1].map { |score| create(:post, score: score) }

        get_auth show_seq_post_path(posts[1].id), @user, params: { seq: "next", q: "order:score" }
        assert_redirected_to(post_path(posts[0], q: "order:score"))
      end

      should "stay put at the end of the search, and 404 a post that is not there" do
        posts = create_list(:post, 2)

        get_auth show_seq_post_path(posts[0].id), @user, params: { seq: "next", q: "id:#{posts.map(&:id).join(",")}" }
        assert_redirected_to(post_path(posts[0], q: "id:#{posts.map(&:id).join(",")}"))

        get_auth show_seq_post_path(999_999_999), @user, params: { seq: "next" }
        assert_response 404
      end

      should "be refused below full browsing" do
        # General: safe mode answers a Restricted reader 404 for the factory's
        # Questionable post before the browsing tier is asked.
        post = create(:post, rating: "g")

        get show_seq_post_path(post.id), params: { seq: "next" }
        assert_response 410
        get_auth show_seq_post_path(post.id), create(:restricted_user), params: { seq: "next" }
        assert_response 410
      end
    end

    context "random action" do
      should "render" do
        get random_posts_path, params: { tags: "aaaa" }
        assert_redirected_to(post_path(@post, q: "aaaa"))
      end

      should "render for a ordfav: search" do
        @post = as(@user) { create(:post, tag_string: "fav:me") }
        get random_posts_path, params: { tags: "ordfav:#{@user.name}" }

        assert_redirected_to(post_path(@post, q: "ordfav:#{@user.name}"))
      end

      should "render for a ordvote: search" do
        @post = as(@user) { create(:post, tag_string: "downvote:me") }
        get_auth random_posts_path(tags: "ordvote:#{@user.name}"), @user

        assert_redirected_to(post_path(@post, q: "ordvote:#{@user.name}"))
      end

      should "return a 404 when no random posts can be found" do
        get random_posts_path, params: { tags: "qoigjegoi" }
        assert_response 404
      end
    end

    context "show action" do
      should "render" do
        get post_path(@post), params: { id: @post.id }
        assert_response :success
      end

      should "answer an explicit post as absent to a Restricted account" do
        post = create(:post, rating: "e")
        get_auth post_path(post), create(:restricted_user, enable_safe_mode: false)

        assert_response 404
      end

      should "answer an explicit post as absent to an account not yet age-checked" do
        post = create(:post, rating: "e")
        get_auth post_path(post), create(:user, enable_safe_mode: false, age_check_pending: true)

        assert_response 404
      end

      context "with everything" do
        setup do
          @admin = create(:admin_user)
          @approver = create(:approver_user)

          as(@user) do
            @post.update!(tag_string: "1girl solo highres blah 2001")
            Tag.find_by_name("1girl").update(post_count: 20_000)
            Tag.find_by_name("solo").update(post_count: 2_000)
            Tag.find_by_name("blah").update(post_count: 1)

            @pool = create(:pool)
            @pool.add!(@post)

            @favgroup = create(:favorite_group, post_ids: [@post.id])

            @comment = create(:comment, post: @post, creator: @admin)
            create(:comment_vote, comment: @comment, user: @user)

            create(:note, post: @post)
            create(:artist_commentary, post: @post)
            create(:post_flag, post: @post, creator: @user)
            # create(:post_appeal, post: @post, creator: @user)
            create(:post_vote, post: @post, user: @user)
            create(:favorite, post: @post, user: @user)
            create(:moderation_report, model: @comment, creator: @approver)
          end
        end

        should "render for an anonymous user" do
          get post_path(@post)

          assert_response :success
          assert_select "img#image"
          assert_not_select "#translate"
        end

        should "render for a member" do
          get_auth post_path(@post), @user

          assert_response :success
          assert_select "img#image"
          assert_select "#translate"
        end

        should "render for a builder" do
          get_auth post_path(@post), @approver

          assert_response :success
          assert_select "img#image"
          assert_select "#translate"
        end

        should "render for an admin" do
          get_auth post_path(@post), @admin

          assert_response :success
          assert_select "img#image"
          assert_select "#translate"
        end

        should "render for a builder with a search query" do
          get_auth post_path(@post, q: "tagme"), @approver

          assert_response :success
          assert_select "img#image"
          assert_select "#translate"
        end

        should "render the flag edit link for the flagger" do
          get_auth post_path(@post), @user

          assert_response :success
          assert_select ".post-flag-reason a:first", "edit"
        end

        should "render html attributes correctly" do
          get_auth post_path(@post), @user

          assert_response :success
          assert_select "body[data-post-id=#{@post.id}]" do |element|
            assert_match(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}.\d{6}[+-]\d{2}:\d{2}$/, element.attribute("data-post-created-at").value)
            assert_equal "true", element.attribute("data-current-user-is-member").value
            assert_equal "false", element.attribute("data-current-user-is-anonymous").value
            assert_equal @user.level.to_s, element.attribute("data-current-user-level").value
          end
        end
      end

      context "a deleted post" do
        should "render" do
          @post.delete!("no", user: @user)
          get post_path(@post)

          assert_response :success
        end
      end

      context "a banned post" do
        setup do
          @post.update!(is_banned: true)
        end

        should "return 451 for html" do
          get_auth post_path(@post), @user

          assert_response 451
        end

        should "render for tooltip" do
          get_auth post_path(@post, variant: "tooltip", preview: "true"), @user

          assert_response :success
        end

        should "render for json" do
          get_auth post_path(@post), @user, as: :json

          assert_response :success
        end
      end

      context "a deleted post uploaded by an admin" do
        should "be approvable by the same admin" do
          admin = create(:admin_user)
          post = create(:post, uploader: admin, is_deleted: true)

          get_auth post_path(post), admin

          assert_response :success
          assert_select "#post-option-undelete", "Undelete"
        end
      end

      context "a nonexistent post id" do
        should "return 404" do
          get post_path(id: 9_999_999)

          assert_response 404
        end
      end

      context "for a video post" do
        should "render" do
          post = create(:post, file_ext: "mp4", media_asset: build(:media_asset, file_ext: "mp4", duration: 1.0))
          get_auth post_path(post), @user

          assert_response :success
          assert_select "#image.video-component"
          assert_not_select "#translate"
        end
      end

      # The pool bar walks post to post, so a full account's: below full
      # browsing it is not drawn (the browsing tier).
      context "with pools" do
        should "render the pool list" do
          as(@user) { @post.update(tag_string: "newpool:comic") }
          get_auth post_path(@post), @user

          assert_response :success
          assert_select ".pool-navbar .pool-name", /Pool: comic/
        end

        should "not render it below full browsing" do
          as(@user) { @post.update(tag_string: "newpool:comic") }
          get post_path(@post)

          assert_response :success
          assert_select ".pool-navbar", 0
        end
      end

      context "when the recommend service is enabled" do
        setup do
          @post2 = create(:post)
          RecommenderService.stubs(:enabled?).returns(true)
          RecommenderService.stubs(:available_for_post?).returns(true)
        end

        should "not error out" do
          get_auth post_path(@post), @user
          assert_response :success
        end
      end

      context "in api responses" do
        should "not include restricted attributes" do
          Post.any_instance.stubs(:visible?).returns(false)
          get_auth post_path(@post), @user, as: :json

          assert_response :success
          assert_nil(response.parsed_body["md5"])
          assert_nil(response.parsed_body["file_url"])
        end
      end

      context "with a non-web source" do
        should "render" do
          @post.update!(source: "Blog.")
          get post_path(@post)

          assert_response :success
        end
      end

      should "respect the disable tagged filenames option in the Download link" do
        @user.update!(disable_tagged_filenames: true)
        get_auth post_path(@post), @user

        assert_response :success
        assert_equal("#{@post.md5}.#{@post.file_ext}", response.parsed_body.css("#post-option-download a").attr("download").value)
      end
    end

    context "create action" do
      should "create a post" do
        @post = create_post!(rating: "s", tag_string: "test")

        assert_redirected_to @post
        assert_equal("s", @post.rating)
        assert_equal("test", @post.tag_string)
      end

      # The post page answers not found to a viewer in safe mode for a post
      # rated q or e, so an HTML upload of one goes back to the upload page
      # and says where the post went. The JSON answer is unchanged.
      context "by a member in safe mode" do
        should "send a Questionable upload back to the upload page with a notice" do
          assert_difference("Post.count", 1) do
            @post = create_post!(user: create(:user, enable_safe_mode: true), rating: "q")
          end

          assert_redirected_to new_upload_path
          assert(flash[:notice].start_with?("Uploaded as post ##{@post.id}. Safe mode hides it from you because it is rated Questionable.\n"), flash[:notice])
        end

        should "name the Explicit rating for an account locked by the age check" do
          @post = create_post!(user: create(:user, age_check_pending: true), rating: "e")

          assert_redirected_to new_upload_path
          assert(flash[:notice].start_with?("Uploaded as post ##{@post.id}. Safe mode hides it from you because it is rated Explicit.\n"), flash[:notice])
        end

        should "go to the post as before for a rating safe mode shows" do
          @post = create_post!(user: create(:user, enable_safe_mode: true), rating: "s")

          assert_redirected_to @post
          assert_no_match(/Safe mode/, flash[:notice])
        end

        should "answer a JSON upload with the post as before" do
          user = create(:user, enable_safe_mode: true)
          upload = build(:upload, uploader: user, media_asset_count: 1, status: "completed")
          asset = create(:upload_media_asset, upload: upload, media_asset: build(:media_asset))
          post_auth posts_path(format: :json), user, params: { upload_media_asset_id: asset.id, post: { rating: "e", source: asset.canonical_url, tag_string: "tagme" }}

          assert_response 201
          assert_equal(Post.last.id, response.parsed_body["id"])
        end
      end

      should "keep the original date a sender gives, as exact" do
        @post = create_post!(source_created_at: "2019-03-04T05:06:07Z")

        assert_redirected_to @post
        assert_equal(Time.utc(2019, 3, 4, 5, 6, 7), @post.source_created_at)
        assert_equal("exact", @post.source_created_at_precision)
      end

      should "refuse an original date it cannot read, and make no post" do
        assert_no_difference("Post.count") do
          create_post!(source_created_at: "1551675967")
        end
        assert_response :success
        assert_match(/Fix: send an ISO 8601 time/, flash[:notice])
      end

      should "re-render the upload page if the upload fails" do
        @post = create_post!(rating: "z", tag_string: "tagme")
        assert_response :success
      end

      should "re-render the upload page if the rating is not selected" do
        assert_no_difference("Post.count") do
          @post = create_post!(rating: "", tag_string: "tagme")
        end

        assert_response :success
        assert_equal("Rating not selected", flash[:notice])
      end

      should "re-render the upload page if the parent ID is invalid" do
        @post = create_post!(tag_string: "test parent:999999999")
        assert_response :success
      end

      should "merge the tags and redirect to the original post if the upload is a duplicate of an existing post" do
        media_asset = create(:media_asset)
        post1 = create_post!(rating: "s", tag_string: "post1", media_asset: media_asset)
        post2 = create_post!(rating: "e", tag_string: "post2", media_asset: media_asset)

        assert_redirected_to post1
        assert_equal("post1 post2", post1.reload.tag_string)
        assert_equal("e", post1.rating)
      end

      # The merge is a post save, and the save may refuse: here R2, the jail
      # tag taken off a live post carrying it by someone not the jail. The
      # notice said "merging tags" all the same (review 2026-11-20). The
      # uploader is an admin: a post carrying the jail tag is withheld from
      # a member, whose duplicate is refused before any merge.
      should "say the tags were not merged when the original refuses the merge" do
        media_asset = create(:media_asset)
        post1 = create_post!(rating: "s", tag_string: "post1", media_asset: media_asset)
        post1.update_columns(tag_string: "post1 troll_jail")
        create_post!(user: create(:admin_user), rating: "s", tag_string: "post2 -troll_jail", media_asset: media_asset)

        assert_redirected_to post1
        assert_equal("post1 troll_jail", post1.reload.tag_string)
        assert_match(/\ADuplicate of post ##{post1.id}; tags not merged: /, flash[:notice])
        assert_includes(flash[:notice], Post::JAIL_TAG_CHANGE_REFUSAL)
      end

      should "not let a user remove restricted tags from a duplicate they can't see" do
        Danbooru.config.stubs(:restricted_tags).returns(["restricted_tag"])

        media_asset = create(:media_asset)
        post1 = create_post!(user: create(:gold_user), rating: "s", tag_string: "restricted_tag", media_asset: media_asset)
        create_post!(rating: "g", tag_string: "-restricted_tag", media_asset: media_asset)

        assert_equal("restricted_tag", post1.reload.tag_string)
        assert_equal("s", post1.rating)
      end

      should "not let a user in safe mode change the rating of a duplicate they can't see" do
        media_asset = create(:media_asset)
        post1 = create_post!(rating: "e", tag_string: "post1", media_asset: media_asset)
        create_post!(user: create(:user, enable_safe_mode: true), rating: "g", tag_string: "post2", media_asset: media_asset)

        assert_equal("e", post1.reload.rating)
        assert_equal("post1", post1.tag_string)
      end

      should "not clobber the parent_id of a duplicate" do
        parent_post = create_post!(rating: "s", media_asset: create(:media_asset))
        media_asset = create(:media_asset)
        post1 = create_post!(rating: "s", parent_id: parent_post.id, media_asset: media_asset)
        create_post!(rating: "s", parent_id: nil, media_asset: media_asset)

        assert_redirected_to post1
        assert_equal(parent_post.id, post1.reload.parent_id)
      end

      should "apply metatags to a duplicate" do
        media_asset = create(:media_asset)
        post1 = create_post!(rating: "s", media_asset: media_asset)
        create_post!(rating: "s", tag_string: "fav:me", media_asset: media_asset)

        assert_redirected_to post1
        assert_equal(1, post1.reload.favorites.count)
      end

      should "merge tags if rating was forgotten" do
        media_asset = create(:media_asset)
        post1 = create_post!(rating: "s", tag_string: "post1", media_asset: media_asset)
        create_post!(rating: "", tag_string: "post2", media_asset: media_asset)

        assert_redirected_to post1
        assert_equal("post1 post2", post1.reload.tag_string)
      end

      should "apply the rating from the tags" do
        @post = create_post!(rating: nil, tag_string: "rating:s")

        assert_redirected_to @post
        assert_equal("s", @post.rating)
        assert_equal("tagme", @post.tag_string)
      end

      should "apply the upvote:self metatag" do
        @user = create(:user)
        @post = create_post!(user: @user, tag_string: "test upvote:self")

        assert_redirected_to @post
        assert_equal("test", @post.reload.tag_string)
        assert_equal(true, @post.votes.positive.exists?(user: @user))
      end

      should "set the source" do
        @post = create_post!(source: "https://www.example.com")

        assert_redirected_to @post
        assert_equal("https://www.example.com", @post.source)
      end

      should "autoban the post when it is from a banned artist" do
        artist = create(:artist, is_banned: true)
        @post = create_post!(tag_string: artist.name)

        assert_equal(true, @post.is_banned?)
      end

      should "autoban the post if it is tagged paid_reward" do
        @post = create_post!(tag_string: "paid_reward")
        assert_equal(true, @post.is_banned?)
      end

      should "not create a post when the uploader is upload-limited" do
        @user = create(:user, upload_points: 0)

        @user.upload_limit.upload_slots.times do |n|
          assert_difference("Post.count", 1) do
            travel(n.hour) do
              create_post!(user: @user)
            end
          end
        end

        assert_no_difference("Post.count") do
          create_post!(user: @user)
        end
      end

      should "mark the post as pending for Member users" do
        @post = create_post!(user: create(:user), is_pending: false)
        assert_equal(true, @post.is_pending?)
      end

      should "mark the post as active for users with unrestricted uploads" do
        @post = create_post!(user: create(:contributor_user))
        assert_equal(false, @post.is_pending?)
      end

      should "mark the post as pending for unres users who upload for approval via button" do
        @post = create_post!(user: create(:contributor_user), is_pending: true)
        assert_equal(true, @post.is_pending?)
      end

      should "mark the post as pending for unres users who upload for approval with status:pending metatag" do
        @post = create_post!(user: create(:contributor_user), tag_string: "status:pending")
        assert_equal(true, @post.is_pending?)
      end

      should "not mark the post as pending if status:pending is contained in a source" do
        @post = create_post!(user: create(:contributor_user), tag_string: 'source:"status:pending"')
        assert_equal(false, @post.is_pending?)
      end

      should "create a commentary record if the commentary is present" do
        assert_difference("ArtistCommentary.count", 1) do
          @post = create_post!(
            user: @user,
            artist_commentary: {
              original_title: "original title",
              original_description: "original desc",
              translated_title: "translated title",
              translated_description: "translated desc",
            },
          )
        end

        assert_equal(true, @post.artist_commentary.present?)
        assert_equal("original title", @post.artist_commentary.original_title)
        assert_equal("original desc", @post.artist_commentary.original_description)
        assert_equal("translated title", @post.artist_commentary.translated_title)
        assert_equal("translated desc", @post.artist_commentary.translated_description)
      end

      should "create a commentary record if a single commentary field is present" do
        assert_difference("ArtistCommentary.count", 1) do
          @post = create_post!(
            user: @user,
            artist_commentary: {
              original_title: "title",
            },
          )
        end

        assert_equal(true, @post.artist_commentary.present?)
        assert_equal("title", @post.artist_commentary.original_title)
        assert_equal("", @post.artist_commentary.original_description)
        assert_equal("", @post.artist_commentary.translated_title)
        assert_equal("", @post.artist_commentary.translated_description)
      end

      should "not create a commentary record if the commentary is blank" do
        assert_no_difference("ArtistCommentary.count") do
          @post = create_post!(
            user: @user,
            artist_commentary: {
              original_title: "",
              original_description: "",
              translated_title: "",
              translated_description: "",
            },
          )
        end

        assert_equal(false, @post.artist_commentary.present?)
      end

      should "set the correct source after upload" do
        assert_post_source_equals("https://i.pximg.net/img-original/img/2017/08/18/00/09/21/64476642_p0.jpg", "https://i.pximg.net/img-original/img/2017/08/18/00/09/21/64476642_p0.jpg")
        assert_post_source_equals("https://i.pximg.net/img-original/img/2017/08/18/00/09/21/64476642_p0.jpg", "https://i.pximg.net/img-original/img/2017/08/18/00/09/21/64476642_p0.jpg", "https://www.pixiv.net/en/artworks/64476642")

        assert_post_source_equals("https://pbs.twimg.com/media/DCdZ_FhUIAAYKFN.jpg:orig", "https://pbs.twimg.com/media/DCdZ_FhUIAAYKFN.jpg:orig")
        assert_post_source_equals("https://x.com/noizave/status/875768175136317440", "https://pbs.twimg.com/media/DCdZ_FhUIAAYKFN.jpg:orig", "https://x.com/noizave/status/875768175136317440")

        assert_post_source_equals("https://noizave.tumblr.com/post/162206271767", "https://media.tumblr.com/3bbfcbf075ddf969c996641b264086fd/tumblr_os2buiIOt51wsfqepo1_1280.png")

        assert_post_source_equals(
          "https://images-wixmp-ed30a86b8c4ca887773594c2.wixmp.com/intermediary/f/8b472d70-a0d6-41b5-9a66-c35687090acc/d23jbr4-8a06af02-70cb-46da-8a96-42a6ba73cdb4.jpg/v1/fill/w_786,h_1017,q_70,strp/silverhawks_quicksilver_by_edsfox_d23jbr4-pre.jpg",
          "https://images-wixmp-ed30a86b8c4ca887773594c2.wixmp.com/intermediary/f/8b472d70-a0d6-41b5-9a66-c35687090acc/d23jbr4-8a06af02-70cb-46da-8a96-42a6ba73cdb4.jpg/v1/fill/w_786,h_1017,q_70,strp/silverhawks_quicksilver_by_edsfox_d23jbr4-pre.jpg",
        )

        assert_post_source_equals(
          "https://images-wixmp-ed30a86b8c4ca887773594c2.wixmp.com/intermediary/f/8b472d70-a0d6-41b5-9a66-c35687090acc/d23jbr4-8a06af02-70cb-46da-8a96-42a6ba73cdb4.jpg/v1/fill/w_786,h_1017,q_70,strp/silverhawks_quicksilver_by_edsfox_d23jbr4-pre.jpg",
          "https://images-wixmp-ed30a86b8c4ca887773594c2.wixmp.com/intermediary/f/8b472d70-a0d6-41b5-9a66-c35687090acc/d23jbr4-8a06af02-70cb-46da-8a96-42a6ba73cdb4.jpg/v1/fill/w_786,h_1017,q_70,strp/silverhawks_quicksilver_by_edsfox_d23jbr4-pre.jpg",
          "https://www.deviantart.com/edsfox/art/Silverhawks-Quicksilver-126872896",
        )

        assert_post_source_equals("https://cdna.artstation.com/p/assets/images/images/000/705/368/large/jey-rain-one1.jpg?1443931773", "https://cdna.artstation.com/p/assets/images/images/000/705/368/large/jey-rain-one1.jpg?1443931773")

        assert_post_source_equals("https://i0.hdslb.com/bfs/album/669c0974a2a7508cbbb60b185eddaa0ccf8c5b7a.jpg", "https://i0.hdslb.com/bfs/album/669c0974a2a7508cbbb60b185eddaa0ccf8c5b7a.jpg")
        assert_post_source_equals("https://h.bilibili.com/83341894", "https://i0.hdslb.com/bfs/album/669c0974a2a7508cbbb60b185eddaa0ccf8c5b7a.jpg", "https://h.bilibili.com/83341894")

        assert_post_source_equals("https://i0.hdslb.com/bfs/new_dyn/675526fd8baa2f75d7ea0e7ea957bc0811742550.jpg", "https://i0.hdslb.com/bfs/new_dyn/675526fd8baa2f75d7ea0e7ea957bc0811742550.jpg")
        assert_post_source_equals("https://www.bilibili.com/opus/686082748803186697", "https://i0.hdslb.com/bfs/new_dyn/675526fd8baa2f75d7ea0e7ea957bc0811742550.jpg", "https://t.bilibili.com/686082748803186697")

        assert_post_source_equals("https://i.4cdn.org/vt/1745613423284732.jpg", "https://i.4cdn.org/vt/1745613423284732.jpg")
        assert_post_source_equals("https://boards.4chan.org/vt/thread/99394683#p99394683", "https://i.4cdn.org/vt/1745613423284732.jpg", "https://boards.4chan.org/vt/thread/99394683")
      end

      should "not normalize source URLs to NFC form" do
        # ブ = U+30D5 U+3099 ('KATAKANA LETTER HU', 'COMBINING KATAKANA-HIRAGANA VOICED SOUND MARK')
        source = "https://tuyu-official.jp/wp/wp-content/uploads/2022/09/雨模様［サブスクジャケット］.jpeg"
        assert_post_source_equals(source, source)
      end

      context "when Danbooru.config.new_uploader_blocked_ai_tags is set" do
        setup do
          @user = create(:user)
          @media_asset = create(:media_asset)
          @media_asset.ai_tags.create!(tag: create(:tag, name: "touhou"), score: 90)
        end

        should "not create a post when the post is blocked" do
          Danbooru.config.stubs(:new_uploader_blocked_ai_tags).returns("touhou,>80%")

          assert_no_difference("Post.count") do
            create_post!(user: @user, media_asset: @media_asset)
          end
        end

        should "create a post when the post is not blocked" do
          Danbooru.config.stubs(:new_uploader_blocked_ai_tags).returns("touhou,>95%")

          assert_difference("Post.count", 1) do
            create_post!(user: @user, media_asset: @media_asset)
          end
        end
      end
    end

    context "update action" do
      should "redirect to the post on success" do
        put_auth post_path(@post), @user, params: { post: { tag_string: "bbb" }}
        assert_redirected_to post_path(@post)

        @post.reload
        assert_equal("bbb", @post.tag_string)
      end

      should "not overflow the session cookie when adding many new tags" do
        tags = 40.times.map { |i| "tag#{i}_#{"a" * 150}" }.join(" ")
        put_auth post_path(@post), @user, params: { post: { tag_string: "bbb #{tags}" }}
        assert_redirected_to post_path(@post)
      end

      should "not overflow the session cookie when adding a very long tag" do
        put_auth post_path(@post), @user, params: { post: { tag_string: "bbb #{"a" * 2000}" }}
        assert_redirected_to post_path(@post)
        assert_equal("bbb", @post.reload.tag_string)
      end

      should "ignore restricted params" do
        put_auth post_path(@post), @user, params: { post: { last_noted_at: 1.minute.ago }}
        assert_nil(@post.reload.last_noted_at)
      end

      should "not allow unprivileged users to update restricted posts" do
        as(@user) { @post.update!(is_banned: true) }
        put_auth post_path(@post), @user, params: { post: { tag_string: "blah" }}
        assert_response 403
        assert_not_equal("blah", @post.reload.tag_string)
      end

      should "not allow unverified users to update posts" do
        put_auth post_path(@post), create(:restricted_user), params: { post: { tag_string: "blah" }}
        assert_response 403
        assert_not_equal("blah", @post.reload.tag_string)
      end

      should "not raise an exception on validation error" do
        put_auth post_path(@post), @user, params: { post: { parent_id: @post.id }}
        assert_redirected_to post_path(@post)

        assert_nil(@post.parent_id)
      end
    end

    context "destroy action" do
      setup do
        @approver = create(:approver)
      end

      should "delete the post" do
        delete_auth post_path(@post), @approver, params: { commit: "Delete", post: { reason: "test" }}

        assert_redirected_to @post
        assert_equal(true, @post.reload.is_deleted?)
        assert_equal("test", @post.flags.last.reason)
      end

      should "delete the post if the post is currently flagged" do
        create(:post_flag, post: @post, reason: "blah")
        delete_auth post_path(@post), @approver, params: { commit: "Delete", post: { reason: "test" }}

        assert_redirected_to @post
        assert_equal(true, @post.reload.is_deleted?)
        assert_equal("blah", @post.flags.first.reason)
        assert_equal("test", @post.flags.last.reason)
        assert_equal(2, @post.flags.count)
      end

      should "delete the post even if the deleter has flagged the post previously" do
        create(:post_flag, post: @post, creator: @approver, created_at: 7.days.ago, status: "rejected", reason: "blah")
        delete_auth post_path(@post), @approver, params: { commit: "Delete", post: { reason: "test" }}

        assert_redirected_to @post
        assert_equal(true, @post.reload.is_deleted?)
        assert_equal("blah", @post.flags.first.reason)
        assert_equal("test", @post.flags.last.reason)
        assert_equal(2, @post.flags.count)
      end

      should "not delete the post if the post is already deleted" do
        delete_auth post_path(@post), @user, params: { commit: "Delete" }

        assert_response 403
        assert_equal(false, @post.is_deleted?)
        assert_equal(0, @post.flags.count)
      end

      should "not delete the post if the user is unauthorized" do
        delete_auth post_path(@post), @user, params: { commit: "Delete" }

        assert_response 403
        assert_equal(false, @post.is_deleted?)
        assert_equal(0, @post.flags.count)
      end

      should "not allow banned approvers to delete the post" do
        @banned_approver = create(:banned_user, level: User::Levels::APPROVER)
        delete_auth post_path(@post), @banned_approver, params: { commit: "Delete", post: { reason: "test" }}

        assert_response 403
        assert_equal(false, @post.reload.is_deleted?)
      end

      should "render the delete post dialog for an xhr request" do
        delete_auth post_path(@post), @approver, xhr: true

        assert_response :success
        assert_equal(false, @post.is_deleted?)
      end
    end

    context "revert action" do
      setup do
        PostVersion.sqs_service.stubs(:merge?).returns(false)
        as(@user) { @post.update(tag_string: "zzz") }
      end

      should "work" do
        @version = @post.versions.first
        assert_equal("aaaa", @version.tags)
        put_auth revert_post_path(@post), @user, params: { version_id: @version.id }
        assert_redirected_to post_path(@post)
        @post.reload
        assert_equal("aaaa", @post.tag_string)
      end

      should "not allow reverting to a previous version of another post" do
        @post2 = as(@user) { create(:post, uploader_id: @user.id, tag_string: "herp") }

        put_auth revert_post_path(@post), @user, params: { version_id: @post2.versions.first.id }
        @post.reload
        assert_not_equal(@post.tag_string, @post2.tag_string)
        assert_response :missing
      end
    end

    # Fork: BUR review 2026-10-19, M2. A creator's private prompt tag the
    # posting bot leaked into tag_string, taken off it by
    # FourierPrivateTagCleanup (the F-B10 fixture). Reverting to a version
    # from before the cleanup would publish it again under the member's name
    # -- a member who cannot even see what they restored, since history
    # withholds it. Typing the tag by hand stays a person's own choice.
    context "revert action, for a creator's private tag the posting bot leaked" do
      setup do
        @tunnel = create(:builder_user, name: "tunnel")
        @admin = create(:admin_user)
        @member = create(:user)
        @creator = create(:user)
        as(@tunnel) { @leaked = create(:post, uploader: @tunnel, tag_string: "41chan_alice landscape secret_prompt_tag") }
        FourierTagSource.record_partition!(@leaked, { creator: %w[secret_prompt_tag], auto: %w[landscape] }, @tunnel)
        FourierPostCreator.create!(post: @leaked, mxid: "@alice:41chan.net", recorded_by: @tunnel.id)
        FourierPrivateTagCleanup.apply!(FourierPrivateTagCleanup.plan, user: @admin)
        @leaked.reload
        assert_equal("41chan_alice landscape", @leaked.tag_string, "fixture: the cleanup took it off the public list")
        @bot_version = @leaked.versions.order(:version).first
      end

      should "refuse a member's revert that would put a creator's private tag back" do
        put_auth revert_post_path(@leaked, format: :json), @member, params: { version_id: @bot_version.id }

        assert_response 422
        assert_equal("41chan_alice landscape", @leaked.reload.tag_string)
        assert_equal("This version would put back 1 tag(s) only the post's creator may publish; add any tag you mean by hand.", response.parsed_body["message"])
        assert_not_includes(response.body, "secret_prompt_tag")
      end

      # The private row is looked up under the name the restored tag LANDS
      # as: an alias moved the tag and its row (TagMover), so the version
      # holds the old name and the post's row the new one.
      should "refuse a member's revert after an alias moved the leaked tag and the cleanup took it off" do
        as(@tunnel) { @moved = create(:post, uploader: @tunnel, tag_string: "41chan_alice landscape leaked_term") }
        FourierTagSource.record_partition!(@moved, { creator: %w[leaked_term], auto: %w[landscape] }, @tunnel)
        FourierPostCreator.create!(post: @moved, mxid: "@alice:41chan.net", recorded_by: @tunnel.id)
        TagAlias.approve!(antecedent_name: "leaked_term", consequent_name: "moved_term", approver: @admin)
        assert(FourierTagSource.exists?(post_id: @moved.id, tag: "moved_term", public: false), "fixture: the alias moved the private row")
        FourierPrivateTagCleanup.apply!(FourierPrivateTagCleanup.plan, user: @admin)
        assert_equal("41chan_alice landscape", @moved.reload.tag_string, "fixture: the cleanup took the moved tag off")

        put_auth revert_post_path(@moved, format: :json), @member, params: { version_id: @moved.versions.order(:version).first.id }

        assert_response 422
        assert_equal("41chan_alice landscape", @moved.reload.tag_string)
      end

      should "refuse it to an admin too: no admin bypass" do
        put_auth revert_post_path(@leaked, format: :json), @admin, params: { version_id: @bot_version.id }

        assert_response 422
        assert_equal("41chan_alice landscape", @leaked.reload.tag_string)
      end

      should "let the creator revert it" do
        put_auth revert_post_path(@leaked), @creator, params: { version_id: @bot_version.id }, headers: { "X-Fourier-Identity" => "@alice:41chan.net" }

        assert_redirected_to post_path(@leaked)
        assert_includes(@leaked.reload.tag_array, "secret_prompt_tag")
      end

      should "let a member type the tag by hand, and revert to the version where a person did" do
        put_auth post_path(@leaked), @member, params: { post: { old_tag_string: @leaked.tag_string, tag_string: "41chan_alice landscape secret_prompt_tag" }}
        assert_includes(@leaked.reload.tag_array, "secret_prompt_tag", "typed by hand")
        typed = @leaked.versions.order(:version).last
        as(@admin) { @leaked.update!(tag_string: "41chan_alice landscape") }

        put_auth revert_post_path(@leaked), create(:user), params: { version_id: typed.id }

        assert_redirected_to post_path(@leaked)
        assert_includes(@leaked.reload.tag_array, "secret_prompt_tag")
      end

      should "leave an ordinary revert alone" do
        as(@member) { @leaked.update!(tag_string: "41chan_alice landscape sky") }
        put_auth revert_post_path(@leaked), create(:user), params: { version_id: @leaked.versions.order(:version).second.id }

        assert_redirected_to post_path(@leaked)
        assert_equal("41chan_alice landscape", @leaked.reload.tag_string)
      end
    end

    context "copy_notes action" do
      setup do
        as(@user) do
          @src = create(:post, image_width: 100, image_height: 100, tag_string: "translated partially_translated", has_embedded_notes: true)
          @dst = create(:post, image_width: 200, image_height: 200, tag_string: "translation_request")
          create(:note, post: @src, x: 10, y: 10, width: 10, height: 10, body: "test")
          create(:note, post: @src, x: 10, y: 10, width: 10, height: 10, body: "deleted", is_active: false)
        end
      end

      should "copy notes and tags" do
        put_auth copy_notes_post_path(@src), @user, params: { other_post_id: @dst.id }
        assert_response :success

        assert_equal(1, @dst.reload.notes.active.length)
        assert_equal(true, @dst.has_embedded_notes)
        assert_equal("lowres partially_translated translated", @dst.tag_string)
      end

      should "copy notes from a banned post" do
        @src.update!(is_banned: true)
        put_auth copy_notes_post_path(@src), @user, params: { other_post_id: @dst.id }

        assert_response :success
        assert_equal(1, @dst.reload.notes.active.length)
      end

      should "rescale notes" do
        put_auth copy_notes_post_path(@src), @user, params: { other_post_id: @dst.id }
        assert_response :success

        note = @dst.notes.active.first
        assert_equal([20, 20, 20, 20], [note.x, note.y, note.width, note.height])
      end
    end

    context "mark_as_translated action" do
      should "mark the post as translated" do
        put_auth mark_as_translated_post_path(@post), @user, params: { post: { check_translation: false, partially_translated: false }}
        assert_redirected_to @post
        assert(@post.reload.has_tag?("translated"))
      end
    end
  end
end
