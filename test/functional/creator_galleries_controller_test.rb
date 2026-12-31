# frozen_string_literal: true

require "test_helper"

class CreatorGalleriesControllerTest < ActionDispatch::IntegrationTest
  # What CreatorPrefixes says when the live list cannot be read: a path on
  # the server, an errno, the fix's command. For the log, never a page.
  BROKEN = "the creator-prefix list /srv/booru/config/creator_prefixes.yml cannot be read (EACCES). Fix: chmod 644 /srv/booru/config/creator_prefixes.yml " \
           "(the canon copy is fourier-basis ops/hetzner/danbooru/creator_prefixes.yml)"

  def edit_as(user, headers: @maple_header, **params)
    get_auth edit_creator_gallery_path(@gallery, view: "identity"), user, headers: headers, params: params
    assert_response :success
  end

  def show_as(user)
    user ? get_auth(creator_gallery_path(@gallery), user) : get(creator_gallery_path(@gallery))
    assert_response :success
  end

  context "The creator galleries controller" do
    setup do
      @gallery = CreatorGallery.create!(slug: "alice", matrix_id: "@alice:41chan.net", title: "Alice")
    end

    should "show a gallery publicly" do
      get creator_gallery_path(@gallery)
      assert_response :success
    end

    # The security-critical gate: writes are locked to the page's Matrix identity.
    should "forbid editing without a fourier identity" do
      get edit_creator_gallery_path(@gallery)
      assert_response 403
    end

    should "allow editing with the matching fourier identity" do
      get edit_creator_gallery_path(@gallery), headers: { "X-Fourier-Identity" => "@alice:41chan.net" }
      assert_response :success
    end

    should "forbid editing with a different fourier identity" do
      get edit_creator_gallery_path(@gallery), headers: { "X-Fourier-Identity" => "@mallory:41chan.net" }
      assert_response 403
    end

    # Stage-4 browser check (2026-10-09): a moderator, or the creator signed
    # in to the booru without the Matrix identity, got the bare "You do not
    # have permission"; the refusal's own sentence, with its remedy, is shown.
    should "tell a refused editor why, and what to do, on the 403 page" do
      [create(:moderator_user), create(:user)].each do |user|
        get_auth edit_creator_gallery_path(@gallery), user

        assert_response 403
        # The shared "Oh No!" error page (operator, 2026-10-10); the refusal is its details line.
        assert_select "h1", "Oh No!"
        assert_select "p", text: /This page can only be edited by its owner, or by an admin\./
        # The remedy names WHERE the sign-in button is (browser recheck, 2026-10-09).
        assert_select "p", text: %r{open http://\S+/creators/#{@gallery.slug}, use "Sign in with Matrix" there as the Matrix account it belongs to, then use Edit Gallery again}
        assert_select "p", text: /You do not have permission to visit this page/, count: 0
      end
    end

    # A 120-character size made the settings form, and so the edit page,
    # scroll sideways at phone width (stage-4 browser check, 2026-10-09).
    should "not size the title box from its maxlength" do
      get edit_creator_gallery_path(@gallery), headers: { "X-Fourier-Identity" => "@alice:41chan.net" }
      assert_select "input[data-cg-field='title'][maxlength='120']"
      assert_select "input[data-cg-field='title'][size]", 0

      get new_creator_gallery_path, headers: { "X-Fourier-Identity" => "@bob:41chan.net" }
      assert_response :success
      assert_select "input[name='creator_gallery[title]'][maxlength='120']"
      assert_select "input[name='creator_gallery[title]'][size]", 0
    end
  end

  # THE CREATION SCREEN (#4423): the new page is the gallery page itself,
  # each field typed where it will show, the later parts drawn as numbered
  # outlines. Without JavaScript it is a plain form posting to create.
  context "The creation screen" do
    setup do
      @bob = { "X-Fourier-Identity" => "@bob:41chan.net" }
    end

    should "put each field where it shows on the page, with today's defaults" do
      get new_creator_gallery_path, headers: @bob

      assert_response :success
      assert_select "form.cgnew[action='#{creator_galleries_path}'][method='post']" do
        assert_select ".cgnew-id .cgnew-avatar", text: "B"
        assert_select ".cgnew-id input[name='creator_gallery[title]'][placeholder='bob']"
        assert_select ".cgnew-about textarea[name='creator_gallery[bio]'][maxlength='4000']"
        assert_select "input[type='checkbox'][name='creator_gallery[show_contact]']"
        assert_select "input[type='checkbox'][name='creator_gallery[show_contact]'][checked]", 0
        assert_select "input[type='radio'][name='creator_gallery[page_private]'][value='false'][checked]"
        assert_select "input[type='radio'][name='creator_gallery[page_private]'][value='true'][checked]", 0
        assert_select "[data-part='4']", text: /Your banner/
        assert_select "[data-part='3 4']", minimum: 2
        assert_select "button[type='submit']", text: "Create page"
      end
      assert_select "[data-step-say='3']", text: "Step 3 brings your posts in. #{ArtistClaim::DIRECT_MATCH_RULE}"
      assert_select ".cgnew-staff", 0
      assert_select "input[name='creator_gallery[matrix_id]']", 0
      assert_select "input[name='creator_gallery[held_tag]']", 0
    end

    # Without the script the counters would show the count the page was drawn
    # with and never move, so they ship hidden and the script shows them.
    should "hide the character counters until the script runs" do
      get new_creator_gallery_path, headers: @bob

      assert_select ".cgnew-c[data-count]", 2
      assert_select ".cgnew-c[data-count='title'][data-js-only][hidden]"
      assert_select ".cgnew-c[data-count='bio'][data-js-only][hidden]"
    end

    should "say how to make a page when no Matrix identity came with the request" do
      get new_creator_gallery_path

      assert_response :success
      assert_select ".cgnew-foot", text: /Sign in with Matrix/
    end

    should "show the staff strip to an admin, and the held tag to the Owner alone" do
      get_auth new_creator_gallery_path, create(:admin_user)
      assert_select ".cgnew-staff input[name='creator_gallery[matrix_id]']"
      assert_select "input[name='creator_gallery[matrix_id]'][value]", 0
      assert_select "input[name='creator_gallery[held_tag]']", 0

      get_auth new_creator_gallery_path, create(:owner_user)
      assert_select ".cgnew-staff input[name='creator_gallery[matrix_id]']"
      assert_select ".cgnew-staff input[name='creator_gallery[held_tag]']"
    end

    should "keep everything typed when a create is refused, with the error at its field" do
      title = "x" * 121
      post creator_galleries_path, headers: @bob,
                                   params: { creator_gallery: { title: title, bio: "Hello", show_contact: "1", page_private: "true" }}

      assert_response 422
      assert_nil(CreatorGallery.find_by(matrix_id: "@bob:41chan.net"))
      assert_select "input[name='creator_gallery[title]'][value='#{title}']"
      assert_select "textarea[name='creator_gallery[bio]']", text: "Hello"
      assert_select "input[type='checkbox'][name='creator_gallery[show_contact]'][checked]"
      assert_select "input[type='radio'][name='creator_gallery[page_private]'][value='true'][checked]"
      assert_select ".cgnew-f--title .cgnew-error", text: /too long/
      assert_select ".cgnew-foot .cgnew-error", 0
    end

    should "put a page that already exists in the foot for its creator, and at the Matrix ID for an admin" do
      CreatorGallery.create!(slug: "bob", matrix_id: "@bob:41chan.net")

      post creator_galleries_path, headers: @bob, params: { creator_gallery: { title: "Bob again" }}
      assert_response 422
      assert_select ".cgnew-foot .cgnew-error", text: /already been taken/
      assert_select "input[name='creator_gallery[title]'][value='Bob again']"

      post_auth creator_galleries_path, create(:admin_user), params: { creator_gallery: { matrix_id: "@bob:41chan.net" }}
      assert_response 422
      assert_select ".cgnew-staff .cgnew-error", text: /already been taken/
      assert_select "input[name='creator_gallery[matrix_id]'][value='@bob:41chan.net']"
    end

    should "keep a refused held tag in the staff strip, with its reason there" do
      post_auth creator_galleries_path, create(:owner_user), params: { creator_gallery: { held_tag: "plain_name", title: "Kept" }}

      assert_response 422
      assert_select ".cgnew-staff .cgnew-error", text: /not a locked creator tag/
      assert_select "input[name='creator_gallery[held_tag]'][value='plain_name']"
      assert_select "input[name='creator_gallery[title]'][value='Kept']"
    end

    # The staff strip says "fill in one of these to make the page for someone
    # else": a Matrix ID typed by an admin is used even when the admin came
    # with a Matrix identity of their own, and the page is not linked to them.
    should "make the page for the Matrix ID an admin typed, even signed in with Matrix" do
      admin = create(:admin_user)
      post_auth creator_galleries_path, admin, params: { creator_gallery: { matrix_id: "@dora:41chan.net" }},
                                               headers: { "X-Fourier-Identity" => "@root:41chan.net" }

      made = CreatorGallery.find_by!(matrix_id: "@dora:41chan.net")
      assert_equal("dora", made.slug)
      assert_nil(made.user_id)
      assert_nil(CreatorGallery.find_by(matrix_id: "@root:41chan.net"))
    end

    # A browser sends each line break in a text box as two characters, while
    # its counter and maxlength count one, so a full About box would be
    # refused as too long unless line breaks are stored as one character.
    should "count a line break in the About text as one character" do
      hal = create(:user)
      bio = (["#{"a" * 99}\r\n"] * 40).join.chomp("\r\n")
      post_auth creator_galleries_path, hal, params: { creator_gallery: { bio: bio }},
                                             headers: { "X-Fourier-Identity" => "@hal:41chan.net" }

      made = CreatorGallery.find_by!(matrix_id: "@hal:41chan.net")
      assert_equal(bio.gsub("\r\n", "\n"), made.bio)
      assert_equal(3999, made.bio.length)
    end

    # Only an admin may name the Matrix ID: from anyone else a typed one is
    # ignored, so nobody can make a page under another person's ID.
    should "ignore a Matrix ID typed by someone who is not an admin" do
      fay = create(:user)
      post_auth creator_galleries_path, fay, params: { creator_gallery: { matrix_id: "@gus:41chan.net" }},
                                             headers: { "X-Fourier-Identity" => "@fay:41chan.net" }

      made = CreatorGallery.find_by!(matrix_id: "@fay:41chan.net")
      assert_equal("fay", made.slug)
      assert_equal(fay.id, made.user_id)
      assert_nil(CreatorGallery.find_by(matrix_id: "@gus:41chan.net"))
    end

    # Matrix IDs are compared without letter case, as FourierIdentity.matches?
    # does: an admin typing their own ID in another case makes their own page.
    should "link the page when an admin types their own Matrix ID in another letter case" do
      admin = create(:admin_user)
      post_auth creator_galleries_path, admin, params: { creator_gallery: { matrix_id: "@root:41chan.net" }},
                                               headers: { "X-Fourier-Identity" => "@Root:41chan.net" }

      assert_equal(admin.id, CreatorGallery.find_by!(slug: "root").user_id)
    end

    should "name the next step after create: 3 for a linked creator, 2 otherwise" do
      carol = create(:user)
      post_auth creator_galleries_path, carol, params: { creator_gallery: { title: "Carol" }}, headers: { "X-Fourier-Identity" => "@carol:41chan.net" }
      assert_redirected_to edit_creator_gallery_path(CreatorGallery.find_by!(slug: "carol"), view: "identity")
      assert_match(/Next is step 3/, flash[:notice])
      assert_no_match(/step 2/, flash[:notice])

      # Unlinked: an admin making the page for someone else.
      post_auth creator_galleries_path, create(:admin_user), params: { creator_gallery: { title: "Erin", matrix_id: "@erin:41chan.net" }}
      assert_redirected_to edit_creator_gallery_path(CreatorGallery.find_by!(slug: "erin"), view: "identity")
      assert_match(/Next is step 2/, flash[:notice])
    end

    # Step 3's rule is written once: the creation screen and the identity
    # view it lands on both say ArtistClaim::DIRECT_MATCH_RULE.
    should "say the step-3 rule on the identity view in the same words as the creation screen" do
      CreatorGallery.create!(slug: "bob", matrix_id: "@bob:41chan.net")
      get edit_creator_gallery_path(CreatorGallery.find_by!(slug: "bob"), view: "identity"), headers: @bob

      assert_response :success
      assert_select "li", text: /Your creator names\..*#{Regexp.escape(ArtistClaim::DIRECT_MATCH_RULE)}/
    end
  end

  # THE LAYOUT (Creator Gallery rebuild, 2026-10-23): the editor's candidate
  # list, its save, the API's one-post door, and what a signed-out viewer of
  # the page is granted. Answers are read as JSON and recorded state.
  context "The gallery layout" do
    setup do
      @tunnel = create(:contributor_user)
      @gallery = CreatorGallery.create!(slug: "alice", matrix_id: "@alice:41chan.net", title: "Alice")
      @alice = { "X-Fourier-Identity" => "@alice:41chan.net" }
      @posts = Array.new(6) do |i|
        post = as(@tunnel) { create(:post, uploader: @tunnel, tag_string: "night neon #{i.even? ? "rain" : "snow"}", rating: "g") }
        FourierPostCreator.create!(post: post, mxid: @gallery.matrix_id, recorded_by: @tunnel.id)
        post
      end
      @look = {
        headline: "After Hours", subline: "", banner: { post_id: @posts[0].id, y: 50 }, depth: { blur: 18, dim: 45, parallax: 40 },
        hero: { tags: %w[night], effect: "glide", dir: "left", hold: 5, cells: 5, posts: @posts.map(&:id) },
        layout: "4",
        minis: [{ tag: "rain", effect: "slide", dir: "left", hold: 4, posts: [@posts[0].id] },
                { tag: "snow", effect: "fade", dir: "up", hold: 4, posts: [@posts[1].id] },
                { tag: "neon", effect: "drift", dir: "down", hold: 4, posts: [@posts[2].id] },
                { tag: "night", effect: "flip", dir: "right", hold: 4, posts: [@posts[3].id] }],
      }
    end

    should "answer the editor's candidate list for a band's tags, newest first" do
      get edit_creator_gallery_path(@gallery, format: :json), params: { tags: "night rain" }, headers: @alice

      assert_response :success
      assert_equal([@posts[4], @posts[2], @posts[0]].map(&:id), response.parsed_body["slides"].pluck("id"))
      assert_equal(3, response.parsed_body["total"])
      assert_equal(300, response.parsed_body["cap"])
    end

    # A post's applied view (item 8), per place: saved with the look for the
    # posts it puts in each place, kept per place and post, and drawn to a
    # signed-out visitor as the creator left it.
    should "save the views the look sends, each in its place, and leave them when a Save sends none" do
      views = [{ place: "banner", post_id: @posts[0].id, flip_h: true, flip_v: false, x: 120, y: -50, scale: 900, stretch: 1100 },
               { place: "mini", post_id: @posts[2].id, flip_h: false, flip_v: true, x: 0, y: 0, scale: 1000, stretch: 1000 },
               { place: "hero", post_id: @posts[2].id, flip_h: false, flip_v: false, x: 0, y: 300, scale: 1500, stretch: 1000 }]
      patch creator_gallery_path(@gallery), params: { layout: @look.merge(views: views) }, headers: @alice, as: :json

      assert_response :success
      assert_equal([["banner", @posts[0].id, true, false, 120, -50, 900, 1100], ["hero", @posts[2].id, false, false, 0, 300, 1500, 1000],
                    ["mini", @posts[2].id, false, true, 0, 0, 1000, 1000]],
                   @gallery.creator_gallery_post_views.order(:place, :post_id).pluck(:place, :post_id, :flip_h, :flip_v, :x, :y, :scale, :stretch))

      patch creator_gallery_path(@gallery), params: { layout: @look }, headers: @alice, as: :json
      assert_response :success
      assert_equal(3, @gallery.creator_gallery_post_views.count)
    end

    # params.expect drops a key it does not know (it passes no
    # on_unpermitted), so a field outside the view's own is never written.
    should "refuse a view out of range, naming the remedy and writing nothing, and keep only a view's own fields" do
      patch creator_gallery_path(@gallery), params: { layout: @look.merge(headline: "Turned", views: [{ place: "banner", post_id: @posts[0].id, scale: 5000 }]) }, headers: @alice, as: :json

      assert_response 422
      assert_equal(["Post ##{@posts[0].id}'s view has a scale of 5000; it must be a whole number from 200 to 4000. Press Reset on the view, or bring it back in range."],
                   response.parsed_body["problems"])
      assert_equal(0, @gallery.creator_gallery_post_views.count)
      assert_not_equal("Turned", @gallery.reload.settings["headline"])

      patch creator_gallery_path(@gallery), params: { layout: @look.merge(views: [{ place: "banner", post_id: @posts[0].id, x: 10, rotation: 90 }]) }, headers: @alice, as: :json
      assert_response :success
      assert_equal([{ place: "banner", post_id: @posts[0].id, flip_h: false, flip_v: false, x: 10, y: 0, scale: 1000, stretch: 1000 }], CreatorGalleryLayout.new(@gallery.reload).views)
    end

    should "keep the candidate list behind the owner gate" do
      get edit_creator_gallery_path(@gallery, format: :json), params: { tags: "night" }, headers: { "X-Fourier-Identity" => "@mallory:41chan.net" }
      assert_response 403
    end

    should "save the whole layout and the page fields at once" do
      patch creator_gallery_path(@gallery), params: { creator_gallery: { title: "Alice After Hours", bio: "", matrix_contact: "" }, layout: @look },
                                            headers: @alice, as: :json

      assert_response :success
      assert_equal({ "ok" => true, "harmonic_ids" => [] }, response.parsed_body)
      @gallery.reload
      assert_equal("Alice After Hours", @gallery.title)
      assert_equal("4", @gallery.settings["layout"])
      assert_equal(@posts.map(&:id), @gallery.creator_gallery_posts.where(band: "hero").order(:position).pluck(:post_id))
      assert_equal([@posts[3].id], @gallery.creator_gallery_posts.where(band: "mini4").pluck(:post_id))
    end

    should "refuse a layout with problems, naming each, and write nothing" do
      patch creator_gallery_path(@gallery), params: { creator_gallery: { title: "x" * 121 }, layout: @look.merge(hero: @look[:hero].merge(posts: @posts.first(2).map(&:id))) },
                                            headers: @alice, as: :json

      assert_response 422
      assert_equal({ "ok" => false, "problems" => ["The hero band holds 2 of the 5 posts it needs. Open Posts on the band and pick more.",
                                                   "Title is too long (maximum is 120 characters)"] }, response.parsed_body)
      assert_equal({}, @gallery.reload.settings)
      assert_equal("Alice", @gallery.title)
      assert_equal(0, @gallery.creator_gallery_posts.count)
    end

    # The page fields alone, without a layout (an API client): a refusal
    # names its problems, and never renders the editor half-built.
    should "refuse page fields with problems, naming them" do
      patch creator_gallery_path(@gallery), params: { creator_gallery: { title: "x" * 121 }}, headers: @alice
      assert_redirected_to edit_creator_gallery_path(@gallery)
      assert_equal("Title is too long (maximum is 120 characters)", flash[:notice])

      patch creator_gallery_path(@gallery), params: { creator_gallery: { title: "x" * 121 }}, headers: @alice, as: :json
      assert_response 422
      assert_equal({ "ok" => false, "problems" => ["Title is too long (maximum is 120 characters)"] }, response.parsed_body)
      assert_equal("Alice", @gallery.reload.title)
    end

    should "take a post off the one band named, and off every band when none is" do
      %w[hero mini1 mini2].each_with_index { |band, i| @gallery.creator_gallery_posts.create!(band: band, post: @posts[0], position: i) }

      delete creator_gallery_remove_post_path(@gallery, @posts[0].id), params: { band: "mini1", format: :json }, headers: @alice
      assert_response :success
      assert_equal(%w[hero mini2], @gallery.creator_gallery_posts.where(post_id: @posts[0].id).order(:band).pluck(:band))

      delete creator_gallery_remove_post_path(@gallery, @posts[0].id), params: { format: :json }, headers: @alice
      assert_equal(0, @gallery.creator_gallery_posts.count)
    end

    # A post may be on one miniband (operator, 2026-11-01), at both doors.
    should "refuse a post on a second miniband, saved or added, naming both and the remedy" do
      twice = @look.merge(minis: @look[:minis].each_with_index.map { |mini, i| (i == 3) ? mini.merge(posts: [@posts[3].id, @posts[0].id]) : mini })
      patch creator_gallery_path(@gallery), params: { layout: twice }, headers: @alice, as: :json

      assert_response 422
      assert_equal({ "ok" => false, "problems" => ["Post ##{@posts[0].id} is already on miniband 1. A post can be on one miniband only: take it off miniband 1 to put it on miniband 4, or leave it off miniband 4."] },
                   response.parsed_body)
      assert_equal(0, @gallery.creator_gallery_posts.count)

      @gallery.update!(settings: { "hero" => { "tags" => %w[night] }, "layout" => "4", "minis" => [{ "tag" => "rain" }, { "tag" => "neon" }] })
      @gallery.creator_gallery_posts.create!(band: "mini1", post: @posts[0], position: 0)
      post creator_gallery_add_post_path(@gallery), params: { post_id: @posts[0].id, band: "mini2", format: :json }, headers: @alice

      assert_response 422
      assert_equal(["Post ##{@posts[0].id} is already on miniband 1. A post can be on one miniband only: take it off miniband 1 to put it on miniband 2, or leave it off miniband 2."],
                   response.parsed_body["problems"])
      post creator_gallery_add_post_path(@gallery), params: { post_id: @posts[0].id, band: "hero", format: :json }, headers: @alice
      assert_response :success
      assert_equal(%w[hero mini1], @gallery.creator_gallery_posts.reorder(:band).pluck(:band))
    end

    should "refuse a layout save to anyone but the owner or an admin" do
      patch creator_gallery_path(@gallery), params: { layout: @look }, headers: { "X-Fourier-Identity" => "@mallory:41chan.net" }, as: :json

      assert_response 403
      assert_equal({}, @gallery.reload.settings)
    end

    should "add one post to a band through the API door, and refuse one that does not fit or is not eligible" do
      @gallery.update!(settings: { "hero" => { "tags" => %w[night] }, "layout" => "4", "minis" => [{ "tag" => "rain" }] })
      private_post = @posts[2]
      admin = create(:admin_user)
      CreatorPostAudience.set!(private_post, gallery: @gallery, audience: "private", by: admin)

      post creator_gallery_add_post_path(@gallery), params: { post_id: @posts[0].id, band: "mini1", format: :json }, headers: @alice
      assert_response :success
      post creator_gallery_add_post_path(@gallery), params: { post_id: @posts[1].id, band: "mini1", format: :json }, headers: @alice
      assert_response 422
      assert_equal(["Post ##{@posts[1].id} does not carry rain. Take it off miniband 1 or change its tag."], response.parsed_body["problems"])
      # As an admin: the curator's Matrix-only request is answered not found
      # for this post (Post.find_visible!) before eligibility is asked.
      post_auth creator_gallery_add_post_path(@gallery), admin, params: { post_id: private_post.id, format: :json }
      assert_response 422
      assert_equal(["Post ##{private_post.id} cannot be chosen: its audience is private. Make it public on Who sees your posts, or take it off."],
                   response.parsed_body["problems"])

      assert_equal([["mini1", @posts[0].id]], @gallery.creator_gallery_posts.pluck(:band, :post_id))
    end

    # The ruling's second half: a signed-out viewer of a creator's page,
    # promoted or not, may open exactly what the page drew for them -- the
    # hero, the minibands and the banner -- while it is fresh: not a chosen
    # post the page no longer draws, not one made private since, and nothing
    # once the grant lapses.
    should "grant a signed-out viewer of an unpromoted page the posts it drew, and nothing else, while fresh" do
      Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
      Danbooru.config.stubs(:anonymous_default_deny?).returns(true)
      banner = as(@tunnel) { create(:post, uploader: @tunnel, tag_string: "dawn", rating: "g") }
      FourierPostCreator.create!(post: banner, mxid: @gallery.matrix_id, recorded_by: @tunnel.id)
      @gallery.update!(settings: { "hero" => { "tags" => %w[rain] }, "banner" => { "post_id" => banner.id }, "layout" => "1-2", "minis" => [{ "tag" => "snow" }] })
      @posts.each_with_index { |post, i| @gallery.creator_gallery_posts.create!(band: "hero", post: post, position: i) }
      @gallery.creator_gallery_posts.create!(band: "mini1", post: @posts[1], position: 0)
      CreatorPostAudience.set!(@posts[0], gallery: @gallery, audience: "private", by: create(:admin_user))
      create_list(:post, 21, rating: "g") # rubocop:disable FactoryBot/ExcessiveCreateList -- off the gallery's first page, so only the draw can grant them

      get creator_gallery_path(@gallery)

      assert_response :success
      # Rain on the even posts, snow on the odd; the first is private now.
      drawn = [banner, @posts[1], @posts[2], @posts[4]]
      shown = ->(post) { MembersOnly.anonymous_shown_post?(post.id, safe_mode: true) }
      drawn.each { |post| assert(shown.call(post), "drawn post ##{post.id} was not granted") }
      [@posts[0], @posts[3], @posts[5]].each { |post| assert_not(shown.call(post), "undrawn post ##{post.id} was granted") }
      travel_to(3.hours.from_now) do
        drawn.each { |post| assert_not(shown.call(post), "post ##{post.id} was still granted three hours on") }
      end
    end

    context "with the Tuner" do
      setup do
        @corner = CreatorGalleryHarmonic::CONFIG["presets"].first.last
        @harmonic = { url: "https://civitai.com/user/Alice", title: "Alice LoRA", subtitle: "", cta: "visit", places: @corner,
                      background_post_id: @posts[5].id, focus_x: 50, focus_y: 50, zoom: 100, shade: 45 }
      end

      # The answer carries the rows' ids in the order saved, so the editor's
      # next Save upserts what this one wrote.
      should "save the harmonics with the layout, answer their ids, and an empty list removes them" do
        patch creator_gallery_path(@gallery), params: { layout: @look.merge(tuner: { enabled: true, placement: "B" }, harmonics: [@harmonic]) }, headers: @alice, as: :json

        assert_equal({ "ok" => true, "harmonic_ids" => @gallery.creator_gallery_harmonics.ids }, response.parsed_body)
        assert_equal(1, response.parsed_body["harmonic_ids"].size)
        assert_equal({ "enabled" => true, "placement" => "B" }, @gallery.reload.settings["tuner"])
        assert_equal([["civitai", @posts[5].id, @corner]], @gallery.creator_gallery_harmonics.pluck(:site, :background_post_id, :places))

        patch creator_gallery_path(@gallery), params: { layout: @look }, headers: @alice, as: :json
        assert_equal(1, @gallery.creator_gallery_harmonics.count)

        patch creator_gallery_path(@gallery), params: { layout: @look.merge(harmonics: []) }, headers: @alice, as: :json
        assert_equal({ "ok" => true, "harmonic_ids" => [] }, response.parsed_body)
        assert_equal(0, @gallery.creator_gallery_harmonics.count)
      end

      # What the page draws and what harmonic_builder.js is handed: the Tuner
      # where it is placed, the leaving notice, the Layout sheet's switch, and
      # the draft, the cards, the list and the cap.
      should "draw the Tuner where it is placed, and hand the editor its draft, cards and list" do
        patch creator_gallery_path(@gallery), params: { layout: @look.merge(tuner: { enabled: true, placement: "B" }, harmonics: [@harmonic]) }, headers: @alice, as: :json
        row = @gallery.creator_gallery_harmonics.sole

        get creator_gallery_path(@gallery)
        assert_response :success
        assert_select "header.modcreator-head--sky section.cg-tuner--b[data-cg-tuner=B] a.cg-hm[href='https://civitai.com/user/Alice'][target=_blank]", 1
        assert_select "dialog[data-cg-leave]", 1
        assert_select "[data-editor]", 0

        get edit_creator_gallery_path(@gallery), headers: @alice
        assert_response :success
        assert_select ".cg-seg[aria-label=Tuner] button[data-cg-act=tuner-mode]", 3
        assert_select "button[data-cg-act=tuner-mode][data-v=B][aria-pressed=true]", 1
        assert_select "[data-cg-region=tuner-note][hidden]", 1
        assert_select "[data-cg-region=builder]", 1
        editor = JSON.parse(css_select("[data-creator-gallery]").first["data-editor"])
        assert_equal({ "enabled" => true, "placement" => "B" }, editor["draft"]["tuner"])
        assert_equal([[row.id, "https://civitai.com/user/Alice", @posts[5].id, false]], editor["draft"]["harmonics"].map { |h| h.values_at("id", "url", "background_post_id", "staff_hidden") })
        assert_equal([[row.id, "civitai", true, false, nil]], editor["cards"].map { |c| c.values_at("id", "site", "counts", "stale", "notice") })
        assert_equal(CreatorGalleryHarmonic::CONFIG["sites"].pluck("key"), editor["registry"]["sites"].pluck("key"))
        assert_equal([UserPerk.default(:creator_harmonic_cap), [], false], editor.values_at("harmonicCap", "removed", "isAdmin"))
        assert(editor["logos"].values.all? { |path| path.start_with?("/") })
      end

      should "draw a harmonic's background under its applied view to a signed-out visitor" do
        view = { place: "channel", post_id: @posts[5].id, flip_h: true, flip_v: false, x: 100, y: 0, scale: 1000, stretch: 1200 }
        patch creator_gallery_path(@gallery), params: { layout: @look.merge(tuner: { enabled: true, placement: "B" }, harmonics: [@harmonic], views: [view]) }, headers: @alice, as: :json
        assert_response :success

        get creator_gallery_path(@gallery)
        assert_response :success
        assert_select "a.cg-hm img.cg-hm-img[style=?]", "object-position: 50% 50%; transform-origin: 50% 50%; transform: translate(0%, 0%) translate(10%, 0%) scale(-1.2, 1) translate(0%, 0%) scale(1)", 1
      end

      should "refuse a Save with a bad harmonic, naming the problem" do
        patch creator_gallery_path(@gallery), params: { layout: @look.merge(harmonics: [@harmonic.merge(url: "https://example.org/alice")]) }, headers: @alice, as: :json

        assert_response 422
        assert_equal(["Channel 1's link is to example.org, which is not on the Tuner's list yet. Ask for it to be added, or link a site that is on the list."],
                     response.parsed_body["problems"])
      end

      # Sec 4.3/4.5: a hide is an admin's alone, logged, and puts the link on
      # the removals list; showing it again takes it off.
      should "let an admin hide a harmonic and show it again, each logged" do
        admin = create(:admin_user)
        row = @gallery.creator_gallery_harmonics.create!(site: "civitai", url: "https://civitai.com/user/Alice", title: "Alice", places: @corner)

        put_auth creator_gallery_path(@gallery), admin, params: { harmonic_hide: row.id, reason: "impersonation" }
        assert_redirected_to edit_creator_gallery_path(@gallery)
        row.reload
        assert_equal([admin, "impersonation"], [row.staff_hidden_by, row.staff_hidden_reason])
        assert_equal([["https://civitai.com/user/alice", admin.id, row.id]], CreatorHarmonicRemoval.pluck(:url, :removed_by_id, :source_harmonic_id))
        assert_equal("hid the channel https://civitai.com/user/Alice on the creator page @alice:41chan.net: impersonation", ModAction.last.description)
        assert_equal(["creator_harmonic_hide", @gallery], [ModAction.last.category, ModAction.last.subject])
        # The owner's editor checks against the removals by fingerprint alone.
        get edit_creator_gallery_path(@gallery), headers: @alice
        assert_equal([CreatorHarmonicRemoval.fingerprint("https://civitai.com/user/alice")], JSON.parse(css_select("[data-creator-gallery]").first["data-editor"])["removed"])

        put_auth creator_gallery_path(@gallery), admin, params: { harmonic_hide: row.id }
        assert_equal("That channel is already hidden.", flash[:notice])

        put_auth creator_gallery_path(@gallery), admin, params: { harmonic_unhide: row.id }
        assert_nil(row.reload.staff_hidden_at)
        assert_equal(0, CreatorHarmonicRemoval.count)
        assert_equal(["creator_harmonic_unhide", @gallery], [ModAction.last.category, ModAction.last.subject])
      end

      should "keep the link on the removals list while another page's copy of it is still hidden" do
        admin = create(:admin_user)
        other = CreatorGallery.create!(matrix_id: "@bob:41chan.net", slug: "bob", user: create(:user))
        mine, theirs = [@gallery, other].map { |gallery| gallery.creator_gallery_harmonics.create!(site: "civitai", url: "https://civitai.com/user/Bad", title: "Bad", places: @corner) }
        put_auth creator_gallery_path(@gallery), admin, params: { harmonic_hide: mine.id }
        put_auth creator_gallery_path(other), admin, params: { harmonic_hide: theirs.id }

        put_auth creator_gallery_path(@gallery), admin, params: { harmonic_unhide: mine.id }
        assert_nil(mine.reload.staff_hidden_at)
        assert_equal("Shown again. https://civitai.com/user/Bad stays on the removals list: another page's copy of it is still hidden.", flash[:notice])
        assert_equal([["https://civitai.com/user/bad", theirs.id]], CreatorHarmonicRemoval.pluck(:url, :source_harmonic_id))

        put_auth creator_gallery_path(other), admin, params: { harmonic_unhide: theirs.id }
        assert_equal("Shown again. https://civitai.com/user/Bad is off the removals list.", flash[:notice])
        assert_equal(0, CreatorHarmonicRemoval.count)
      end

      should "refuse a hide to the page's owner and to a moderator" do
        row = @gallery.creator_gallery_harmonics.create!(site: "civitai", url: "https://civitai.com/user/Alice", title: "Alice", places: @corner)

        put creator_gallery_path(@gallery), params: { harmonic_hide: row.id }, headers: @alice
        assert_response 403
        put_auth creator_gallery_path(@gallery), create(:moderator_user), params: { harmonic_hide: row.id }
        assert_response 403
        assert_not(row.reload.staff_hidden?)
        assert_equal(0, CreatorHarmonicRemoval.count)
      end

      # Sec 6.2: a picture the page drew is granted as the banner is, and one
      # it did not draw -- the Tuner off -- is not.
      should "grant a signed-out viewer the pictures the Tuner drew" do
        Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
        Danbooru.config.stubs(:anonymous_default_deny?).returns(true)
        picture = as(@tunnel) { create(:post, uploader: @tunnel, tag_string: "dawn", rating: "g") }
        FourierPostCreator.create!(post: picture, mxid: @gallery.matrix_id, recorded_by: @tunnel.id)
        @gallery.creator_gallery_harmonics.create!(site: "civitai", url: "https://civitai.com/user/Alice", title: "Alice", places: @corner,
                                                   background_post_id: picture.id, focus_x: 50, focus_y: 50, zoom: 100, shade: 45)
        create_list(:post, 21, rating: "g") # rubocop:disable FactoryBot/ExcessiveCreateList -- off the gallery's first page, so only the draw can grant them
        shown = -> { MembersOnly.anonymous_shown_post?(picture.id, safe_mode: true) }

        @gallery.update!(settings: { "hero" => { "tags" => %w[rain] }, "layout" => "1-2", "minis" => [{ "tag" => "snow" }], "tuner" => { "enabled" => false }})
        get creator_gallery_path(@gallery)
        assert_response :success
        assert_not(shown.call)

        @gallery.update!(settings: @gallery.settings.merge("tuner" => { "enabled" => true }))
        get creator_gallery_path(@gallery)
        assert(shown.call)
      end
    end
  end

  # THE PANEL ON THE EDIT SCREEN, and the visitor's join section on the
  # public page (CREATOR_VISIBILITY sections 4-7, Q3-Q9; 2026-10-09).
  context "The creator panel" do
    setup do
      CreatorPrefixes.reset!
      @maple_header = { "X-Fourier-Identity" => "@maple:41chan.net" }
      @tunnel = create(:builder_user, name: "tunnel")
      @admin = create(:admin_user)
      @maple = create(:user)
      @fan = create(:user)
      @member = create(:user)
      @stranger = create(:user)
      @gallery = CreatorGallery.create!(slug: "maple", matrix_id: "@maple:41chan.net", title: "Maple", user: @maple)
      @tier = CreatorGroup.make!(@gallery, name: "41chan_maple_tier_1", tier: 1, by: @maple, open_to_requests: true)
      @hand = CreatorGroup.make!(@gallery, name: "41chan_maple_handpicked", by: @maple)
      @tier.add_member!(@member, by: @maple)
    end

    context "on the edit screen" do
      should "show the requests inbox only while a request waits" do
        edit_as(@maple)
        assert_select "#creator-panel-requests", 0
        assert_select "#creator-panel-groups", text: /No one is waiting/

        CreatorJoinRequest.file!(@tier, @fan, note: "please")
        edit_as(@maple)
        assert_select "#creator-panel-requests h3", text: "People asking to join (1)"
        assert_select "#creator-panel-requests td", text: "please"
      end

      should "say what a block does and does not stop, in plain words" do
        edit_as(@maple)
        assert_select "#creator-panel-people", text: /A post open to Everyone can still be looked at by anyone who signs out, this person included\. A block stops the account, not the eyes\./
      end

      should "tell each non-writer what to do instead of showing the panel" do
        {
          -> { @gallery.update!(user_id: nil) } => /once this page is linked to your booru account/,
          -> { @gallery.update!(user_id: create(:user).id) } => /Sign in to the booru as .* to manage who sees your posts/,
          -> { @gallery.update!(user_id: create(:banned_user).id) } => /A banned account cannot change who sees its posts/,
        }.each do |arrange, words|
          arrange.call
          edit_as(@maple)
          assert_select ".modcreator-panel-refusal", text: words
          assert_select "#creator-panel-default", 0
        end
      end

      should "show an admin the whole panel, saying the changes are logged under their name" do
        edit_as(@admin, headers: {})
        assert_select ".modcreator-panel-admin", text: /logged under your name/
        assert_select "#creator-panel-default"
      end

      should "name the release precondition while a held-back creator tag is unreleased, and offer the release once a default is chosen" do
        artist = as(@admin) { create(:artist, name: "aichan_maple") }
        ArtistClaim.create!(artist: artist, creator_gallery: @gallery).approve!(by: @admin)

        edit_as(@maple)
        assert_select "#creator-panel-release", text: /posts tagged aichan_maple follow the aichan_ site rule: only admins and you can see them\. Nothing on this panel shows them to anyone else until the tag is released\./
        assert_select "#creator-panel-release", text: /Choose who sees your posts below first; then you can release aichan_maple/
        assert_select "#creator-panel-release button", 0

        @gallery.set_default_audience!("private", by: @maple)
        edit_as(@maple)
        assert_select "#creator-panel-release form[action='#{update_release_creator_prefixes_path}'] button", text: "Release aichan_maple"

        CreatorTagRelease.set!("aichan_maple", released: true, by: @admin)
        edit_as(@maple)
        assert_select "#creator-panel-release", 0
      end

      # The live list broken: visibility keeps the last good list (it never
      # fails open), so the precondition is still stated.
      should "still state the release precondition while the live prefix list is broken" do
        artist = as(@admin) { create(:artist, name: "aichan_maple") }
        ArtistClaim.create!(artist: artist, creator_gallery: @gallery).approve!(by: @admin)
        CreatorPrefixes.visibility_config
        CreatorPrefixes.stubs(:config).raises(CreatorPrefixes::ConfigError, "the list broke")

        edit_as(@maple)
        assert_select "#creator-panel-release", text: /aichan_maple follow the aichan_ site rule/
      end

      # Fork: in words (BUR review 2026-10-19). What is wrong with the list
      # (a path on the server, an errno, the fix's command) goes to the log,
      # never onto a creator's page.
      should "say so in words when even the release copy of the prefix list cannot be read, and log what is wrong" do
        Rails.logger.stubs(:error)
        Rails.logger.expects(:error).with { |message, *| message.to_s.include?("the creator-prefix list is broken: ") && message.to_s.include?(BROKEN) }.at_least_once
        CreatorPanelComponent.any_instance.stubs(:held_back).raises(CreatorPrefixes::ConfigError, BROKEN)
        edit_as(@admin, headers: {})
        assert_select "#creator-panel-release", text: /The creator prefix list cannot be read right now; the server log says what is wrong\. This panel will say which of your tags are held back once the site owner fixes it\./
        assert_no_match(%r{/srv|EACCES|chmod|fourier-basis}, response.body)
      end

      should "keep what is wrong with the live prefix list off the creator's own edit page" do
        Rails.logger.stubs(:error)
        Rails.logger.expects(:error).with { |message, *| message.to_s.include?("the creator-prefix list is broken: ") && message.to_s.include?(BROKEN) }.at_least_once
        CreatorPrefixes.visibility_config
        CreatorPrefixes.stubs(:config).raises(CreatorPrefixes::ConfigError, BROKEN)

        edit_as(@maple)
        assert_match(/Creator names cannot be claimed right now: the creator-prefix list is broken; the server log says what is wrong\. The site owner fixes the list, then try again/, response.body)
        assert_no_match(%r{/srv|EACCES|chmod|fourier-basis}, response.body)
      end

      should "open one post's editor for a post the creator controls, and refuse others in one sentence" do
        post = as(@tunnel) { create(:post, uploader: @tunnel, tag_string: "41chan_maple 41chan_alice landscape") }
        CreatorGallery.create!(slug: "alice", matrix_id: "@alice:41chan.net", user: create(:user))
        edit_as(@maple, post_id: post.id)
        assert_select ".modcreator-panel-editor h4", text: "Post ##{post.id}"
        assert_select ".modcreator-panel-editor", text: /Another creator also controls this post\. Whoever of you is stricter wins for each viewer\./

        other = as(@tunnel) { create(:post, uploader: @tunnel, tag_string: "landscape") }
        edit_as(@maple, post_id: other.id)
        assert_select "#creator-panel-posts", text: /Post ##{other.id} is not one of your posts \(or does not exist\)/
        assert_select ".modcreator-panel-editor", 0
      end

      should "count an override on a post the creator no longer controls, never listing it" do
        artist = as(@admin) { create(:artist, name: "4chan_maple") }
        claimed = as(@tunnel) { create(:post, uploader: @tunnel, tag_string: "4chan_maple landscape") }
        claim = ArtistClaim.create!(artist: artist, creator_gallery: @gallery).tap { |c| c.approve!(by: @admin) }
        CreatorPostAudience.set!(claimed, gallery: @gallery, audience: "private", by: @maple)
        claim.update!(status: "rejected")

        edit_as(@maple)
        assert_select "#creator-panel-posts", text: /1 older setting no longer applies: its post is no longer yours or no longer exists for you\./
        assert_no_match(/##{claimed.id}\b/, css_select("#creator-panel").text)
      end

      should "count active and ended members apart, and mark a member kept out" do
        lapsed = create(:user)
        @tier.add_member!(lapsed, by: @maple, expires_at: 1.day.from_now)
        CreatorUserRule.set!(@gallery, @member, rule: "block", by: @maple)
        travel(2.days) do
          edit_as(@maple)
          assert_select ".modcreator-panel-group summary", text: /41chan_maple_tier_1 \(and every higher tier\) - 1 member \(1 ended\)/
          assert_select ".modcreator-panel-badge", text: "kept out: a block beats membership"
        end
      end
    end

    context "on the public page" do
      should "show nothing about groups to a signed-out visitor, the creator, or an account kept out" do
        blocked = create(:user)
        CreatorUserRule.set!(@gallery, blocked, rule: "block", by: @maple)
        [nil, @maple, blocked].each do |viewer|
          show_as(viewer)
          assert_select "#creator-join", 0
          assert_no_match(/41chan_maple_tier_1|41chan_maple_handpicked/, response.body)
        end
      end

      should "show nothing when no group is open and the viewer is in none" do
        @tier.open_to_requests!(false, by: @maple)
        show_as(@stranger)
        assert_select "#creator-join", 0
      end

      should "name the open group and nothing else to a member of the site" do
        CreatorJoinRequest.file!(@tier, @fan, note: "secret note")
        show_as(@stranger)
        assert_select "#creator-join", text: /41chan_maple_tier_1/
        assert_select "#creator-join button", text: "Ask to join 41chan_maple_tier_1"
        assert_no_match(/41chan_maple_handpicked|secret note|#{@fan.name}|#{@member.name}/, css_select("#creator-join").text)
      end

      should "show the viewer each state of their own" do
        CreatorJoinRequest.file!(@tier, @fan)
        show_as(@fan)
        assert_select "#creator-join", text: /You asked on .*; waiting for Maple\./
        assert_select "#creator-join button", text: "Withdraw"

        CreatorJoinRequest.pending.find_by(user: @fan).reject!(by: @maple, note: "full")
        show_as(@fan)
        assert_select "#creator-join", text: /Refused on .*: full\. You can ask again after /

        show_as(@member)
        assert_select "#creator-join", text: /You are in 41chan_maple_tier_1\./

        lapsed = create(:user)
        @tier.add_member!(lapsed, by: @maple, expires_at: 1.day.from_now)
        travel(2.days) do
          show_as(lapsed)
          assert_select "#creator-join", text: /Your membership ended on/
          assert_select "#creator-join button", text: "Ask to join 41chan_maple_tier_1"
        end
      end

      should "list a member's own membership in a group that is not open" do
        @hand.add_member!(@fan, by: @maple)
        show_as(@fan)
        assert_select "#creator-join li", text: /\A\s*41chan_maple_handpicked:\s+You are in 41chan_maple_handpicked\.\s*\z/
      end

      should "say nobody can answer yet for an unlinked creator, with no form" do
        @gallery.update!(user_id: nil)
        show_as(@stranger)
        assert_select "#creator-join", text: /has not linked a booru account yet/
        assert_select "#creator-join form", 0
      end
    end
  end
end
