# frozen_string_literal: true

require "test_helper"

# LoginHelpRequest: what the booru keeps of a Login Help request, its limits,
# and how long each part lives (fourier-auth docs/login-help.md, coordinator
# #530).
class LoginHelpRequestTest < ActiveSupport::TestCase
  def ask(username = "walkprobe", ip: "203.0.113.7", **fields)
    LoginHelpRequest.ask(username: username, contact: fields[:contact], note: fields[:note], ip: ip)
  end

  context "a new request" do
    should "keep the account's localpart, lowered, from a name or a full Matrix id" do
      assert_equal("walk.probe", ask(" @Walk.Probe:41chan.net ").username)
      assert_equal("walk.probe", ask("Walk.Probe", ip: "203.0.113.8").username)
    end

    should "refuse a name no Matrix account could have, saving nothing" do
      request = ask("not a name")

      assert_not(request.persisted?)
      assert_match(/letters, digits/, request.errors.full_messages.join)
      assert_equal(0, LoginHelpRequest.count)
    end

    should "keep the contact and note, and the source only as a keyed digest" do
      request = ask(contact: "@friend on the chat", note: "I joined in May")

      assert_equal(["@friend on the chat", "I joined in May"], [request.contact, request.note])
      assert_match(/\A\h{64}\z/, request.source_digest)
      assert_not_includes(LoginHelpRequest.connection.select_all("SELECT * FROM login_help_requests").to_a.to_s, "203.0.113.7")
    end

    should "give the same source a different digest on another day" do
      today = ask.source_digest
      travel_to(1.day.from_now) { assert_not_equal(today, ask("other", ip: "203.0.113.7").source_digest) }
    end
  end

  context "the limits" do
    should "allow one open request per account, and say when it can be asked again" do
      ask
      second = ask(ip: "203.0.113.9")

      assert_not(second.persisted?)
      assert_match(/already waiting/, second.wait)
      assert_equal(1, LoginHelpRequest.where(username: "walkprobe").count)
    end

    should "allow three a week per account" do
      3.times do |i|
        ask(ip: "203.0.113.#{i + 10}").update!(status: "denied", decided_at: Time.zone.now)
      end
      fourth = ask(ip: "203.0.113.20")

      assert_not(fourth.persisted?)
      assert_match(/three times this week.*in about 7 days/, fourth.wait)
      travel_to(7.days.from_now + 1.hour) { assert(ask(ip: "203.0.113.21").persisted?) }
    end

    should "allow five a day from one source" do
      5.times { |i| assert(ask("user#{i}").persisted?) }
      sixth = ask("user5")

      assert_not(sixth.persisted?)
      assert_match(/five requests today/, sixth.wait)
      assert(ask("user5", ip: "203.0.113.99").persisted?)
    end
  end

  context "pruning" do
    # rubocop:disable Rails/SkipsModelValidations -- rows dated into the past
    setup do
      @open = ask("fresh", contact: "c", note: "n")
      @old_source = ask("aged", ip: "203.0.113.2").tap { it.update_columns(created_at: 25.hours.ago) }
      @stale = ask("stale", ip: "203.0.113.3", contact: "c", note: "n").tap { it.update_columns(created_at: 15.days.ago) }
      @decided = ask("decided", ip: "203.0.113.4", contact: "c", note: "n").tap { it.update_columns(status: "denied", decided_at: 8.days.ago) }
      @recent = ask("recent", ip: "203.0.113.5", contact: "c", note: "n").tap { it.update_columns(status: "approved", decided_at: 6.days.ago) }
      @ancient = ask("ancient", ip: "203.0.113.6").tap { it.update_columns(status: "denied", decided_at: 13.months.ago, created_at: 13.months.ago) }
      LoginHelpRequest.prune!
    end
    # rubocop:enable Rails/SkipsModelValidations

    should "drop the source digest after a day" do
      assert_nil(@old_source.reload.source_digest)
      assert_not_nil(@open.reload.source_digest)
    end

    should "expire a request left open 14 days" do
      assert_equal("expired", @stale.reload.status)
      assert_equal("open", @open.reload.status)
    end

    should "erase the contact and note 7 days after the decision, and not before" do
      assert_equal([nil, nil], [@decided.reload.contact, @decided.note])
      assert_equal(%w[c n], [@recent.reload.contact, @recent.note])
      assert_equal(%w[c n], [@open.reload.contact, @open.note])
    end

    should "delete a request after a year" do
      assert_not(LoginHelpRequest.exists?(@ancient.id))
      assert(LoginHelpRequest.exists?(@decided.id))
    end
  end
end
