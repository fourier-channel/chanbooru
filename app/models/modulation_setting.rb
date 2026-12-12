# frozen_string_literal: true

# Per-user view state for the Modulation interface (sidecar table, one row per
# user -- see the migration for why it is not a users column). View state
# persists server-side because no generated page may use browser storage
# (repo rule 9); a logged-out viewer's copy lives in their Rails session under
# SESSION_KEY, shaped exactly like the defaults hash.
class ModulationSetting < ApplicationRecord
  # The admin reveal_banished toggle is gone (operator, relayed 2026-10-12:
  # "the booru itself will never be the surface that shows banished tags,
  # ever"). Its column is left in the table and never read, so a later
  # migration can drop it without a running release noticing.
  self.ignored_columns += ["reveal_banished"]

  belongs_to :user

  # fit: fill the page to the point the collapsed Tags panel is still visible
  #      (the default; the client measures the actual chrome).
  # screen: fill the viewport height, tags below the fold.
  # none: the image's natural size.
  IMAGE_CAPS = %w[fit screen none].freeze

  # The sorts the gallery panel may remember: the orders PostNeighbors can
  # keyset over, plus random. A remembered sort is fed back into an order:
  # metatag, so an arbitrary string here would be a query injection point --
  # the whitelist is the gate.
  GALLERY_SORTS = %w[
    posted posted_asc posted_desc
    id id_asc id_desc score score_asc favcount favcount_asc
    created_at created_at_asc created_at_desc change change_asc
    filesize filesize_asc mpixels mpixels_asc tagcount tagcount_asc random
  ].freeze

  GALLERY_VIEWS = %w[unitag grouped].freeze

  # The keys a viewer's settings hash carries; also what for_viewer reads off
  # a row, so a new column joins this list or it silently never persists.
  # session_autorefresh is retired (operator ruling 2026-09-06): the page
  # always reloads after an auth action, so there is no preference to keep.
  # Dropped from the key list rather than defaulted to true, so a stored
  # `false` from before the ruling cannot come back and disable the reload.
  PANEL_KEYS = %w[image_cap tags_expanded gallery_sort gallery_view gallery_show_deleted session_bar_open hero_band tuner_scan wheel_scroll creator_about_open creator_about_boxes tours tag_border tag_pop].freeze

  SESSION_KEY = :modulation_settings

  # A change refused whole, its sentence naming the shape that is taken.
  class Refused < StandardError; end

  # A creator gallery's About boxes: a kind is a stable slug (bio, characters,
  # blog, an edit-page section's title), a height its body's, in pixels: the
  # room for its content, under its head and over its grip.
  ABOUT_BOX_KIND = /\A[a-z0-9-]{1,40}\z/
  ABOUT_BOX_HEIGHTS = 80..2000
  ABOUT_BOX_LIMIT = 16

  # Fourier's tours and how each one ended: the Creator Identity dashboard's
  # two, independent of each other (operator, 2026-11-05), and guide mode's
  # tour of the posts list and of a post's page (#1142). A tour with no entry
  # has not been seen and is offered by itself; forgetting the entry is the
  # replay. A tour closed partway is kept as {"at" => N}, the step it was on,
  # so leaving or reloading never loses the place (onboarding-ux-law).
  TOURS = %w[creator_name oc posts_index post_view].freeze
  TOUR_ENDS = %w[done skipped].freeze
  TOUR_STEP_MAX = 49

  validates :image_cap, inclusion: { in: IMAGE_CAPS }
  validates :gallery_view, inclusion: { in: GALLERY_VIEWS }
  validates :gallery_sort, inclusion: { in: GALLERY_SORTS }, allow_nil: true

  def self.defaults
    {
      "image_cap" => "fit",
      "tags_expanded" => false,
      "gallery_sort" => nil,
      "gallery_view" => "unitag",
      "gallery_show_deleted" => false,
      "session_bar_open" => false,
      # The landing carousel run edge to edge ("Maximize Hero Band").
      "hero_band" => false,
      "tuner_scan" => nil,
      # Every hero band's mouse wheel steps its belt only once the viewer
      # turns it on: off, the wheel scrolls the page (operator, 2026-11-01).
      "wheel_scroll" => false,
      # A creator gallery's About panel, one choice for every gallery; open
      # until the viewer closes it (operator, 2026-11-01).
      "creator_about_open" => true,
      # Each About box as the viewer left it, by kind (operator, 2026-11-02):
      # {"bio" => {"open" => false, "h" => 320}}. A box with no entry is open
      # at its content's height.
      "creator_about_boxes" => {},
      # Each Creator Identity tour as the viewer ended it, by tour
      # (operator, 2026-11-05): {"creator_name" => "done", "oc" => "skipped"}.
      "tours" => {},
      # The tag pills' border: off is the soft tile, on the compact outline
      # (Developer, 2026-12-09; look from #611). Off until the viewer turns it on.
      "tag_border" => false,
      # A post's tags opening when the pointer rests on its gallery card
      # (coordinator #1138, Developer 2026-12-12): a switch beside the
      # wheel's, off until the viewer turns it on.
      "tag_pop" => false,
    }
  end

  # The settings hash for a viewer, merged over defaults. `session` supplies
  # the anonymous copy; a signed-in user's row wins over any session leftovers.
  def self.for_viewer(user, session = nil)
    if user.present? && !user.is_anonymous?
      row = find_by(user_id: user.id)
      defaults.merge(row ? row.slice(*PANEL_KEYS) : {})
    else
      defaults.merge((session && session[SESSION_KEY]).presence || {})
    end
  end

  # Persist a change for a viewer. Unknown keys are dropped, values validated;
  # returns the resulting settings hash. A creator_about_boxes change it cannot
  # keep raises Refused, and nothing of the change is written.
  def self.record!(user, session, changes)
    clean = {}
    clean["creator_about_boxes"] = about_boxes(for_viewer(user, session)["creator_about_boxes"], changes["creator_about_boxes"]) unless changes["creator_about_boxes"].nil?
    clean["tours"] = tours(for_viewer(user, session)["tours"], changes["tours"]) unless changes["tours"].nil?
    cap = changes["image_cap"].presence
    clean["image_cap"] = cap if IMAGE_CAPS.include?(cap)
    clean["tags_expanded"] = changes["tags_expanded"].to_s.truthy? unless changes["tags_expanded"].nil?
    # gallery_sort: "" clears the memory back to "no opinion" -- that is the
    # user's reset, and it must be expressible or the memory is a trap.
    unless changes["gallery_sort"].nil?
      sort = changes["gallery_sort"].to_s
      clean["gallery_sort"] = nil if sort.empty?
      clean["gallery_sort"] = sort if GALLERY_SORTS.include?(sort)
    end
    clean["gallery_view"] = changes["gallery_view"] if GALLERY_VIEWS.include?(changes["gallery_view"])
    clean["gallery_show_deleted"] = changes["gallery_show_deleted"].to_s.truthy? unless changes["gallery_show_deleted"].nil?
    clean["session_bar_open"] = changes["session_bar_open"].to_s.truthy? unless changes["session_bar_open"].nil?
    clean["hero_band"] = changes["hero_band"].to_s.truthy? unless changes["hero_band"].nil?
    clean["wheel_scroll"] = changes["wheel_scroll"].to_s.truthy? unless changes["wheel_scroll"].nil?
    clean["creator_about_open"] = changes["creator_about_open"].to_s.truthy? unless changes["creator_about_open"].nil?
    clean["tag_border"] = changes["tag_border"].to_s.truthy? unless changes["tag_border"].nil?
    clean["tag_pop"] = changes["tag_pop"].to_s.truthy? unless changes["tag_pop"].nil?
    # The Tuner's Scan: NULL is no opinion (on, unless the viewer's system asks for reduced motion).
    unless changes["tuner_scan"].nil?
      scan = changes["tuner_scan"].to_s
      clean["tuner_scan"] = scan.empty? ? nil : scan.truthy?
    end
    return for_viewer(user, session) if clean.empty?

    if user.present? && !user.is_anonymous?
      row = find_or_initialize_by(user_id: user.id)
      row.update!(clean)
    elsif session
      session[SESSION_KEY] = defaults.merge((session[SESSION_KEY] || {}).merge(clean))
    end
    for_viewer(user, session)
  end

  # The viewer's About boxes with a change merged in, box by box: a PATCH
  # carries only the box that changed. In a box, `open` is read like any
  # flag and `h` is a height or nil for the content's; a box given nil is
  # forgotten, back to open at its content's height.
  def self.about_boxes(stored, change)
    refuse = ->(what) { raise Refused, "creator_about_boxes #{what}. It takes {\"bio\": {\"open\": false, \"h\": 320}}: up to #{ABOUT_BOX_LIMIT} boxes by kind (a-z, 0-9 and -), each with open true or false and h #{ABOUT_BOX_HEIGHTS.min} to #{ABOUT_BOX_HEIGHTS.max} or null, or null to forget the box." }
    refuse.call("is not an object of boxes") unless change.is_a?(Hash)
    merged = change.reduce(stored.to_h) do |boxes, (kind, box)|
      refuse.call("names a box #{kind.to_s.first(40).inspect} that is not a kind") unless ABOUT_BOX_KIND.match?(kind.to_s)
      next boxes.except(kind.to_s) if box.nil?
      refuse.call("gives #{kind} a #{box.class.name.downcase}, not an object") unless box.is_a?(Hash)
      refuse.call("gives #{kind} #{(box.keys.map(&:to_s) - %w[open h]).join(", ")}, which a box does not keep") unless (box.keys.map(&:to_s) - %w[open h]).empty?
      entry = (boxes[kind.to_s] || {}).merge(box.transform_keys(&:to_s))
      entry["open"] = entry["open"].to_s.truthy? if entry.key?("open")
      height = entry["h"]
      height = height.to_i if height.is_a?(String) && height.match?(/\A\d+\z/)
      refuse.call("gives #{kind} a height of #{entry["h"].inspect}") unless height.nil? || (height.is_a?(Integer) && ABOUT_BOX_HEIGHTS.cover?(height))
      entry = entry.merge("h" => height).compact
      entry.empty? ? boxes.except(kind.to_s) : boxes.merge(kind.to_s => entry)
    end
    refuse.call("would keep #{merged.size} boxes, more than #{ABOUT_BOX_LIMIT}") if merged.size > ABOUT_BOX_LIMIT
    merged
  end

  # The viewer's tours with a change merged in, tour by tour: a tour given
  # nil is forgotten, so it plays again.
  def self.tours(stored, change)
    refuse = ->(what) { raise Refused, "tours #{what}. It takes {\"creator_name\": \"done\"}: a tour (#{TOURS.join(" or ")}) with #{TOUR_ENDS.join(" or ")}, {\"at\": N} for a tour paused at step N (0 to #{TOUR_STEP_MAX}), or null to play it again." }
    refuse.call("is not an object of tours") unless change.is_a?(Hash)
    change.reduce(stored.to_h) do |ends, (tour, ended)|
      refuse.call("names #{tour.to_s.first(40).inspect}, which is not a tour") unless TOURS.include?(tour.to_s)
      next ends.except(tour.to_s) if ended.nil?
      paused = ended.is_a?(Hash) && ended.keys.map(&:to_s) == ["at"] && ended.values.first.is_a?(Integer) && ended.values.first.between?(0, TOUR_STEP_MAX)
      next ends.merge(tour.to_s => { "at" => ended.values.first }) if paused
      refuse.call("ends #{tour} with #{ended.to_s.first(40).inspect}") unless TOUR_ENDS.include?(ended)

      ends.merge(tour.to_s => ended)
    end
  end
end
