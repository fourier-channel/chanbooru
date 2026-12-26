# frozen_string_literal: true

require "test_helper"

# MatrixStanding: what fourier-auth last said about the Matrix account a booru
# account is linked to, asked in a job and never inline, and what the door in
# SessionLoader does with it (test/functional/matrix_standing_door_test.rb).
class MatrixStandingTest < ActiveSupport::TestCase
  # Stands in for LoginHelp: answers each standing call with the next queued
  # answer, or raises it when it is an exception.
  class FakeHelp
    attr_reader :asked

    def initialize(*answers)
      @answers = answers
      @asked = []
    end

    def standing(username)
      @asked << username
      answer = @answers.shift
      raise answer if answer.is_a?(Exception)

      answer
    end
  end

  def answer(standing, source: "mas", confirmed_at: "2026-12-06T21:55:00Z")
    LoginHelp::Standing.new(standing: standing, confirmed_at: confirmed_at && Time.zone.parse(confirmed_at), source: source)
  end

  setup do
    @user = create(:user, matrix_id: "@standprobe:41chan.net")
  end

  context "scope" do
    should "cover only a matrix_id on this homeserver" do
      assert(MatrixStanding.in_scope?(@user))
      assert_not(MatrixStanding.in_scope?(build(:user, matrix_id: "@standprobe:example.org")))
      assert_not(MatrixStanding.in_scope?(build(:user, matrix_id: "@standprobe:evil41chan.net")))
      assert_not(MatrixStanding.in_scope?(build(:user, matrix_id: nil)))
    end

    should "never ask about an account on another homeserver" do
      foreign = create(:user, matrix_id: "@standprobe:example.org")

      assert_no_enqueued_jobs { MatrixStanding.ask_soon(foreign) }
    end

    should "ask fourier-auth about the localpart" do
      help = FakeHelp.new(answer("good"))
      MatrixStanding.ask!(@user, help: help)

      assert_equal(["standprobe"], help.asked)
    end
  end

  context "asking soon" do
    should "enqueue one job for two requests in the same second, and another once the answer is 5 minutes old" do
      # Both rows were loaded before either request claimed the ask, so both
      # say it is due: the claim alone keeps it to one job.
      other_request = User.find(@user.id)
      assert_enqueued_jobs(1, only: MatrixStandingJob) do
        MatrixStanding.ask_soon(@user)
        MatrixStanding.ask_soon(other_request)
      end

      travel(MatrixStanding::ASK_EVERY + 1.second) do
        assert_enqueued_with(job: MatrixStandingJob, args: [@user.id]) { MatrixStanding.ask_soon(@user) }
      end
    end

    should "send no UPDATE when the loaded row says the last ask is under 5 minutes old" do
      @user.update_columns(matrix_standing_asked_at: 1.minute.ago) # rubocop:disable Rails/SkipsModelValidations

      assert_no_queries_match(/UPDATE/i) do
        assert_no_enqueued_jobs(only: MatrixStandingJob) { MatrixStanding.ask_soon(@user) }
      end
    end
  end

  context "an answer" do
    should "store each state fourier-auth names, with its time, and stamp when the booru asked" do
      freeze_time do
        MatrixStanding::STATES.each do |state|
          MatrixStanding.ask!(@user, help: FakeHelp.new(answer(state)))
          @user.reload

          assert_equal([state, Time.zone.parse("2026-12-06T21:55:00Z"), Time.zone.now], [@user.matrix_standing, @user.matrix_standing_confirmed_at, @user.matrix_standing_asked_at], state)
        end
      end
    end

    should "keep the stored answer, stamp the ask and warn with the remedy when fourier-auth cannot say" do
      @user.update_columns(matrix_standing: "locked", matrix_standing_asked_at: 1.day.ago) # rubocop:disable Rails/SkipsModelValidations

      [answer("unknown", source: nil, confirmed_at: nil), answer("sideways"), LoginHelp::Failure.new("fourier-auth did not answer (599)")].each do |said|
        Rails.logger.expects(:warn).with(regexp_matches(%r{fourier-auth op standing did not answer; the stored answer stands\. Fix: check fourier-auth /healthz mas_standing}))
        freeze_time do
          MatrixStanding.ask!(@user, help: FakeHelp.new(said))
          @user.reload

          assert_equal(["locked", Time.zone.now], [@user.matrix_standing, @user.matrix_standing_asked_at], said.inspect)
        end
      end
    end

    should "ask once more 15 seconds after an answer fourier-auth only remembered, and not again after that" do
      assert_enqueued_with(job: MatrixStandingJob, args: [@user.id, { follow_up: true }], at: MatrixStanding::FOLLOW_UP.from_now) do
        MatrixStanding.ask!(@user, help: FakeHelp.new(answer("good", source: "last-answer")))
      end
      assert_equal(15.seconds, MatrixStanding::FOLLOW_UP)

      assert_no_enqueued_jobs { MatrixStanding.ask!(@user, follow_up: true, help: FakeHelp.new(answer("good", source: "last-answer"))) }
      assert_no_enqueued_jobs { MatrixStanding.ask!(@user, help: FakeHelp.new(answer("good", source: "mas"))) }
    end
  end

  context "a refusing answer" do
    should "end the account's booru logins, keep its API keys, and log the change without the Matrix ID" do
      active = create(:login_session, user: @user)
      key = create(:api_key, user: @user)
      MatrixStanding.ask!(@user, help: FakeHelp.new(answer("locked")))

      assert(active.reload.revoked?)
      assert(ApiKey.exists?(key.id))
      action = ModAction.last
      assert_equal(["user_matrix_standing_refused", @user, User.system], [action.category, action.subject, action.creator])
      assert_match(/locked/, action.description)
      assert_no_match(/standprobe:41chan/, action.description)
    end

    should "log nothing more while the state stays refused, and log the restore when it is good again" do
      MatrixStanding.ask!(@user, help: FakeHelp.new(answer("deactivated")))
      assert_no_difference("ModAction.count") { MatrixStanding.ask!(@user, help: FakeHelp.new(answer("deactivated"))) }
      later = create(:login_session, user: @user)
      MatrixStanding.ask!(@user, help: FakeHelp.new(answer("good")))

      assert_equal("user_matrix_standing_restored", ModAction.last.category)
      assert(later.reload.active?)
      assert_nil(MatrixStanding.refusal(@user.reload))
    end

    should "say in one line per state why an API key is refused" do
      { "locked" => /locked.*An admin can lift the lock/, "deactivated" => /deactivated.*reactivated/, "gone" => /no longer exists/ }.each do |state, line|
        @user.update_columns(matrix_standing: state) # rubocop:disable Rails/SkipsModelValidations

        assert_match(line, MatrixStanding.refusal(@user))
      end
      [nil, "good", "never-known"].each do |state|
        @user.update_columns(matrix_standing: state) # rubocop:disable Rails/SkipsModelValidations

        assert_nil(MatrixStanding.refusal(@user), state.inspect)
      end
    end
  end

  context "the job" do
    should "ask nothing for an account on another homeserver or one that no longer exists" do
      LoginHelp.any_instance.expects(:standing).never

      MatrixStandingJob.perform_now(create(:user, matrix_id: "@standprobe:example.org").id)
      MatrixStandingJob.perform_now(User.maximum(:id) + 1)
    end

    should "store what fourier-auth answers" do
      LoginHelp.any_instance.expects(:standing).with("standprobe").returns(answer("gone"))
      MatrixStandingJob.perform_now(@user.id)

      assert_equal("gone", @user.reload.matrix_standing)
    end
  end
end
