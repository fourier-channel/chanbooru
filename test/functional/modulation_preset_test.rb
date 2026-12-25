require "test_helper"

# The Modulation interface -- this fork's UI, and what the site serves.
#
# Danbooru.config.default_experience_preset is "historical" in test on purpose
# (the reasoning is recorded there), so these tests ask for Modulation the same
# way a real request gets it: with the parameter. The one thing that cannot be
# asserted that way -- that the default OUTSIDE test is Modulation -- is
# asserted directly against the config.
class ModulationPresetTest < ActionDispatch::IntegrationTest
  include TagQuarantineTestHelper

  # A LIVE post carrying a banished tag, which since 2026-09-24 exists only as
  # a released jailing: a post that GAINS a banished tag is jailed on the
  # spot (Post#jail_on_banished_tags), so creating one with the tag jails it,
  # and releasing it -- undelete, then take troll_jail off, the order
  # fourier-sampling's release uses -- leaves the banished tag on a live post.
  # Built that way here rather than with update_columns, so the fixture is a
  # state the site can actually reach.
  def released_post(tag_string, user)
    post = as(user) { create(:post, tag_string: tag_string) }
    as(user) do
      post.update!(is_deleted: false)
      as_the_jail { post.update!(tag_string: (post.tag_array - [Danbooru.config.troll_jail_tag]).join(" ")) }
    end
    post.reload
  end

  context "The Modulation preset" do
    setup do
      @user = travel_to(1.month.ago) { create(:user) }
      @post = as(@user) { create(:post, tag_string: "aaaa bbbb") }
    end

    context "preset resolution" do
      should "be the default everywhere the site actually runs" do
        Rails.env.stubs(:test?).returns(false)

        assert_equal("modulation", Danbooru.config.default_experience_preset)
        assert_equal("modulation", ExperiencePreset.default_preset)
      end

      should "render Modulation when asked for it" do
        get posts_path(preset: "modulation")

        assert_response :success
        assert_select "body[data-preset=?]", "modulation"
        assert_select ".modgal", 1
      end

      should "render the upstream interface when asked for historical" do
        get posts_path(preset: "historical")

        assert_response :success
        assert_select "body[data-preset=?]", "historical"
        assert_select ".modgal", 0
      end

      should "remember an explicit preset for the session" do
        get posts_path(preset: "modulation")
        assert_select "body[data-preset=?]", "modulation"

        # No parameter this time: the session carries it.
        get posts_path
        assert_select "body[data-preset=?]", "modulation"
      end

      should "let an explicit preset leave again" do
        get posts_path(preset: "modulation")
        get posts_path(preset: "historical")

        assert_select "body[data-preset=?]", "historical"
      end

      # The post view links out to a few upstream pages it has no Modulation form
      # for yet. Without this, following one would switch the whole session to
      # the old interface and leave the viewer there.
      should "not remember a preset marked as this-request-only" do
        get post_path(@post, preset: "historical", preset_sticky: 0)
        assert_select "body[data-preset=?]", "historical"

        get posts_path
        assert_select "body[data-preset=?]", ExperiencePreset.default_preset
      end

      should "fall back to the default for an unrecognised preset, not error" do
        get posts_path(preset: "nonsense")

        assert_response :success
        assert_select "body[data-preset=?]", ExperiencePreset.default_preset
      end
    end

    context "the gallery" do
      should "render the themed index" do
        get posts_path(preset: "modulation")

        assert_response :success
        assert_select ".modgal-card", 1
        assert_select ".modgal-related-link", 0
      end

      # The blacklist is applied client-side, so these attributes ARE the
      # blacklist on this page: without them a viewer's rules match nothing.
      should "carry the blacklist attributes on every card" do
        get posts_path(preset: "modulation")

        assert_select ".modgal-card[data-tags][data-rating][data-uploader-id]", 1
      end

      should "render the blocklist control, in the header" do
        get_auth posts_path(preset: "modulation"), @user

        assert_response :success
        assert_select "#blacklist-box", 1
        assert_select "header#top .modnav-corner #blacklist-box", 1
      end
    end

    context "the post page" do
      should "render the single-cell view" do
        get post_path(@post, preset: "modulation")

        assert_response :success
        assert_select ".modulation", 1
        assert_select ".mod-stage", 1
      end

      # The action row is rendered by the client from the embedded payload -- the
      # same renderer that runs after a client-side navigation, so there is only
      # one of it. What the server owes is the region and the data; asserting on
      # the buttons here would be asserting that a browser ran.
      should "hand the client what the action row is built from" do
        get post_path(@post, preset: "modulation")

        assert_select "[data-region=actions]", 1
        payload = JSON.parse(css_select(".modulation").first["data-payload"])
        assert_not_nil(payload["score"])
        assert_not_nil(payload["fav"])
        assert_equal(2, payload["score"].values_at("total", "can_vote").size)
      end

      # The blacklist attaches here rather than to the article, so that hiding a
      # post hides its image and not the whole page.
      should "carry the blacklist attributes on the media container" do
        get post_path(@post, preset: "modulation")

        assert_select ".mod-blacklist-target[data-tags][data-rating]", 1
        assert_select ".modulation[data-tags]", 0
      end

      should "render the comment section" do
        get post_path(@post, preset: "modulation")

        assert_select "#mod-comments", 1
      end
    end

    context "the sign-in page" do
      should "offer both the Matrix panel and the booru form" do
        get login_path(preset: "modulation")

        assert_response :success
        assert_select ".mxsign", 1
        assert_select ".modlogin-form input[name=?]", "session[name]", 1
      end

      should "open the Matrix panel unlinked when the request carries no identity" do
        get login_path(preset: "modulation")

        assert_select ".mxsign.is-linked", 0
        assert_select "[data-act=popup]", 1
      end

      # The frame is rendered only where the provider positively permits framing,
      # which is decided server-side (MatrixSigninFrameability) and is "no" here.
      # Showing a frame a provider will refuse means a blank box on the login
      # page; the button is the path that always works.
      should "not render a frame when framing is not permitted" do
        get login_path(preset: "modulation")

        assert_select "[data-region=frame]", 0
        assert_select "button[data-act=popup]", 1
        # ...and a plain link for anyone without JS, which is why .mxsign-button
        # appears twice and is not what to count here.
        assert_select "noscript a.mxsign-button", 1
      end

      # An already-verified request should not be asked to sign in again.
      should "open the Matrix panel linked when the request carries an identity" do
        get login_path(preset: "modulation"), headers: { "X-Fourier-Identity" => "@alice:41chan.net" }

        assert_select ".mxsign.is-linked", 1
        assert_select "[data-region=id]", text: "@alice:41chan.net"
        assert_select "[data-region=frame]", 0
      end

      # Signing out has to put the panel back without reloading, so the sign-in
      # affordances are rendered even when linked -- hidden, not absent.
      should "offer a Matrix sign-out when linked, and keep sign-in restorable" do
        get login_path(preset: "modulation"), headers: { "X-Fourier-Identity" => "@alice:41chan.net" }

        assert_select "[data-act=logout]", 1
        assert_select "[data-region=fallback][hidden]", 1
        assert_select "[data-region=linked]:not([hidden])", 1
      end

      should "hide the sign-out affordance when not linked" do
        get login_path(preset: "modulation")

        assert_select "[data-region=linked][hidden]", 1
        assert_select "[data-region=fallback]:not([hidden])", 1
      end

      should "leave the upstream login page alone under historical" do
        get login_path(preset: "historical")

        assert_response :success
        assert_select ".mxsign", 0
        assert_select "input[name=?]", "session[name]", 1
      end
    end

    context "the identity endpoint" do
      should "report not linked without a verified identity" do
        get fourier_identity_path(format: :json)

        assert_response :success
        assert_equal(false, response.parsed_body["linked"])
        assert_nil(response.parsed_body["matrix_id"])
      end

      should "report the identity the request carries" do
        get fourier_identity_path(format: :json), headers: { "X-Fourier-Identity" => "@alice:41chan.net" }

        assert_response :success
        assert_equal(true, response.parsed_body["linked"])
        assert_equal("@alice:41chan.net", response.parsed_body["matrix_id"])
      end
    end

    context "the category tag bucket" do
      should "ship artist, character and copyright tags in the payload" do
        as(@user) do
          create(:tag, name: "kokuma", category: TagCategory::ARTIST)
          create(:tag, name: "ren", category: TagCategory::CHARACTER)
          create(:tag, name: "fourier_project", category: TagCategory::COPYRIGHT)
          @tagged = create(:post, tag_string: "kokuma ren fourier_project plaintag")
        end

        get post_modulation_path(@tagged, format: :json)

        assert_response :success
        cats = response.parsed_body["cat_tags"]
        assert_equal(["kokuma"], cats["artist"])
        assert_equal(["ren"], cats["character"])
        assert_equal(["fourier_project"], cats["copyright"])

        # Every category tag is also in a provenance bucket -- that is what
        # lets the client keep its colour and drop it from the general flow.
        bucket_tags = response.parsed_body["tags"].values.flatten
        %w[kokuma ren fourier_project].each { |t| assert_includes(bucket_tags, t) }
      end

      should "not leak a private creator tag through the category lookup" do
        as(@user) do
          create(:tag, name: "secret_artist", category: TagCategory::ARTIST)
          @tagged = create(:post, tag_string: "plaintag")
          FourierTagSource.record_partition!(@tagged, { creator: ["secret_artist"] }, @user)
        end

        get post_modulation_path(@tagged, format: :json)

        assert_response :success
        assert_not_includes(response.parsed_body["cat_tags"].fetch("artist", []), "secret_artist")
      end
    end

    context "view settings" do
      should "default to fit with the tags panel collapsed" do
        get post_modulation_path(@post, format: :json)

        assert_response :success
        assert_equal(ModulationSetting.defaults, response.parsed_body["settings"])
        assert_equal("fit", response.parsed_body["settings"]["image_cap"])
        assert_equal(false, response.parsed_body["settings"]["tags_expanded"])
      end

      should "persist in the sidecar row for a signed-in viewer" do
        login_as(@user)
        patch modulation_settings_path(format: :json), params: { tags_expanded: "true", image_cap: "screen" }

        assert_response :success
        assert_equal("screen", response.parsed_body["image_cap"])
        assert_equal(true, response.parsed_body["tags_expanded"])
        assert_equal("screen", ModulationSetting.find_by!(user_id: @user.id).image_cap)

        get post_modulation_path(@post, format: :json)
        assert_equal(true, response.parsed_body["settings"]["tags_expanded"])
      end

      should "persist in the session for an anonymous viewer" do
        patch modulation_settings_path(format: :json), params: { tags_expanded: "true" }

        assert_response :success
        get post_modulation_path(@post, format: :json)
        assert_equal(true, response.parsed_body["settings"]["tags_expanded"])
        assert_equal(0, ModulationSetting.count)
      end

      should "drop an unknown image cap rather than store it" do
        login_as(@user)
        patch modulation_settings_path(format: :json), params: { image_cap: "yuge" }

        assert_response :success
        assert_equal("fit", response.parsed_body["image_cap"])
        assert_nil(ModulationSetting.find_by(user_id: @user.id))
      end
    end

    context "tag banishment" do
      setup do
        banish_tags!("gore")
        @admin = create(:admin_user)
        @released = released_post("gore plaintag", @admin)
      end

      should "withhold banished names from the modulation payload by default" do
        get post_modulation_path(@released, format: :json)

        assert_response :success

        tags = response.parsed_body["tags"].values.flatten
        assert_not_includes(tags, "gore")
        assert_includes(tags, "plaintag")
      end

      # No reveal (operator, relayed 2026-10-12): the booru never shows a
      # banished name, to an admin either, and there is no toggle to store.
      should "withhold them from an admin too" do
        login_as(@admin)
        get post_modulation_path(@released, format: :json)
        assert_not_includes(response.parsed_body["tags"].values.flatten, "gore")
      end

      should "store no reveal setting for anyone" do
        [@user, @admin].each do |user|
          ModulationSetting.record!(user, nil, { "reveal_banished" => "true" })
          assert_nil(ModulationSetting.find_by(user_id: user.id), user.level_string)
        end
      end

      should "keep banished names out of the tag listing, even for a signed-in admin" do
        login_as(@admin)
        get tags_path(format: :json, search: { name_matches: "gore" })

        assert_response :success
        assert_equal([], response.parsed_body)
      end

      should "not autocomplete a banished name" do
        get autocomplete_index_path(search: { query: "gor", type: "tag_query" })

        assert_response :success
        assert_not_includes(response.parsed_body.css("li").pluck("data-autocomplete-value"), "gore")
      end

      # The enforced list is gone (operator, 2026-10-13): server withholding
      # is the gate, and the person's own blocklist is the only filter.
      should "send no site-enforced rules to the page" do
        get posts_path(preset: "modulation")

        assert_response :success
        assert_select ".blacklist-enforced, .blacklist-censor", 0
        init = css_select("#blacklist-box").first["x-init"]
        assert_match(/\Ablacklist\.initialize\(\[\], \{/, init)
        assert_raises(NoMethodError) { Danbooru.config.enforced_blacklist }
      end

      should "start a new account's own blocklist empty" do
        assert_equal("", User::DEFAULT_BLACKLIST)
        assert_equal([], User.anonymous.blocklist)
      end
    end

    context "the search panel memory" do
      should "remember an explicit sort and reapply it to a bare search" do
        get posts_path(preset: "modulation", tags: "aaaa order:score")
        assert_response :success

        get posts_path(preset: "modulation", tags: "aaaa")
        assert_response :success
        assert_select ".modgal-sort option[value=score][selected]", 1
        # The input shows what actually ran: memory is visible, not sneaky.
        assert_select "input.modgal-search-input[value=?]", "aaaa order:score"
      end

      should "clear the remembered sort on reset, and stay cleared" do
        get posts_path(preset: "modulation", tags: "aaaa order:score")
        get posts_path(preset: "modulation", tags: "aaaa", sort_reset: "1")
        assert_response :success
        assert_select ".modgal-sort option[selected]", 0

        get posts_path(preset: "modulation", tags: "aaaa")
        assert_select ".modgal-sort option[selected]", 0
      end

      # SUPERSEDED 2026-09-07. The panel used to remember a deleted TOGGLE and
      # widen a status-less query to status:any on the viewer's behalf, so a
      # search could quietly return something other than what it said. The
      # operator ruled that viewing deleted posts is its own SEARCH. What this
      # proves now is that the memory is really gone, not merely hidden.
      should "not remember deleted posts: they are asked for in the search" do
        @deleted = as(@user) { create(:post, tag_string: "aaaa") }
        @deleted.update!(is_deleted: true)
        login_as(@user)

        get posts_path(preset: "modulation", tags: "aaaa")
        assert_select ".modgal-card", 1

        # The old lever, pulled: it must no longer do anything at all.
        get posts_path(preset: "modulation", tags: "aaaa", show_deleted: "1")
        assert_select ".modgal-card", 1

        # And it must not have been remembered for the next search either.
        get posts_path(preset: "modulation", tags: "aaaa")
        assert_select ".modgal-card", 1

        # Asking in the SEARCH is how you see them.
        get posts_path(preset: "modulation", tags: "aaaa status:any")
        assert_select ".modgal-card", 2

        # And that stays a property of the search, not of the panel.
        get posts_path(preset: "modulation", tags: "aaaa")
        assert_select ".modgal-card", 1
      end

      should "have no this-search row at all" do
        login_as(@user)
        get posts_path(preset: "modulation", tags: "aaaa")
        assert_select ".modgal-related", 0
        assert_select ".modgal-related-link", 0
      end

      should "leave the API untouched by panel memory" do
        get posts_path(preset: "modulation", tags: "aaaa order:score")

        get posts_path(tags: "aaaa", format: :json)
        assert_response :success
      end
    end

    context "the gallery cards" do
      # The creator as their tag, exactly as it is searched, linked to its
      # posts and beside the card's own link (Developer, 2026-12-12, #1339).
      should "credit the creator by their tag, linked to its posts, and ship the hover category map" do
        as(@user) do
          create(:tag, name: "ko_kuma", category: TagCategory::ARTIST)
          @arted = create(:post, tag_string: "ko_kuma plaintag")
        end

        get posts_path(preset: "modulation", tags: "plaintag")

        assert_response :success
        assert_select ".modgal-card[data-id=?] > a.modgal-card-artist[href=?]", @arted.id.to_s, posts_path(tags: "ko_kuma"), text: "ko_kuma"
        assert_select ".modgal-card-link .modgal-card-artist", 0
        assert_select ".modgal-panel .modgal-gridbox > .modgal-grid", 1
        assert_select ".modgal-grid[data-tag-categories]", 1
      end

      should "keep banished names out of the hover category map" do
        banish_tags!("gore")
        released_post("gore plaintag", @user)

        get posts_path(preset: "modulation", tags: "plaintag")

        assert_response :success
        map = css_select(".modgal-grid").first["data-tag-categories"]
        assert_not_includes(map, "gore")
        assert_includes(map, "plaintag")
      end
    end

    context "the session bar" do
      should "render the manage-session control and the bar, closed by default" do
        get posts_path(preset: "modulation")

        assert_response :success
        assert_select "#modnav-session-toggle", 1
        assert_select "#modnav-session[data-observation]", 1
        assert_select "#modnav-session[hidden]", 1
        # The bar is the ONE login/logout point; the old Login pill is gone.
        assert_select "#modnav-login", 0
      end

      should "stay open when the remembered state says open" do
        patch modulation_settings_path(format: :json), params: { session_bar_open: "true" }
        get posts_path(preset: "modulation")

        assert_select "#modnav-session", 1
        assert_select "#modnav-session[hidden]", 0
      end

      should "report the signed-in session with digests, never raw cookies" do
        login_as(@user)
        get modulation_session_status_path(format: :json)

        assert_response :success
        booru = response.parsed_body["booru"]
        assert_equal("cookie:#{Danbooru.config.session_cookie_name}", booru["expect"])
        assert_equal(booru["expect"], booru["observed"])
        assert_equal(true, booru["signed_in"])
        assert_equal(@user.name, booru["name"])
        assert_match(/\A\h{8}\z/, booru["digest"])
      end

      should "observe a held-but-unverified matrix cookie as stale, not signed out" do
        cookies["fourier_session"] = "deadbeefcafe"
        get modulation_session_status_path(format: :json)

        matrix = response.parsed_body["matrix"]
        assert_equal("cookie:fourier_session", matrix["observed"])
        assert_equal("stale", matrix["gate"])
        assert_equal(false, matrix["linked"])
        assert_not_includes(response.body, "deadbeefcafe")
      end

      should "force-delete the fourier cookie on matrix logout" do
        cookies["fourier_session"] = "deadbeefcafe"
        post modulation_matrix_logout_path

        assert_response :no_content
        assert_includes(response.headers["Set-Cookie"].to_s, "fourier_session")
      end
    end

    context "the header" do
      should "render Modulation nav pills, with Creators in the artist category" do
        get posts_path(preset: "modulation")

        assert_response :success
        assert_select ".modnav-pill", minimum: 5
        assert_select "a.modnav-pill--artist", text: /Creators/
      end

      should "leave the upstream header alone under historical" do
        get posts_path(preset: "historical")

        assert_select ".modnav-pill", 0
        assert_select "#main-menu", 1
      end
    end

    # The browsing tier: a restricted viewer can see any post they are handed a
    # link to, and can search as often as they like -- they just cannot walk the
    # archive. See Danbooru.config.full_browsing_level.
    context "the browsing tier" do
      setup do
        @restricted = create(:restricted_user)
        @member = create(:user)
        # A restricted viewer is in safe mode, which withholds the factory's
        # default rating from every single-post door; the tier is what these
        # tests are about, so the post is one safe mode shows.
        as(@user) { @post.update!(rating: "g") }
      end

      # A new account starts at Member (#1149), so it browses freely; what
      # holds it back until it is age-checked is the safe mode lock, not the
      # browsing tier.
      should "start new accounts at the threshold" do
        assert_equal(User::Levels::MEMBER, User.new.level)
        assert(User.new.can_browse_freely?)
        assert(@member.can_browse_freely?)
        assert_not(@restricted.can_browse_freely?)
      end

      should "give a restricted viewer one page of posts" do
        get_auth posts_path(preset: "modulation"), @restricted
        assert_response :success

        get_auth posts_path(preset: "modulation", page: 2), @restricted
        assert_response :gone
      end

      # The "full account" note says there is more to browse. It is decided
      # by whether a further VISIBLE post exists, not by the count: a tag's
      # count includes posts the viewer cannot see (operator, 2026-10-17), and
      # a full account would not show those either.
      context "the cut-off note" do
        # Rating g: a Restricted account browses in safe mode (SessionLoader#set_safe_mode).
        setup do
          Danbooru.config.stubs(:restricted_browsing_per_page).returns(2)
          Danbooru.config.stubs(:restricted_tags).returns(["capnote_gated"])
          as(@member) { create_list(:post, 2, tag_string: "capnote", rating: "g") }
          as(@member) { create(:post, tag_string: "capnote capnote_gated", rating: "g") }
        end

        should "not claim more to browse when the rest is hidden from everyone at this level" do
          get_auth posts_path(preset: "modulation", tags: "capnote"), @restricted
          assert_response :success
          assert_select ".modgal-capped", 0
        end

        should "never show a full account the note" do
          as(@member) { create(:post, tag_string: "capnote", rating: "g") }
          get_auth posts_path(preset: "modulation", tags: "capnote", limit: 2), @member
          assert_response :success
          assert_select ".modgal-capped", 0
        end

        # The probe is unordered: under order:random the page samples, and a
        # sorted probe would order every matching row.
        should "decide it without the page's order" do
          as(@member) { create(:post, tag_string: "capnote", rating: "g") }
          probes = []
          collect = ->(*, payload) { probes << payload[:sql] if payload[:sql].match?(/\ASELECT "posts"\."id" FROM/) && payload[:sql].include?("OFFSET") }
          ActiveSupport::Notifications.subscribed(collect, "sql.active_record") do
            get_auth posts_path(preset: "modulation", tags: "capnote order:random"), @restricted
          end

          assert_response :success
          assert_select ".modgal-capped", 1
          assert_not_empty probes, "fixture: the probe ran"
          assert probes.none? { |sql| sql.include?("random()") }, probes.join("\n")
        end

        should "say so when a further visible post exists" do
          as(@member) { create(:post, tag_string: "capnote", rating: "g") }
          get_auth posts_path(preset: "modulation", tags: "capnote"), @restricted
          assert_response :success
          assert_select ".modgal-capped", 1
        end
      end

      # A cursor page (b<id> / a<id>) reads as page 1 to a number check
      # ("b123".to_i is 0), and the paginator then serves the posts past it:
      # page 2 onward, for the tier that gets one page.
      should "refuse a restricted viewer a cursor page" do
        posts = as(@member) { create_list(:post, 3, tag_string: "cursor_probe") }

        get_auth posts_path(preset: "modulation", tags: "cursor_probe", page: "b#{posts.last.id}"), @restricted
        assert_response 410
        get_auth posts_path(preset: "modulation", tags: "cursor_probe", page: "a#{posts.first.id}"), @restricted
        assert_response 410

        get_auth posts_path(preset: "modulation", tags: "cursor_probe", page: "b#{posts.last.id}"), @member
        assert_response :success
      end

      should "refuse a signed-out viewer a cursor page" do
        posts = as(@member) { create_list(:post, 3, tag_string: "cursor_probe") }

        get posts_path(preset: "modulation", tags: "cursor_probe", page: "b#{posts.last.id}")
        assert_response 410
        get posts_path(format: :json, tags: "cursor_probe", page: "a#{posts.first.id}")
        assert_response 410
      end

      should "let a full account page past the first" do
        get_auth posts_path(preset: "modulation", page: 2), @member

        assert_response :success
      end

      # Otherwise the whole restriction is one query parameter wide.
      should "clamp a restricted viewer's page size, including an explicit limit" do
        set = PostSets::Post.new("", 1, 200, user: @restricted)

        assert_equal(Danbooru.config.restricted_browsing_per_page, set.per_page)
        assert_equal(1, @restricted.listing_page_limit)
      end

      should "not clamp a full account" do
        set = PostSets::Post.new("", 1, 200, user: @member)

        assert_equal(200, set.per_page)
        assert_operator(@member.listing_page_limit, :>, 1)
      end

      # Regression: page 1 is the LAST page this viewer may reach, and the
      # paginator once switched to sequential_after mode there -- whose
      # records are reversed. Every signed-out visitor saw the gallery
      # oldest-first, on every request, silently (paginator_test.rb).
      should "show a restricted viewer the newest posts first, like everyone else" do
        posts = as(@user) { create_list(:post, 4, tag_string: "ordering_probe") }
        newest_first = posts.map(&:id).sort.reverse

        restricted_ids = PostSets::Post.new("ordering_probe", 1, 10, user: @restricted).posts.map(&:id)
        member_ids = PostSets::Post.new("ordering_probe", 1, 10, user: @member).posts.map(&:id)

        assert_equal(newest_first, restricted_ids)
        assert_equal(newest_first, member_ids, "the two tiers must not disagree about order")
      end

      # Every listing, not only posts (operator, 2026-10-18): the tier bounds
      # the tag list as it bounds the gallery.
      should "bound every other list as well" do
        get_auth tags_path(page: 2), @restricted
        assert_response 410

        get_auth tags_path(page: 2), @member
        assert_response :success
      end

      should "show a restricted viewer a post they are linked to, without neighbours" do
        get_auth post_path(@post, preset: "modulation"), @restricted

        assert_response :success
        assert_select ".mod-stage", 1
        assert_select "#mod-comments", 1

        payload = JSON.parse(css_select(".modulation").first["data-payload"])
        assert_equal(false, payload["can_browse"])
        assert_empty(payload["presets"])
      end

      # The flank candidates carry tags, so withholding the neighbours must
      # withhold their tags too: none of a neighbour's in the page or the
      # navigation payload.
      should "hand a restricted viewer no flank candidates, nor any neighbour's tags" do
        as(@user) { create(:post, tag_string: "aaaa only_on_the_neighbour") }

        get_auth post_path(@post, preset: "modulation"), @restricted
        assert_response :success
        payload = JSON.parse(css_select(".modulation").first["data-payload"])
        assert_empty(payload["presets"])
        assert_empty(payload["candidates"])
        assert_not_includes(response.body, "only_on_the_neighbour")

        get_auth post_modulation_path(@post, format: :json), @restricted
        assert_response :success
        assert_empty(response.parsed_body["presets"])
        assert_empty(response.parsed_body["candidates"])
        assert_not_includes(response.body, "only_on_the_neighbour")
      end

      should "hand a signed-out viewer no flank candidates" do
        as(@user) { create(:post, tag_string: "aaaa only_on_the_neighbour") }

        get post_modulation_path(@post, format: :json)
        assert_response :success
        assert_empty(response.parsed_body["presets"])
        assert_empty(response.parsed_body["candidates"])
        assert_not_includes(response.body, "only_on_the_neighbour")
      end

      should "give a full account the post neighbours" do
        get_auth post_path(@post, preset: "modulation"), @member

        payload = JSON.parse(css_select(".modulation").first["data-payload"])
        assert_equal(true, payload["can_browse"])
        assert_not_empty(payload["presets"])
      end

      # The page embeds the same payload the client fetches afterwards, so the
      # first draw and every later one read one shape. The pool the engine
      # matches the candidates in is one element; the centre is still the
      # only element carrying a post's attributes in the markup.
      should "give a full account flank candidates, embedded and fetched alike" do
        neighbour = as(@user) { create(:post, tag_string: "aaaa bbbb") }

        get_auth post_path(@post, preset: "modulation", q: "aaaa"), @member
        assert_response :success
        embedded = JSON.parse(css_select(".modulation").first["data-payload"])
        assert_select "[data-region=flank-pool]", 1
        assert_select ".mod-blacklist-target[data-tags][data-rating]", 1
        assert_select "[data-region=flank-pool] [data-tags]", 0

        get_auth post_modulation_path(@post, format: :json, q: "aaaa"), @member
        fetched = response.parsed_body

        assert_includes(embedded["candidates"].keys, neighbour.id.to_s)
        assert_equal(embedded["candidates"], fetched["candidates"])
        assert_equal(embedded["presets"], fetched["presets"])
      end
    end

    context "the navigation payload" do
      should "carry everything the client re-renders a post from" do
        get post_modulation_path(post_id: @post.id), as: :json

        assert_response :success
        payload = response.parsed_body

        assert_equal(@post.id, payload["id"])
        assert_equal(@post.rating, payload["rating"])
        assert_equal("active", payload["status"])
        assert_not_nil(payload["score"])
        assert_not_nil(payload["fav"])
        assert_not_nil(payload["blacklist"])
        assert_not_nil(payload["more"])
      end

      # A private creator tag is its row alone, outside tag_string (the
      # tunnel's shape); publishing it here would put a prompt term in the
      # page source of the default view. A name the prompt holds that is ALSO
      # on the public list is public to everyone (operator ruling 2026-10-19).
      should "not publish private creator tags to an anonymous caller" do
        FourierTagSource.create!(post: @post, tag: "secret_prompt_tag", source: FourierTagSource::CREATOR, status: FourierTagSource::APPROVED, public: false)
        FourierTagSource.create!(post: @post, tag: "listed_prompt_tag", source: FourierTagSource::CREATOR, status: FourierTagSource::APPROVED, public: false)
        @post.update!(tag_string: "aaaa bbbb listed_prompt_tag")

        get post_modulation_path(post_id: @post.id), as: :json

        assert_response :success
        data_tags = response.parsed_body.dig("blacklist", "data-tags").to_s.split
        assert_not_includes(data_tags, "secret_prompt_tag")
        assert_not_includes(response.body, "secret_prompt_tag")
        assert_includes(data_tags, "aaaa")
        assert_includes(data_tags, "listed_prompt_tag")
      end

      # Regression: the comment section renders a form partial for anyone who may
      # comment, and partial lookup follows the request format -- so this path
      # 406'd for every logged-in viewer and nobody else.
      should "render for a logged-in viewer, who gets the comment form" do
        get_auth post_modulation_path(post_id: @post.id, format: :json), @user

        assert_response :success
        assert_match(/new-comment/, response.parsed_body["comments_html"].to_s)
      end

      # The other side of the same gate: withholding a creator's own tags from
      # them would make the feature useless rather than private. The creator
      # is who made the post -- here the person who uploaded it, with no
      # creator recorded (FourierCreatorPrivacy) -- not whoever added the row.
      should "publish a private tag back to the creator who uploaded it" do
        FourierTagSource.create!(post: @post, tag: "secret_prompt_tag", source: FourierTagSource::CREATOR, status: FourierTagSource::APPROVED, public: false, added_by: @user.id)
        @post.update!(tag_string: "aaaa bbbb secret_prompt_tag")
        @post.update_columns(uploader_id: @user.id)

        get_auth post_modulation_path(post_id: @post.id, format: :json), @user

        assert_response :success
        assert_includes(response.parsed_body.dig("blacklist", "data-tags").to_s.split, "secret_prompt_tag")
      end
    end
  end
end
