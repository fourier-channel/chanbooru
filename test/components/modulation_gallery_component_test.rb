# frozen_string_literal: true

require "test_helper"

# The Modulation gallery's pager and empty states under the gallery window
# (GALLERY_WINDOW.md section 2): prev, next and the count, never a page
# number -- a page cannot be numbered once each box depends on the viewer's
# own blocklist -- and an empty state for each reason the box can be empty.
class ModulationGalleryComponentTest < ViewComponent::TestCase
  def draw(tags, user: @member, page: nil)
    CurrentUser.scoped(user) do
      render_inline(ModulationGalleryComponent.new(surface: GallerySurface.new(post_set: PostSets::Post.new(tags, page, nil, user: user, window: :page), viewer: user, request: vc_test_request, session: vc_test_request.session)))
    end
  end

  setup do
    @member = create(:user)
    as(@member) { create_list(:post, 3, tag_string: "gcomp") }
  end

  should "draw prev, next and the count, and no page number" do
    draw("gcomp")
    assert_css(".modgal-pager a.modgal-page[rel=prev][data-shortcut='a left'][aria-disabled=true]")
    assert_css(".modgal-pager a.modgal-page[rel=next][data-shortcut='d right'][aria-disabled=true]")
    assert_css(".modgal-pager .modgal-page-count", text: "3 posts in this search")
    assert_no_text(/page \d/)
    assert_css("p.modgal-window-status[role=status]", visible: :all)
  end

  should "mark every thumbnail for the error card, which matches the marker and not the interface's class" do
    draw("gcomp")
    assert_css("img.modgal-thumb[data-error-card]", count: 3)
    assert_no_css("img.modgal-thumb:not([data-error-card])")
  end

  should "leave the count out when the search could not be counted" do
    PostSets::Post.any_instance.stubs(:post_count).returns(nil)
    draw("gcomp")
    assert_no_css(".modgal-page-count")
  end

  should "carry both blocklist empty states, hidden until the window needs one" do
    draw("gcomp")
    assert_css(".modgal-empty--blocked[hidden]", text: /hidden by your blocklist.*Fix: lift a block/m, visible: :hidden)
    assert_css(".modgal-empty--capped[hidden]", text: /one page of results.*Fix:/m, visible: :hidden)
  end

  should "say there are no results when there are none" do
    draw("gcomp_nothing_here")
    assert_css("p.modgal-empty", text: /No tags exist with that exact combination/)
    assert_no_css(".modgal-empty--blocked", visible: :all)
    assert_no_css(".modgal-grid")
  end

  # The wheel toggle (Developer, 2026-12-02): the hero band's control on the
  # posts grid, off until the viewer turns it on, one setting for every surface.
  # Since coordinator #1138 (Developer, 2026-12-12) it sits at the top right
  # of the posts, under the Search button, beside the tag pop's switch.
  context "the grid's wheel toggle" do
    should "leave the wheel to the page by default" do
      draw("gcomp")
      assert_css(".modgal-top .modgal-switches > button.modland-wheel-toggle[data-act='grid-wheel'][role='switch'][aria-checked='false'][data-wheel-target='the posts']")
      assert_no_css(".modgal-pager .modland-wheel-toggle")
      assert_css(".modgal-top form", count: 1)
    end

    should "draw it on for a viewer who turned the wheel on anywhere" do
      ModulationSetting.create!(user: @member, wheel_scroll: true)
      draw("gcomp")
      assert_css(".modgal-switches > button.modland-wheel-toggle[data-act='grid-wheel'][aria-checked='true'][title='Mouse wheel: scroll the page']")
    end

    should "draw none where there are no posts to step" do
      draw("gcomp_nothing_here")
      assert_no_css(".modland-wheel-toggle")
    end
  end

  # The tag pop (coordinator #1138, Developer 2026-12-12): the tags that open
  # when the pointer rests on a card are a switch beside the wheel's, off
  # until the viewer turns them on, remembered like every Modulation choice.
  context "the tag pop's switch" do
    should "be off by default, beside the wheel's, under the search" do
      draw("gcomp")
      assert_css(".modgal-top .modgal-switches > button.modgal-tagpop-toggle[data-act='grid-tagpop'][role='switch'][aria-checked='false']")
      assert_css(".modgal-switches > button[data-act='grid-tagpop'] + button[data-act='grid-wheel']")
    end

    should "be on for a viewer who turned it on" do
      ModulationSetting.create!(user: @member, tag_pop: true)
      draw("gcomp")
      assert_css(".modgal-switches > button[data-act='grid-tagpop'][aria-checked='true']")
    end

    should "be drawn for a signed-out viewer too, who has no search" do
      draw("gcomp", user: User.anonymous)
      assert_css(".modgal-top .modgal-switches > button[data-act='grid-tagpop']")
    end

    should "draw none where there are no posts" do
      draw("gcomp_nothing_here")
      assert_no_css(".modgal-tagpop-toggle")
    end
  end

  # Only the posts panel scrolls (coordinator #1138): the search, the board
  # filter and the switches stay above it; the tags, the grid and the pager
  # are inside it.
  context "the posts panel" do
    should "hold the facets, the grid and the pager, and not the search" do
      draw("gcomp")
      assert_css(".modgal > .modgal-top + .modgal-panel")
      assert_css(".modgal-panel .modgal-tags")
      assert_css(".modgal-panel .modgal-grid")
      assert_css(".modgal-panel .modgal-pager")
      assert_css(".modgal-panel .modgal-window-status", visible: :all)
      assert_no_css(".modgal-panel .modgal-search")
      assert_no_css(".modgal-panel .modgal-switches")
    end

    should "set the board filter and the switches on one row under the search" do
      draw("gcomp")
      assert_css(".modgal-top > .modgal-search + .modgal-bar > nav.modgal-boards + .modgal-switches")
    end
  end

  should "say why an order:none search cannot page" do
    draw("gcomp order:none")
    assert_css(".modgal-window-status", text: /order:none has no order to page through. Fix: pick a sort/)
    assert_no_css(".modgal-grid[data-window]")
  end

  # Fork: a provenance row stays behind when its tag leaves the post (BUR
  # review 2026-10-19, claim 1): a hand edit, a bulk update and the
  # private-tag cleanup all write tag_string and never the sidecar, and undo
  # and revert bring the tag back with its provenance. Such a dormant row is
  # provenance for nothing on that post, so it may neither colour another
  # card's pill nor put its name into the page.
  context "a provenance row whose tag has left its post" do
    setup do
      @bot = create(:builder_user, name: "tunnel")
      @carrier, @emptied = as(@bot) { create_list(:post, 2, tag_string: "gdorm dormant_x kept_y") }
      FourierTagSource.record_partition!(@emptied, { auto: %w[dormant_x kept_y] }, @bot)
      as(@member) { @emptied.update!(tag_string: "gdorm kept_y") }
      assert(FourierTagSource.exists?(post_id: @emptied.id, tag: "dormant_x", public: true), "fixture: the row stayed behind")
    end

    should "not colour a page pill from a row whose tag has left its own post" do
      draw("gdorm -gdorm_absent")

      assert_css(".mod-unitag [data-tag='dormant_x'].mod-pill--unsourced")
      assert_css(".mod-unitag [data-tag='dormant_x'] .mod-pill-dot--manual")
      assert_css(".mod-unitag [data-tag='kept_y'].mod-pill--auto", text: "kept y")
    end

    should "not publish a dormant row's name in data-tag-marks" do
      draw("gdorm -gdorm_absent")
      marks = page.find(".modgal-card[data-id='#{@emptied.id}']", visible: :all)["data-tag-marks"]

      assert_equal(%w[kept_y], JSON.parse(marks).keys)
    end
  end

  # Fork: a "both" row (CREATOR | AUTO) is public on purpose, and its
  # colouring says the model agrees with what the creator asked for
  # (operator, 2026-10-19). So every viewer reads it on the card and on the
  # page pill exactly as the card's creator does: both.
  context "a both row on a card" do
    setup do
      @bot = create(:builder_user, name: "tunnel")
      # @member uploaded it and no creator is recorded: @member is its creator.
      @mine = as(@member) { create(:post, uploader: @member, tag_string: "gboth shared_z") }
      FourierTagSource.record_partition!(@mine, { creator: %w[shared_z], auto: %w[shared_z] }, @bot)
      assert_equal(:both, FourierTagSource.find_by!(post_id: @mine.id, tag: "shared_z").bucket, "fixture: a public both row")
    end

    should "say both to every viewer, as to the card's creator, in data-tag-marks and on the pill" do
      [@member, User.anonymous, create(:user), create(:moderator_user), create(:admin_user)].each do |viewer|
        draw("gboth -gboth_absent", user: viewer)
        marks = JSON.parse(page.find(".modgal-card[data-id='#{@mine.id}']", visible: :all)["data-tag-marks"])

        assert_equal(%w[both spectrum], marks["shared_z"], viewer.level_string)
        assert_css(".mod-unitag [data-tag='shared_z'].mod-pill--both")
        assert_no_css(".mod-unitag [data-tag='shared_z'].mod-pill--auto", visible: :all)
      end
    end
  end
end
