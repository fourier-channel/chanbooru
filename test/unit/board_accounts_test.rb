require "test_helper"
require "open3"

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

  # bin/chanbooru-deploy's root_file_check, run alone, as the deploy asks it
  # about the board's list. Class level: a `def` inside a context is not on
  # the object a `should` block runs against.
  def board_list_check(path)
    source = Rails.root.join("bin/chanbooru-deploy").read[/^root_file_check\(\) \{\n.*?^\}\n/m]
    assert source, "bin/chanbooru-deploy has no root_file_check function"
    out, err, status = Open3.capture3("bash", "-c", "#{source}\nroot_file_check \"$1\" \"the board's account list\" \"fix: write it as root\"", "bash", path)
    assert_empty err
    [status.exitstatus, out]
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

    should "hold a board account for fourier-scramble (#5013)" do
      assert_includes BoardAccounts::NAMES, "scramble-agent"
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

    # Only sample and tunnel are real accounts reused on purpose. Any other
    # name's account is made here, and so holds its board key; one that exists
    # without it is someone else's, and is never given a key or a place on
    # the board's list.
    should "refuse an account of a board name it did not make, writing nothing" do
      stranger = create(:user, name: "domain-agent")

      assert_no_difference(["User.count", "ApiKey.count"]) do
        error = assert_raises(BoardAccounts::Refused) { apply }
        assert_match(/domain-agent \(##{stranger.id}\)/, error.message)
        assert_match(/site owner/, error.message)
      end
      assert_empty stranger.api_keys
    end

    # fourier is the one name made linked to a Matrix account; a stranger's
    # account of that name is still not hers until it holds the board key.
    should "refuse a stranger's account named fourier, writing nothing" do
      stranger = create(:user, name: "fourier")

      assert_no_difference(["User.count", "ApiKey.count"]) do
        error = assert_raises(BoardAccounts::Refused) { apply }
        assert_match(/fourier \(##{stranger.id}\)/, error.message)
      end
      assert_empty stranger.api_keys
      assert_nil stranger.reload.matrix_id
    end

    # Only a key named KEY_NAME shows apply! made the account; a stranger's
    # own key under any other name proves nothing.
    should "refuse a stranger's account that holds a key under another name, writing nothing" do
      stranger = create(:user, name: "domain-agent")
      own = create(:api_key, user: stranger, name: "uploads", request: nil)

      assert_no_difference(["User.count", "ApiKey.count"]) do
        error = assert_raises(BoardAccounts::Refused) { apply }
        assert_match(/domain-agent \(##{stranger.id}\)/, error.message)
      end
      assert_equal [own.id], stranger.api_keys.reload.map(&:id)
    end

    should "reuse tunnel's own account, as it does sample's" do
      tunnel = create(:user, name: "tunnel", level: User::Levels::CONTRIBUTOR)

      minted, = apply
      assert_includes minted.map(&:first), "tunnel"
      assert_equal 1, tunnel.api_keys.where(name: BoardAccounts::KEY_NAME).count
    end

    should "keep every board name off signups and members' renames" do
      BoardAccounts::NAMES.each { |name| assert_includes User.pinned_names, name }

      signup = User.new(name: "domain-agent", password: "password", password_confirmation: "password")
      assert_not signup.valid?(:signup)
      assert_match(/reserved .*the coding sessions' board/, signup.errors[:name].join)

      member = create(:member_user)
      rename = UserNameChangeRequest.new(user: member, updater: member, original_name: member.name, desired_name: "domain-agent")
      assert_not rename.valid?
      assert_match(/a board account/, rename.errors[:base].join)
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
      BoardAccounts.stubs(:ids).returns([@agent.id])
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

  # Who is on the board is a file on the box, re-read live (Developer,
  # 2026-12-19, coordinator #2452): adding an account needs no restart, and
  # the list is never in the database, so nothing in the app can widen it.
  context "the board's account list" do
    setup do
      @dir = Dir.mktmpdir("board-accounts")
      @path = File.join(@dir, "board_accounts")
      BoardAccounts.stubs(:file).returns(@path)
      BoardAccounts.reset!
    end

    teardown do
      BoardAccounts.reset!
      FileUtils.rm_rf(@dir)
    end

    should "read one id per line, skipping blank lines and comments" do
      File.write(@path, "# the sessions' board\n12\n\n426  # formant-agent\n")

      assert_equal [12, 426], BoardAccounts.ids
    end

    should "see an edit to the file without a reload" do
      File.write(@path, "12\n")
      assert_equal [12], BoardAccounts.ids

      File.write(@path, "12\n426\n")
      assert_equal [12, 426], BoardAccounts.ids, "an appended id is seen on the next check"

      replacement = File.join(@dir, "board_accounts.new")
      File.write(replacement, "13\n426\n")
      File.rename(replacement, @path)
      assert_equal [13, 426], BoardAccounts.ids, "a same-size file saved by rename is seen too"
    end

    # fourier-sampling #2515: an in-place write of the same length inside one
    # timestamp tick leaves size, mtime and inode as they were.
    should "see a same-length edit in place that leaves the file's stamp as it was" do
      File.write(@path, "12\n")
      assert_equal [12], BoardAccounts.ids
      before = File.stat(@path)
      File.write(@path, "13\n")
      File.utime(before.atime, before.mtime, @path)
      after = File.stat(@path)
      assert_equal [before.size, before.mtime, before.ino], [after.size, after.mtime, after.ino], "fixture: the stamp did not move"

      assert_equal [13], BoardAccounts.ids
    end

    should "admit nobody when the file is missing" do
      Rails.logger.expects(:error).never

      assert_equal [], BoardAccounts.ids
      assert_not BoardAccounts.on_the_board?(create(:user))
    end

    should "refuse every account on a malformed line, and log it once with its fix" do
      File.write(@path, "12\nformant-agent\n426\n")
      Rails.logger.expects(:error).with(regexp_matches(/board_accounts line 2 is not an account id.*Fix:/)).once

      assert_equal [], BoardAccounts.ids, "a bad line refuses all, never the ids around it"
      assert_equal [], BoardAccounts.ids, "and stays refused, logged once for this version of the file"
    end

    should "admit again once a malformed file is fixed" do
      File.write(@path, "12\n4 26\n")
      Rails.logger.stubs(:error)
      assert_equal [], BoardAccounts.ids

      File.write(@path, "12\n426\n13\n")
      assert_equal [12, 426, 13], BoardAccounts.ids
    end

    should "refuse every account when the file cannot be read, and name the fix" do
      File.write(@path, "12\n")
      File.stubs(:binread).with(@path).raises(Errno::EACCES)
      Rails.logger.expects(:error).with(regexp_matches(/board_accounts cannot be read \(EACCES\).*Fix:/)).once

      assert_equal [], BoardAccounts.ids
    end

    should "decide on_the_board? by the file" do
      agent = create(:user)
      File.write(@path, "#{agent.id}\n")

      assert BoardAccounts.on_the_board?(agent)
      assert_not BoardAccounts.on_the_board?(create(:user))
    end
  end

  # bin/chanbooru-deploy's board_list_check, run alone: a deploy onto a box
  # whose list is missing would take every session off its board silently.
  context "the deploy's check of the list" do
    should "pass a root-owned list that all can read and only root can write" do
      assert_equal [0, ""], board_list_check("/etc/passwd")
    end

    should "refuse a missing list, naming the fix" do
      Dir.mktmpdir do |dir|
        status, out = board_list_check("#{dir}/board_accounts")
        assert_equal 1, status
        assert_match(/the board's account list .*board_accounts is missing\. fix: write it as root/, out)
      end
    end

    should "refuse a list root does not own, or one the app cannot read" do
      Dir.mktmpdir do |dir|
        File.write("#{dir}/board_accounts", "12\n")
        File.chmod(0o644, "#{dir}/board_accounts")
        status, out = board_list_check("#{dir}/board_accounts")
        assert_equal 1, status, "owned by uid #{Process.uid}, not root"
        assert_match(/owned by uid #{Process.uid} with mode 644/, out)
      end
      assert_equal 1, board_list_check("/etc/shadow").first, "root's, but mode 640: the app's user cannot read it"
    end
  end

  should "name each key as the board .env does" do
    assert_equal "COHERENCE_BOARD_KEY_SAMPLE", BoardAccounts.env_name("sample")
    assert_equal "COHERENCE_BOARD_KEY_SYNAPSE_DEPLOY_AGENT", BoardAccounts.env_name("synapse-deploy-agent")
  end
end
