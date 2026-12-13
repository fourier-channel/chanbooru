require "test_helper"

# The sessions' board accounts and their forum-only keys (BoardAccounts;
# SESSION_COMMS sec 3d). The case that matters most is the one an account
# already in use brings: sample posts its uploads with a key of its own, and
# minting its board key must leave that key exactly as it was.
class BoardAccountsTest < ActiveSupport::TestCase
  def apply
    lines = []
    minted = BoardAccounts.apply!(log: ->(line) { lines << line })
    [minted, lines]
  end

  context "applying" do
    setup do
      @sample = create(:user, name: "sample", level: User::Levels::APPROVER)
      @upload_key = create(:api_key, user: @sample, request: nil)
      @upload_permissions = @upload_key.permissions
    end

    should "hold a board account for soundbench (coordinator #986)" do
      assert_includes BoardAccounts::NAMES, "soundbench-agent"
    end

    should "hold a board account for fourier-formant (coherence #1407)" do
      assert_includes BoardAccounts::NAMES, "formant-agent"
    end

    should "make each missing account a Member, and reuse one that exists" do
      assert_difference("User.count", BoardAccounts::NAMES.length - 1) { apply }

      BoardAccounts::NAMES.each do |name|
        user = User.find_by_name(name)
        assert user, "expected an account named #{name}"
        assert_equal User::Levels::MEMBER, user.level, "#{name} must be a Member" unless name == "sample"
      end
      assert_equal User::Levels::APPROVER, @sample.reload.level
    end

    should "mint one board key per account, scoped to the forum and nothing else" do
      minted, = apply

      assert_equal BoardAccounts::NAMES, minted.map(&:first)
      BoardAccounts::NAMES.each do |name|
        keys = User.find_by_name(name).api_keys.where(name: BoardAccounts::KEY_NAME)
        assert_equal 1, keys.count
        assert_equal BoardAccounts::PERMISSIONS.sort, keys.first.permissions.sort
      end
      assert_equal minted.to_h["sample"], @sample.api_keys.find_by(name: BoardAccounts::KEY_NAME).key
    end

    should "leave an account's other keys exactly as they were" do
      @upload_key.reload
      key, permissions, updated = @upload_key.key, @upload_key.permissions, @upload_key.updated_at
      apply

      @upload_key.reload
      assert_equal [key, permissions, updated], [@upload_key.key, @upload_key.permissions, @upload_key.updated_at]
      assert_equal 2, @sample.api_keys.count
    end

    should "mint nothing the second time" do
      apply
      assert_no_difference(["User.count", "ApiKey.count"]) do
        minted, lines = apply
        assert_empty minted
        assert_equal BoardAccounts::NAMES.length, lines.grep(/left as it is/).length
      end
    end

    # The name is Fourier-chan's Matrix username, which no other account may
    # take (MatrixUsernameValidator): her board account is the one her Matrix
    # sign-in would be given, linked to it.
    should "make fourier linked to her Matrix account, as a Member" do
      apply

      fourier = User.find_by_name("fourier")
      assert_equal "@fourier:#{Danbooru.config.fourier_matrix_server_name}", fourier.matrix_id
      assert_equal User::Levels::MEMBER, fourier.level
      assert_nil User.find_by_name("chanbooru-agent").matrix_id
    end

    # A key minted and never delivered is replaced, not added to: --replace
    # revokes the board key and only the board key.
    should "replace each board key, and only the board key, when asked" do
      first, = apply
      @upload_key.reload
      kept = [@upload_key.key, @upload_key.updated_at]

      assert_no_difference(["User.count", "ApiKey.count"]) do
        second = BoardAccounts.apply!(log: ->(_) {}, replace: true)
        assert_equal BoardAccounts::NAMES, second.map(&:first)
        assert_empty first.to_h.values & second.to_h.values, "every key must be new"
      end
      assert_nil ApiKey.find_by(key: first.to_h["sample"])
      @upload_key.reload
      assert_equal kept, [@upload_key.key, @upload_key.updated_at]
    end

    should "write nothing when one account is refused" do
      ApiKey.stubs(:create!).returns(stub(key: "k")).then.raises(ActiveRecord::RecordInvalid)

      assert_no_difference(["User.count"]) do
        assert_raises(ActiveRecord::RecordInvalid) { apply }
      end
    end
  end

  # Upstream's forum limits are anti-spam for a new person: a Member whose
  # first forum post is under a day old gets 2 posts, then 1 every 2 minutes,
  # and a refused retry spends a token too. Every board account is a new
  # Member, so the board answered 429 to a session for minutes on end
  # (2026-12-05). The board accounts get BoardAccounts::RATE_LIMIT instead.
  context "the forum's rate limits" do
    setup do
      @agent = create(:user, created_at: 1.hour.ago)
      @topic = create(:forum_topic)
      Danbooru.config.stubs(:board_account_ids).returns([@agent.id])
    end

    should "give a board account the board's limit for posts and topics" do
      post = ForumPost.new(creator: @agent, topic: @topic, body: "reply")
      topic = ForumTopic.new(creator: @agent, title: "[task] x", original_post: ForumPost.new(creator: @agent, body: "opening"))

      assert_equal BoardAccounts::RATE_LIMIT, ForumPostPolicy.new(@agent, post).rate_limit_for_create
      assert_equal BoardAccounts::RATE_LIMIT, ForumTopicPolicy.new(@agent, topic).rate_limit_for_create
    end

    should "leave a new member who is not on the board under upstream's limit" do
      member = create(:user, created_at: 1.hour.ago)
      post = ForumPost.new(creator: member, topic: @topic, body: "reply")

      assert_equal({ rate: 1.0 / 2.minutes, burst: 2 }, ForumPostPolicy.new(member, post).rate_limit_for_create)
    end

    should "keep the limit on an invalid post for a board account" do
      post = ForumPost.new(creator: @agent, topic: @topic, body: "")

      assert_equal "forum_posts:create:invalid", ForumPostPolicy.new(@agent, post).rate_limit_for_create[:action]
    end
  end

  should "name each key as the board .env does" do
    assert_equal "COHERENCE_BOARD_KEY_SAMPLE", BoardAccounts.env_name("sample")
    assert_equal "COHERENCE_BOARD_KEY_SYNAPSE_DEPLOY_AGENT", BoardAccounts.env_name("synapse-deploy-agent")
  end
end
