# frozen_string_literal: true

# THE VOICE+ SET for Waveboard stock votes (technetium
# docs/design/IMMERSIVE_CONTENT_POSTING.md section 5; the shape agreed with
# desk-fourier-auth, board posts #427 and #429). fourier-auth reads Synapse
# every minute and pushes the whole set of local Matrix ids that hold Voice
# (power level 25 or more) in a side-panel room, on POST
# /fourier_jail/release.json {"voice": ...}: on change, and at least every
# 10 minutes. A vote counts only from an account whose linked matrix_id is in
# the set when the votes are counted.
#
# The set is kept whole and replaced whole, never patched, so a person who
# loses Voice drops out on the next push. A newer `at` (Synapse's clock at
# the read, epoch ms) wins; an older or equal one is answered with what is
# held, so a restored sender never moves the set backwards. A held set older
# than STALE_AFTER is no set: counting waits and says why (wait_reason),
# rather than counting everyone or no one.
class MatrixVoiceSet < ApplicationRecord
  class Invalid < StandardError; end

  STALE_AFTER = 30.minutes
  # How far ahead of the booru's clock an `at` may be. A far-future `at` would
  # win against every later push, so it is refused rather than held.
  CLOCK_SLACK = 5.minutes
  MATRIX_ID = /\A@[^\s:]+:\S+\z/

  def self.held = find_by(id: 1)

  # @param payload [Hash, Object] the "voice" value of the push
  # @return [Hash] { at:, count: } of the set held after the push
  def self.receive!(payload)
    raise Invalid, "voice must be an object {at, rooms, matrix_ids}, got #{payload.class}" unless payload.is_a?(Hash)

    voice = payload.with_indifferent_access
    at = voice[:at]
    rooms = voice[:rooms]
    ids = voice[:matrix_ids]
    raise Invalid, "voice.at must be Synapse's clock at the read, in epoch milliseconds (a positive integer), got #{at.inspect.truncate(40)}" unless at.is_a?(Integer) && at > 0
    raise Invalid, "voice.rooms must be the count of content rooms read (an integer, 0 or more), got #{rooms.inspect.truncate(40)}" unless rooms.is_a?(Integer) && rooms >= 0
    unless ids.is_a?(Array) && ids.all? { |id| id.is_a?(String) && id.match?(MATRIX_ID) }
      raise Invalid, "voice.matrix_ids must be a list of full Matrix ids (@name:server); send the whole set, [] when nobody holds Voice"
    end
    if at > (Time.current + CLOCK_SLACK).to_i * 1000
      raise Invalid, "voice.at #{at} is ahead of the booru's clock by more than #{CLOCK_SLACK.inspect}: it would win against every later push. Fix: send Synapse's database clock at the read, and check both boxes' clocks"
    end

    created = created_map!(voice.fetch(:created, {}), ids)
    changed = connection.exec_update(sanitize_sql([<<~SQL.squish, { at: at, rooms: rooms, ids: PG::TextEncoder::Array.new.encode(ids.uniq.sort), created: created.to_json }]))
      INSERT INTO matrix_voice_sets (id, at_ms, rooms, matrix_ids, created_ms, created_at, updated_at)
      VALUES (1, :at, :rooms, CAST(:ids AS text[]), CAST(:created AS jsonb), now(), now())
      ON CONFLICT (id) DO UPDATE SET at_ms = EXCLUDED.at_ms, rooms = EXCLUDED.rooms, matrix_ids = EXCLUDED.matrix_ids,
        created_ms = EXCLUDED.created_ms, updated_at = now()
      WHERE matrix_voice_sets.at_ms < EXCLUDED.at_ms
    SQL
    # A newer set may change whose votes count, or let a waiting count run.
    WaveboardStockCountJob.perform_later if changed > 0
    row = held
    { at: row.at_ms, count: row.matrix_ids.size }
  end

  # The optional "created" map (coordinator ruling on post #452): each Voice+
  # account's Matrix registration time, which an eligible voter's must
  # precede the submission. Absent, no voter is eligible; present, it names
  # every id in matrix_ids, so a time is never silently missing.
  def self.created_map!(created, ids)
    unless created.is_a?(Hash) && created.all? { |id, ms| ids.include?(id.to_s) && ms.is_a?(Integer) && ms > 0 }
      raise Invalid, "voice.created must map ids in matrix_ids to their Matrix registration time in epoch milliseconds (a positive integer each)"
    end

    missing = ids.uniq - created.keys.map(&:to_s)
    if created.present? && missing.any?
      raise Invalid, "voice.created names #{created.size} of the #{ids.uniq.size} matrix_ids: send a time for every id, or leave out an id whose time cannot be read"
    end

    created.to_h { |id, ms| [id.to_s, ms] }
  end

  # @return [Time, nil] when this Matrix account was registered, as pushed
  def created_time(matrix_id)
    ms = created_ms[matrix_id.to_s]
    ms && Time.zone.at(Rational(ms, 1000))
  end

  # @return [String, nil] why vote counting waits, or nil when the held set stands
  def self.wait_reason
    row = held
    return "no Voice+ set has been pushed yet: votes are counted once fourier-auth's voice push lands (POST /fourier_jail/release.json with voice)" if row.nil?

    age = Time.current - Time.zone.at(row.at_ms / 1000.0)
    return nil if age < STALE_AFTER

    "the Voice+ set is #{(age / 60).floor} min old, past #{STALE_AFTER.inspect}: votes are counted again once fourier-auth's voice push lands; its /healthz names why it stopped"
  end

  # @return [Set<String>, nil] the Matrix ids holding Voice, or nil while counting waits
  def self.voice_ids
    wait_reason.nil? ? held.matrix_ids.to_set : nil
  end
end
