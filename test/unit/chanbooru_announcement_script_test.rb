# frozen_string_literal: true

require "test_helper"
require "open3"

# bin/chanbooru-announcement, what Fourier-chan says in #botsbotsbots when a
# booru build goes live (Developer, 2026-12-03), and how bin/chanbooru-deploy
# sends it. Proven against a repository this test makes, so the notes are the
# test's own and never depend on the fork's history.
class ChanbooruAnnouncementScriptTest < ActiveSupport::TestCase
  SCRIPT = Rails.root.join("bin/chanbooru-announcement").to_s
  DEPLOY = Rails.root.join("bin/chanbooru-deploy").to_s
  GIT_ENV = {
    "GIT_AUTHOR_NAME" => "test", "GIT_AUTHOR_EMAIL" => "test@example.invalid",
    "GIT_COMMITTER_NAME" => "test", "GIT_COMMITTER_EMAIL" => "test@example.invalid",
    "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1",
  }.freeze

  def setup
    @repo = Dir.mktmpdir("announce-", Rails.root.join("tmp").to_s)
    git("init", "-q")
    @base = commit("base")
  end

  def teardown
    FileUtils.rm_rf(@repo)
  end

  def git(*args)
    out, err, st = Open3.capture3(GIT_ENV, "git", *args, chdir: @repo)
    assert(st.success?, "git #{args.join(" ")}: #{err}")
    out.strip
  end

  def commit(message)
    git("commit", "-q", "--allow-empty", "-m", message)
    git("rev-parse", "HEAD")
  end

  def announce(*args)
    out, err, st = Open3.capture3(GIT_ENV, SCRIPT, *args, chdir: @repo)
    [st.exitstatus, out, err]
  end

  should "say the notes since the live commit, oldest first and once each, as the booru's" do
    commit("Card says invite-only\n\nRelease-note: The members-only card points to the join guide.  ")
    commit("Plumbing\n\nNo note here.")
    commit("Search\n\nRelease-note: Search by image finds crops.\nRelease-note: The members-only card points to the join guide.")
    head = git("rev-parse", "HEAD")

    status, out, err = announce(@base, head)

    assert_equal(0, status, err)
    assert_equal(<<~MSG, out)
      The booru just updated -- this is the image board, not Technetium.

      What's new on the booru:
      - The members-only card points to the join guide.
      - Search by image finds crops.

      Spot something off? Tell me what you did and what you saw under Talk to Fourier on the horizon page.
      (booru build #{head[0, 9]})
    MSG
  end

  should "say a note that wraps onto more lines whole, as one line" do
    commit("Media\n\nRelease-note: A post whose original upload was deleted shows\nits picture again where another copy is\nstill posted.\n\nCo-Authored-By: test <test@example.invalid>")
    commit("Frame\n\nRelease-note: After Log Out, a link on the page\n  opens the Sign in again box.\nCo-Authored-By: test <test@example.invalid>")
    head = commit("Search\n\nRelease-note: Search by image finds crops.\nRelease-note: A post whose original upload was deleted shows its picture again where another copy is still posted.")

    status, out, err = announce(@base, head)

    assert_equal(0, status, err)
    assert_includes(out, <<~NOTES)
      What's new on the booru:
      - A post whose original upload was deleted shows its picture again where another copy is still posted.
      - After Log Out, a link on the page opens the Sign in again box.
      - Search by image finds crops.

    NOTES
  end

  should "refuse an address on the wrapped part of a note" do
    head = commit("Leaky\n\nRelease-note: Now served\nfrom booru.41chan.net too.")

    status, out, err = announce(@base, head)

    assert_equal(1, status)
    assert_empty(out)
    assert_match(/names an address/, err)
  end

  should "leave out notes the live commit already carried" do
    commit("Old\n\nRelease-note: Said last time.")
    live = git("rev-parse", "HEAD")
    head = commit("New\n\nRelease-note: Said this time.")

    _, out, = announce(live, head)

    assert_includes(out, "- Said this time.")
    assert_not_includes(out, "Said last time.")
  end

  should "say it is tuning when no commit carries a note" do
    head = commit("Plumbing only")

    status, out, = announce(@base, head)

    assert_equal(0, status)
    assert_includes(out, "This one's tuning under the hood")
    assert_not_includes(out, "What's new")
  end

  should "refuse a note that names an address, before anything is said" do
    ["See https://example.invalid/x for more.", "Now on booru.41chan.net too.", "Served from 10.0.0.1 now."].each do |note|
      head = commit("Leaky\n\nRelease-note: #{note}")

      status, out, err = announce(@base, head)

      assert_equal(1, status, note)
      assert_empty(out, note)
      assert_match(/\AFAILED: a release note names an address, which a bot must never post: ".*"\nFix: say the place in words/, err)
      git("reset", "-q", "--hard", @base)
    end
  end

  should "refuse a live commit that is not an ancestor, naming --since" do
    head = commit("On top")
    git("checkout", "-q", "--orphan", "rewritten")
    other = commit("Rewritten history")

    status, out, err = announce(head, other)

    assert_equal(1, status)
    assert_empty(out)
    assert_match(/is not an ancestor of .*\nFix: name the last commit both share: --since=<commit>/, err)
  end

  should "refuse a commit this checkout does not have" do
    status, _, err = announce("0" * 40, "HEAD")

    assert_equal(1, status)
    assert_match(/is not a commit in this checkout/, err)
  end

  context "the deploy" do
    setup { @deploy = File.read(DEPLOY) }

    should "build the announcement before it builds or restarts anything, and send it after verifying" do
      built = @deploy.index('bin/chanbooru-announcement "$SINCE" "$TARGET"')
      assert(built, "the deploy builds its announcement from SINCE to TARGET")
      assert_operator(built, :<, @deploy.index("TARGETS=production bin/build-docker-image"))
      assert_operator(built, :<, @deploy.index('bin/chanbooru-release install "$TARGET"'))
      assert_operator(@deploy.index('step "announcing"'), :>, @deploy.index("postgres settings all live"))
    end

    should "send through the guide's hub socket with the text in a file, never on a command line" do
      assert_includes(@deploy, "runuser -u fourier-guide -- python3 -I - \"$1\" \"$ANNOUNCE_ROOM\" <<'PY'")
      assert_includes(@deploy, "HubClient('/run/fourier-hub/guide.sock')")
      assert_includes(@deploy, "open(path, encoding='utf-8').read()")
      assert_includes(@deploy, "print('   sent:', event)")
    end

    should "leave a failed send live and say how to send it again" do
      assert_match(%r{is live, but Fourier-chan's announcement did not go out .*sudo bin/chanbooru-deploy --announce --since=}, @deploy)
      assert_match(/--announce\) ANNOUNCE_ONLY=1 ;;/, @deploy)
      assert_match(/--since=\?\*\) SINCE=/, @deploy)
    end
  end
end
