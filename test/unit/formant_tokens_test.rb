# frozen_string_literal: true

require "test_helper"

# chanbooru agrees with fourier-formant, checked rather than imported.
#
# Every other consumer imports the delivered token file. chanbooru cannot: its
# tokens live inside `@mixin modulation-theme`, applied at
# body[data-preset="modulation"], while the delivered file declares them on
# :root. Custom properties inherit, so importing it would hand Modulation's
# palette to the `historical` preset -- which exists to be the untouched
# upstream interface, and stops being that the moment it inherits our colours.
#
# The rule formant enforces is "names, not values, cross a boundary". Where the
# boundary cannot be crossed by an import, it is crossed by an assertion: the
# hydrated copy is the reference, this test is the link back to it, and a value
# edited on either side fails here instead of drifting silently for a month.
#
# That silence is the whole reason formant exists. fourier-sampling held eleven
# hand-copied tokens; nine matched and two did not, and nothing could have
# noticed, because both files were internally consistent and a copy holds no
# link back to what it copied. This test is that link.
class FormantTokensTest < ActiveSupport::TestCase
  CANON = Rails.root.join("app/javascript/src/styles/formant/_tokens.scss")
  PRESET_SOURCES = [
    Rails.root.join("app/javascript/src/styles/base/040_colors.scss"),
    Rails.root.join("app/interfaces/modulation/stylesheets/skin.scss"),
    Rails.root.join("app/interfaces/modulation/stylesheets/error.scss"),
  ].freeze

  DECL = /(--mod-[A-Za-z0-9_-]+)\s*:\s*([^;{}]+?)\s*;/

  # COMMENTS ARE NOT DECLARATIONS. Canon's prose names tokens the way prose
  # does -- "Pure white rather than --mod-ink: a pill sits on a tinted
  # ground..." -- and a scan that reads comments takes that sentence as
  # --mod-ink's value, runs on to the next semicolon, and swallows the real
  # --mod-tag-ink declaration with it. The later match wins in to_h, so the
  # comment overwrote the true --mod-ink and this test reported canon and the
  # fork disagreeing about a colour they both set to #e8e6e0.
  #
  # Block comments are CSS; line comments are SCSS, which every file read here
  # is compiled as. `(?<!:)` spares the `//` of a URL scheme. Replaced with a
  # space, not removed, so the text either side cannot fuse into a name.
  COMMENT = %r{/\*.*?\*/|(?<!:)//[^\n]*}m

  # A MISSING SOURCE IS AN ERROR, NEVER AN EMPTY ONE. This returned {} for a
  # path that was not there, and preset_tokens merges what parse returns: a
  # preset source that moved (stage 1 moves the skin into app/interfaces) would
  # have dropped out of the agreement check with the check still green.
  def parse(path)
    unless File.exist?(path)
      raise ArgumentError, "#{path} is not there, so its tokens cannot be compared with canon. " \
                           "Fix: point PRESET_SOURCES (or CANON) at where the file now lives"
    end

    parse_source(File.read(path))
  end

  def parse_source(source)
    source.gsub(COMMENT, " ").scan(DECL).to_h { |name, value| [name, value.split.join(" ")] }
  end

  # The widest scope wins. A component narrowing a token for itself -- the
  # creator gallery uses a larger radius under .modcreator -- is what tokens are
  # for, and is deliberately not compared here.
  def preset_tokens
    PRESET_SOURCES.reduce({}) { |acc, path| parse(path).merge(acc) }
  end

  context "The formant token file" do
    should "be present, because a consumer with no copy has nothing to check against" do
      assert(File.exist?(CANON), <<~MSG)
        #{CANON.relative_path_from(Rails.root)} is missing. It is hydrated from
        fourier-basis by `coherence hydrate`; if it never arrived, this checkout
        is not receiving canon and that is the thing to fix.
      MSG
    end

    should "agree with every token this fork defines at preset level" do
      canon = parse(CANON)
      preset = preset_tokens
      shared = canon.keys & preset.keys

      assert_operator(shared.size, :>, 5, "expected the preset and canon to share tokens; found #{shared.size}")

      disagreements = shared.filter_map do |name|
        "#{name}: this fork says #{preset[name]}, formant says #{canon[name]}" if preset[name] != canon[name]
      end

      assert_empty(disagreements, <<~MSG)
        A token means something different here than it does in canon.

        Whichever is right, they cannot both be: fix it in fourier-basis under
        docs/design/formant/, re-run `coherence hydrate`, and never by editing
        the delivered copy -- an edited copy is exactly the copy that drifts.
      MSG
    end

    should "refuse a source that is not there rather than read it as empty" do
      error = assert_raises(ArgumentError) { parse(Rails.root.join("app/javascript/src/styles/no_such_preset.scss")) }
      assert_match(/no_such_preset\.scss is not there.*Fix: point PRESET_SOURCES/, error.message)
    end

    # The shape canon actually has (formant tokens.css, the tag-ink note), cut
    # down. Against the comment-blind parser this read --mod-ink as a sentence
    # and never saw --mod-tag-ink at all.
    should "read declarations, never a token named in a comment" do
      source = <<~SCSS
        --mod-ink: #e8e6e0;
        /* Pure white rather than
         * --mod-ink: a pill sits on a tinted ground and the off-white read as
         * dim there. */
        --mod-tag-ink: #ffffff;
        // structure, and structure is --mod-accent: see above
        --mod-accent: #0ce92a;
        --mod-bg: url("https://example.invalid/x.png");
      SCSS

      assert_equal({ "--mod-ink" => "#e8e6e0", "--mod-tag-ink" => "#ffffff", "--mod-accent" => "#0ce92a",
                     "--mod-bg" => 'url("https://example.invalid/x.png")' }, parse_source(source))
    end
  end

  # THE TAG CATEGORIES, BY NAME. The check above reads only --mod-* names, and
  # the five --<cat>-tag-color variables that upstream's own components read
  # (the search autocomplete, the tag lists, the navbar's Creators pill) are not
  # --mod-*, so they held hexes it could not see: general was Danbooru's blue,
  # which canon bans from tags, and character a mint canon had left (found
  # 2026-09-25 bringing /posts into formant). They are names now; this is what
  # keeps them names.
  context "The tag colours upstream's components read" do
    TAG_CATEGORIES = %w[artist copyright character general meta].freeze
    COLORS = Rails.root.join("app/javascript/src/styles/base/040_colors.scss")
    PILL = Rails.root.join("app/javascript/src/styles/modulation/pill.scss").then { |p| p.exist? ? p : p.dirname.join("_pill.scss") }

    should "never be a hex in any preset source" do
      literal = PRESET_SOURCES.flat_map do |path|
        File.read(path).gsub(COMMENT, " ").scan(/--(#{TAG_CATEGORIES.join("|")})-tag(?:-hover)?-color\s*:\s*(#[0-9a-fA-F]{3,8})/)
          .map { |cat, hex| "#{path.basename}: --#{cat}-tag-color is #{hex}" }
      end
      assert_empty(literal, "a tag category colour is a value, not canon's name for it")
    end

    should "be canon's --mod-tag-<cat>-fg in the Modulation preset, for all five" do
      source = File.read(COLORS).gsub(COMMENT, " ")
      assert_match(/@each \$cat in #{TAG_CATEGORIES.join(', ')} \{/, source, "the five categories are mapped in one loop")
      assert_includes(source, "--\#{$cat}-tag-color: var(--mod-tag-\#{$cat}-fg);")
    end

    # Ruled 2026-12-03: the booru's pills take Technetium's radius, and both
    # take it from canon's --mod-pill-radius. A component that writes 999px, or
    # re-declares the token locally, agrees today and holds no link back to
    # canon; the preset copy is the one link, and the check above guards it.
    should "take every capsule radius from --mod-pill-radius" do
      sources = Dir[Rails.root.join("app/{components,interfaces}/**/*.scss")]
      literal = sources.flat_map do |path|
        File.read(path).gsub(COMMENT, " ").scan(/border-radius\s*:\s*(9{3,}px)|(--mod-pill-radius)\s*:\s*[^;{}]+;/)
          .map { |radius, token| "#{Pathname(path).relative_path_from(Rails.root)}: #{radius || "#{token} re-declared"}" }
      end
      assert_empty(literal, "a pill radius is canon's --mod-pill-radius; write var(--mod-pill-radius)")
    end

    should "leave the shared pill naming tokens, never values" do
      hexes = File.read(PILL).gsub(COMMENT, " ").scan(/#[0-9a-fA-F]{3,8}\b/)
      assert_empty(hexes, "modulation/_pill.scss carries a colour value; name the token instead")
    end
  end
end
