require "test_helper"

class IqdbQueriesControllerTest < ActionDispatch::IntegrationTest
  context "The iqdb controller" do
    setup do
      @user = create(:user)
      @post = as(@user) { create(:post) }
    end

    context "show action" do
      should "be rate limited" do
        Danbooru.config.stubs(:rate_limits_enabled?).returns(true)
        # Fork: frozen, as in autocomplete_controller_test.rb: an empty limit is not
        # limited once it refills one point, and the sign-in can take that long.
        freeze_time
        create(:rate_limit, action: "iqdb_queries:show", key: @user.cache_key, limited: true)

        get_auth iqdb_queries_path, @user, params: { post_id: @post.id }

        assert_response 429
      end

      should "rate limit the create action" do
        Danbooru.config.stubs(:rate_limits_enabled?).returns(true)
        # Fork: frozen, as in autocomplete_controller_test.rb: an empty limit is not
        # limited once it refills one point, and the sign-in can take that long.
        freeze_time
        create(:rate_limit, action: "iqdb_queries:create", key: @user.cache_key, limited: true)

        post_auth iqdb_queries_path(format: :json), @user, params: { search: { post_id: @post.id }}

        assert_response 429
      end

      context "with a url parameter" do
        should "use the URL as-is for an image URL" do
          mock_iqdb_matches([{ post_id: @post.id, score: 95.0 }])

          get_auth iqdb_queries_path, @user, as: :javascript, params: { url: "https://bsky.social/xrpc/com.atproto.sync.getBlob?did=did:plc:3jogsxcisdcdzwjobhxbav2w&cid=bafkreiawa4vn5k37h2mlpwuhaqmeog3hsfe3z47iot7reqxjlff6juyge4" }

          assert_response :success
          assert_select("#post_#{@post.id}")
        end

        context "for a page URL that has a single image" do
          should "download the image from the page" do
            mock_iqdb_matches([{ post_id: @post.id, score: 95.0 }])

            get_auth iqdb_queries_path, @user, as: :javascript, params: { url: "https://bsky.app/profile/ixy.bsky.social/post/3kkvo4d4jd32g" }

            assert_response :success
            assert_select("#post_#{@post.id}")
          end
        end

        should "return an error if the url has multiple images" do
          skip "Twitter credentials not available" unless Source::Extractor::Twitter.enabled?

          mock_iqdb_matches([])
          get_auth iqdb_queries_path, @user, params: { url: "https://twitter.com/fatfatpankocat/status/1763401033680576982" }

          assert_response :success
          assert_select ".post-gallery", /No posts found/
          assert_select "#notice", /.* has multiple images/
        end

        should "return an error if the url doesn't have any images" do
          skip "Twitter credentials not available" unless Source::Extractor::Twitter.enabled?

          mock_iqdb_matches([])
          get_auth iqdb_queries_path, @user, params: { url: "https://twitter.com/dril/status/384408932061417472" }

          assert_response :success
          assert_select ".post-gallery", /No posts found/
          assert_select "#notice", /.* has no images/
        end

        should "return an error if the url points to a prohibited IP" do
          get_auth iqdb_queries_path, @user, as: :javascript, params: { url: "http://0.0.0.0/test.jpg" }

          assert_response :success
          assert_select ".post-gallery", /No posts found/
          assert_select "#notice", /failed with code 591/
        end

        should "return an error if the url is not a valid absolute url" do
          get_auth iqdb_queries_path, @user, as: :javascript, params: { url: "/test.jpg" }

          assert_response :success
          assert_select ".post-gallery", /No posts found/
          assert_select "#notice", /is an invalid URL/
        end
      end

      context "with a post_id parameter" do
        should "render a response" do
          @matches = [{ post_id: @post.id, score: 95.0 }]
          mock_iqdb_matches(@matches)

          # Make the call to `@post.file(:preview)` work.
          Post.any_instance.stubs(:file).returns(File.open("test/files/jpg/test.jpg"))

          get_auth iqdb_queries_path, @user, params: { post_id: @post.id }

          assert_response :success
          assert_select("#post_#{@post.id}")
        end

        should "not search for a post the user can't see" do
          @post.update_columns(is_banned: true) # rubocop:disable Rails/SkipsModelValidations
          IqdbClient.any_instance.expects(:query_file).never

          get_auth iqdb_queries_path, @user, params: { post_id: @post.id }

          assert_response 404
        end
      end

      context "with a media_asset_id parameter" do
        should "not search for a media asset the user can't see" do
          @post.update_columns(is_banned: true) # rubocop:disable Rails/SkipsModelValidations
          IqdbClient.any_instance.expects(:query_file).never

          get_auth iqdb_queries_path, @user, params: { media_asset_id: @post.media_asset.id }

          assert_response 404
        end
      end

      context "with a file parameter" do
        should "render a response" do
          @matches = [{ post_id: @post.id, score: 90.0 }]
          mock_iqdb_matches(@matches)

          file = Rack::Test::UploadedFile.new("test/files/jpg/test.jpg")
          post_auth iqdb_queries_path(format: :json), @user, params: { search: { file: file }}

          assert_response :success
          assert_equal([{ post_id: @post.id, score: 81.0, post: as(@user) { @post.as_json }}.with_indifferent_access], response.parsed_body)
        end

        # Fork: IQDB answers a negative score for an unrelated image. Squared, it
        # became a "match" far above 100 (coordinator #3157).
        should "score an unrelated image (negative IQDB score) as 0 and leave a positive score unchanged" do
          @other = as(@user) { create(:post) }
          mock_iqdb_matches([{ post_id: @post.id, score: 90.0 }, { post_id: @other.id, score: -223.29 }])

          file = Rack::Test::UploadedFile.new("test/files/jpg/test.jpg")
          post_auth iqdb_queries_path(format: :json), @user, params: { search: { file: file }}

          assert_response :success
          assert_equal({ @post.id => 81.0, @other.id => 0.0 }, response.parsed_body.to_h { |m| [m["post_id"], m["score"]] })
          assert_equal([@post.id, @other.id], response.parsed_body.pluck("post_id"))
        end

        should "fail for an image that is too large before decoding it" do
          MediaFile::Image.any_instance.stubs(:dimensions).returns([50_000, 50_000])
          MediaFile::Image.any_instance.expects(:preview!).never
          IqdbClient.any_instance.expects(:request).never

          file = Rack::Test::UploadedFile.new("test/files/png/test.png")
          post_auth iqdb_queries_path, @user, params: { search: { file: file }}

          assert_response :success
          assert_select "#notice", /Image resolution is too large/
        end

        should "fail for a corrupt image" do
          IqdbClient.any_instance.expects(:request).never

          file = Rack::Test::UploadedFile.new("test/files/png/test-corrupt.png")
          post_auth iqdb_queries_path, @user, params: { search: { file: file }}

          assert_response :success
          assert_select "#notice", /File is corrupt/
        end

        # Fork: a search by file takes still images only, so an ugoira is refused before it is opened as one.
        should "fail for an ugoira without extracting it" do
          Danbooru::Archive.any_instance.expects(:extract!).never
          IqdbClient.any_instance.expects(:request).never

          file = Rack::Test::UploadedFile.new("test/files/ugoira/ugoira-compressed.zip")
          post_auth iqdb_queries_path, @user, params: { search: { file: file }}

          assert_response :success
          assert_select "#notice", /Search by a still image/
        end

        should "refuse a video without probing or decoding it" do
          MediaAsset.expects(:validate_media_file!).never
          MediaFile::Video.any_instance.expects(:preview!).never
          IqdbClient.any_instance.expects(:request).never

          file = Rack::Test::UploadedFile.new("test/files/mp4/test-300x300.mp4")
          post_auth iqdb_queries_path, @user, params: { search: { file: file }}

          assert_response :success
          assert_select "#notice", /Search by a still image/
        end

        should "refuse a file over the size limit before opening it" do
          assert_equal(10.megabytes, IqdbClient::MAX_QUERY_FILE_SIZE)
          MediaFile.expects(:open).never
          IqdbClient.any_instance.expects(:request).never

          Tempfile.create(["iqdb-large", ".jpg"]) do |large|
            large.truncate(IqdbClient::MAX_QUERY_FILE_SIZE + 1)
            post_auth iqdb_queries_path, @user, params: { search: { file: Rack::Test::UploadedFile.new(large.path, "image/jpeg") }}
          end

          assert_response :success
          assert_select "#notice", /File is too large to search by/
        end

        should "use its own smaller rate limit, apart from searches by post" do
          Danbooru.config.stubs(:rate_limits_enabled?).returns(true)
          freeze_time
          mock_iqdb_matches([{ post_id: @post.id, score: 90.0 }])

          statuses = 4.times.map do
            post_auth iqdb_queries_path(format: :json), @user, params: { search: { file: Rack::Test::UploadedFile.new("test/files/jpg/test.jpg") }}
            response.status
          end
          assert_equal([201, 201, 201, 429], statuses)

          Post.any_instance.stubs(:file).returns(File.open("test/files/jpg/test.jpg"))
          post_auth iqdb_queries_path(format: :json), @user, params: { search: { post_id: @post.id }}
          assert_response :success
        end
      end
    end
  end
end
