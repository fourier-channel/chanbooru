# frozen_string_literal: true

# THE CREATOR-DATA CANARY (coordinator #1785, approved #1800; the Developer,
# 2026-12-13: "I want actions to self-announce across surfaces"). Whatever
# someone else does to a creator's own things tells the creator, live, in a
# Matrix message from Fourier-chan: what happened, who did it and when, and
# never the data itself. A promise that only the creator reads their data is
# checkable only if every exception reports itself to them; an expected
# message is nothing to worry about, an unexpected one is the alarm.
#
# ONE CHOKEPOINT: ModAction's after_commit (ModAction#tell_the_creator) hands
# every logged act in CATEGORIES to `record`. A new act on a creator's things
# is covered by logging it under one of them, or naming its category here.
#
# WHAT IS NOT AN EVENT (#1800 condition 3). A FourierCreatorPrivacy refusal:
# it answers no to everyone but the creator, admins included, and hands out
# nothing, so nobody else has read anything and there is nothing to report.
# Firing on it would message a creator every time an admin loaded any of their
# posts. Nor an admin's review of a claim the creator filed (they asked, and
# the Identity page shows the answer), nor an age-check change (not creator
# data), nor the creator's own acts, nor the system account's (the membership
# automation the creator set up).
#
# THE ROUTE. The booru cannot speak as Fourier-chan: her hub socket is her
# identity and stays hers. So a pending alert is written to the spool
# (Danbooru.config.creator_canary_spool, bind-mounted from the host) as
# <id>.json, and a host unit running as fourier-guide sends it
# (script/creator-canary/send.mjs), writes receipts/<id>.json with the event
# id, and deletes the text. `collect_receipts` marks the row sent. A row not
# sent within LATE is what the unsent lamp counts: `write_count` puts that
# count in the spool, and the sender writes the lamp's reading beside its
# state (#1979), so the lamp needs neither the database nor docker.
#
# A HELD GALLERY (gallery gift) has no Matrix account to tell: its events are
# logged here as `held` and sent nowhere, and when its creator claims it they
# get one summary of them (`handover!`).
class CreatorCanaryAlert < ApplicationRecord
  belongs_to :creator_gallery
  belongs_to :mod_action, optional: true

  KINDS = %w[hidden_post_view opened changed handover replaced self_test].freeze
  STATES = %w[held pending sent].freeze

  # How long an alert may wait for its receipt before the lamp counts it.
  LATE = 15.minutes

  # The acts that tell the creator. A category maps to the kind of message,
  # and for a change to what was done when the log call did not say
  # (ModAction.log's `canary:`), in words that finish "they ...".
  OPENED = %i[creator_gallery_editor_open creator_gallery_build_as].freeze
  CHANGES = {
    creator_gallery_change: nil, # always says what, at its log call
    creator_gallery_unlink: "unlinked it from your booru account",
    creator_audience_update: "changed who can see your posts",
    creator_group_create: "made a group in it",
    creator_group_delete: "dissolved one of your groups",
    creator_group_member_add: "added someone to one of your groups",
    creator_group_member_remove: "removed someone from one of your groups",
    creator_join_request_approve: "approved a request to join one of your groups",
    creator_join_request_reject: "refused a request to join one of your groups",
    creator_user_rule_update: "changed who you let in or keep out",
    creator_group_update: "changed whether one of your groups takes requests",
    creator_harmonic_hide: "hid one of your channels",
    creator_harmonic_unhide: "showed one of your channels again",
    creator_gallery_preset: "applied a gallery preset to it",
  }.freeze
  CATEGORIES = [:creator_hidden_post_view, *OPENED, *CHANGES.keys].map(&:to_s).freeze

  # What the sender (script/creator-canary/send.mjs) refuses in any body, in
  # its own patterns, and the admin name its texts take. A name the booru did
  # not choose -- an admin's, a gallery address, a group's -- that the sender
  # would refuse is left out of the alert, so no name can switch one off;
  # test/unit/creator_canary_bodies_test.rb runs every body past the sender.
  CONTROL = /[\p{Cc}\u200e\u200f\u2028-\u202e\u2066-\u2069]/
  LINK = %r{://|www\.|@}i
  DOMAIN = /(?:\A|[^\p{L}\p{N}_-])[\p{L}\p{N}-]+(?:\.[\p{L}\p{N}-]+)*\.[A-Za-z]{2,}(?![\p{L}\p{N}])/
  ADMIN_NAME = /\A[^\s,]{1,64}\z/
  # The most group names one alert spells out; the rest are counted.
  LISTED = 3

  validates :kind, inclusion: { in: KINDS }
  validates :state, inclusion: { in: STATES }

  scope :unsent_late, -> { where(state: "pending").where(created_at: ...LATE.ago) }

  # The alerts `action` owes, one per gallery it tells; none for an act
  # outside CATEGORIES, with no gallery to tell, or by the creator.
  #
  # @param action [ModAction] just committed
  def self.record(action)
    return unless action.category.in?(CATEGORIES)

    actor = action.creator
    return if actor.nil? || actor.name == Danbooru.config.system_user

    galleries_for(action).reject { |gallery| by_creator?(gallery, actor) }.each do |gallery|
      deliver!(gallery, kind_of(action), body_for(action, actor), mod_action: action)
    end
  end

  # The test a creator asks for from "View as others": a real alert through
  # the same spool and sender as every other.
  def self.self_test!(gallery)
    deliver!(gallery, "self_test", "This is the test you asked for at #{say_time(Time.zone.now)}. If you can read it, alerts about your posts and gallery reach you.")
  end

  # The creator just claimed a held gallery: one message for everything done
  # to it while it was held, or none when nothing was.
  def self.handover!(gallery)
    held = where(creator_gallery: gallery, state: "held").group(:kind).count
    opened, changed = held.fetch("opened", 0), held.fetch("changed", 0)
    return if opened + changed == 0

    times = (opened == 1) ? "once" : "#{opened} times"
    deliver!(gallery, "handover", "Before you claimed your gallery, while it was held, admins opened it #{times} to set it up and made " \
                                  "#{changed} #{"change".pluralize(changed)}. Each is in the booru's log.")
  end

  # The creator replaced their gallery with a held one (redeem_claim_code!):
  # their own act, so not an event in CATEGORIES, but it moved everything
  # they own on the page, so they are told what carried over and what went.
  #
  # @param plan [CreatorGallery::HandoverPlan] what the replacement did
  def self.replaced!(gallery, plan)
    words = CreatorGallery.handover_words(plan, name_address: speakable?(plan.address))
    deliver!(gallery, "replaced", "You replaced your gallery with the one held for you; it keeps your gallery's address. #{words}")
  end

  # Whether the sender would carry `text` inside an alert.
  def self.speakable?(text) = [CONTROL, LINK, DOMAIN].none? { text.match?(it) }

  # Group names as an alert lists them: at most LISTED, each one the sender
  # would carry, and the rest counted ("A, B, C, and 2 more", or "2 groups"
  # when none can be named).
  def self.group_names(names)
    shown = names.select { speakable?(it) }.first(LISTED)
    rest = names.size - shown.size
    return shown if rest.zero?

    shown.empty? ? ["#{rest} #{"group".pluralize(rest)}"] : [*shown, "#{rest} more"]
  end

  # Read the host unit's receipts: a sent alert keeps its event id, an unsent
  # one the reason the unit gave. Each receipt read is removed.
  def self.collect_receipts
    dir = File.join(Danbooru.config.creator_canary_spool, "receipts")
    Dir.glob(File.join(dir, "*.json")).each do |path|
      receipt = JSON.parse(File.read(path))
      alert = find_by(id: receipt["id"])
      if alert.nil?
        Rails.logger.error("creator canary: receipt #{File.basename(path)} names no alert; removed")
      elsif receipt["event_id"].present?
        alert.update!(state: "sent", event_id: receipt["event_id"], sent_at: Time.zone.now, problem: nil)
      else
        alert.update!(problem: receipt["error"].to_s.first(255).presence || "the sender wrote a receipt with neither an event id nor an error")
      end
      File.delete(path)
    rescue JSON::ParserError => e
      Rails.logger.error("creator canary: receipt #{File.basename(path)} is not JSON (#{e.message}); left for the sender to rewrite")
    end
  end

  # The unsent lamp's half from the database: how many alerts are late, as
  # count.json in the spool, written whole then renamed. The sender folds it
  # into the reading the lamp reads, and says so when it is missing or old.
  def self.write_count(now: Time.zone.now)
    dir = Danbooru.config.creator_canary_spool
    partial = File.join(dir, ".count.json.tmp")
    File.write(partial, { counted_at: now.to_i, late_alerts: unsent_late.count }.to_json)
    File.rename(partial, File.join(dir, "count.json"))
  rescue SystemCallError => e
    Rails.logger.error("creator canary: count not written: #{e.message}; the unsent lamp reads unread until it is")
  end

  # Where this alert stands, in the creator's words.
  def standing
    case state
    when "sent" then "sent to you in Matrix at #{sent_at.utc.strftime("%H:%M UTC")}."
    when "held" then "logged, not sent: your gallery was held then."
    else "not sent yet#{" (#{problem})" if problem.present?}. It goes out within a minute or two; reload to see."
    end
  end

  # --- internals ---

  def self.galleries_for(action)
    case action.subject
    when CreatorGallery then [action.subject]
    when Post
      if action.category == "creator_hidden_post_view"
        ids = CreatorVisibility.hiding_gallery_ids(action.subject, action.creator)
      else
        ids = CreatorControl.controller_gallery_ids([action.subject]).fetch(action.subject.id, [])
      end
      CreatorGallery.where(id: ids).to_a
    else []
    end
  end

  # The creator acting on their own things: their linked account, their
  # Matrix account, or a request carrying their verified identity.
  def self.by_creator?(gallery, actor)
    return true if gallery.user_id.present? && actor.id == gallery.user_id
    return false if gallery.matrix_id.blank?

    actor.matrix_id.to_s.casecmp?(gallery.matrix_id) || (CurrentUser.request.present? && FourierIdentity.matches?(CurrentUser.request, gallery.matrix_id))
  end

  def self.kind_of(action)
    return "hidden_post_view" if action.category == "creator_hidden_post_view"

    action.category.to_sym.in?(OPENED) ? "opened" : "changed"
  end

  def self.body_for(action, actor)
    who = (actor.name.match?(ADMIN_NAME) && speakable?(actor.name)) ? "An admin, #{actor.name}," : "An admin"
    at = say_time(action.created_at)
    case kind_of(action)
    when "hidden_post_view"
      "#{who} opened your post ##{action.subject_id}, which you hid from them, at #{at}. Admins may open a hidden post; each time one does, it is logged and I tell you."
    when "opened"
      "#{who} opened your gallery's editor at #{at}. Nothing was changed by opening it; I'll tell you if anything is."
    else
      "#{who} changed your gallery at #{at}: they #{action.canary.presence || CHANGES.fetch(action.category.to_sym)}."
    end
  end

  def self.say_time(time)
    time.utc.strftime("%H:%M UTC on %-d %B")
  end

  # The row, and for a gallery with a Matrix account the spool file the host
  # unit sends. A spool the booru cannot write leaves the alert pending with
  # the reason, for the lamp: never dropped, and never failing the act that
  # was logged.
  def self.deliver!(gallery, kind, body, mod_action: nil)
    alert = create!(creator_gallery: gallery, mod_action: mod_action, kind: kind, body: body,
                    recipient: gallery.matrix_id, state: gallery.matrix_id.present? ? "pending" : "held")
    alert.spool! if alert.state == "pending"
    alert
  end

  private_class_method :galleries_for, :by_creator?, :kind_of, :body_for, :say_time, :deliver!

  # Written whole under a dot name, then renamed into place, so the sender
  # never reads half a file.
  def spool!
    dir = Danbooru.config.creator_canary_spool
    partial = File.join(dir, ".#{id}.json.tmp")
    File.write(partial, { id: id, to: recipient, body: body }.to_json)
    File.rename(partial, File.join(dir, "#{id}.json"))
  rescue SystemCallError => e
    Rails.logger.error("creator canary: alert ##{id} not spooled: #{e.message}")
    update!(problem: "the booru could not write it to the spool (#{e.class.name.demodulize}); the spool directory is a bind mount, see docker-compose.yaml")
  end
end
