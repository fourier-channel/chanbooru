# frozen_string_literal: true

require "test_helper"

# GALLERY PRESETS (gallery gift, coordinator #1389 item 4; rulings #1391 and
# #1394, 2026-12-13). The Owner saves the LOOK of a gallery he builds, marks
# one the default that new galleries copy, and may apply one to any gallery.
# A gallery made from a preset, or given one, auto-fills its empty bands with
# its newest fitting posts; no other gallery does.
class CreatorGalleryPresetTest < ActionDispatch::IntegrationTest
  LOOK = {
    "headline" => "Alpha's own words",
    "subline" => "more of them",
    "layout" => "1-2",
    "depth" => { "blur" => 7, "dim" => 20, "parallax" => 90 },
    "hero" => { "tags" => %w[gcpre_alpha], "effect" => "float", "dir" => "right", "hold" => 9, "cells" => 7 },
    "minis" => [
      { "tag" => "gcpre_alpha", "effect" => "flip", "dir" => "up", "hold" => 3 },
      { "tag" => "gcpre_alpha", "effect" => "fade", "dir" => "down", "hold" => 6 },
      { "tag" => "gcpre_alpha", "effect" => "drift", "dir" => "left", "hold" => 8 },
    ],
    "tuner" => { "enabled" => true, "placement" => "B" },
  }.freeze

  setup do
    @dir = Dir.mktmpdir("preset-prefixes")
    path = File.join(@dir, "creator_prefixes.yml")
    File.write(path, <<~YAML)
      editors: []
      prefixes:
        - {prefix: gcpre_, provenance: Test, target_kind: site, target: example.org, scope: all, visible_to: everyone}
    YAML
    @was = ENV.fetch("FOURIER_CREATOR_PREFIXES", nil)
    ENV["FOURIER_CREATOR_PREFIXES"] = path
    CreatorPrefixes.reset!

    @owner = create(:owner_user)
    @admin = create(:admin_user)
    as(@owner) do
      @old_g = create(:post, tag_string: "artist:gcpre_alpha", rating: "g")
      @new_g = create(:post, tag_string: "artist:gcpre_alpha", rating: "g")
      @new_e = create(:post, tag_string: "artist:gcpre_alpha", rating: "e")
    end
    CreatorVisibility.forget!
    @held = hold!("gcpre_alpha")
    @held.update!(settings: LOOK)
    @held.creator_gallery_posts.create!(post: @old_g, band: "hero", position: 0)
  end

  teardown do
    ENV["FOURIER_CREATOR_PREFIXES"] = @was
    CreatorPrefixes.reset!
    FileUtils.rm_rf(@dir)
  end

  def hold!(tag)
    post_auth creator_galleries_path, @owner, params: { creator_gallery: { held_tag: tag }}
    CreatorGallery.find_by!(slug: tag)
  end

  def save_preset!(name = "Alpha look")
    put_auth creator_gallery_path(@held), @owner, params: { look_preset: "save", preset_name: name }
    CreatorGalleryPreset.find_by(name: name)
  end

  def hero_ids(gallery, viewer)
    CreatorGalleryLayout.new(gallery.reload).draw(viewer)[:hero][:slides].pluck(:id)
  end

  context "Saving a preset" do
    should "keep the look and nothing of the gallery's content, logged where only admins read" do
      preset = save_preset!

      assert_redirected_to edit_creator_gallery_path(@held)
      expected = {
        "layout" => "1-2",
        "depth" => LOOK["depth"],
        "hero" => { "effect" => "float", "dir" => "right", "hold" => 9, "cells" => 7 },
        "minis" => LOOK["minis"].first(3).map { |mini| mini.except("tag") },
        "tuner" => { "placement" => "B" },
      }
      assert_equal(expected, preset.settings)
      assert_no_match(/gcpre_alpha|Alpha's|#{@old_g.id}/, preset.settings.to_json)
      assert_equal(@owner, preset.created_by)
      assert_not(preset.is_default?)

      logged = ModAction.where(category: "creator_gallery_preset").sole
      assert_match(/Alpha look/, logged.description)
      assert_includes(ModAction::ADMIN_ONLY_CATEGORIES, :creator_gallery_preset)
    end

    should "be the Owner's alone" do
      @held.update!(held_since: nil, matrix_id: "@alpha:41chan.net")
      put_auth creator_gallery_path(@held), @admin, params: { look_preset: "save", preset_name: "Theirs" }

      assert_response 403
      assert_empty(CreatorGalleryPreset.all)
    end

    should "be refused from a gallery that is not held: that is its creator's own work" do
      @held.update!(held_since: nil, matrix_id: "@alpha:41chan.net")
      put_auth creator_gallery_path(@held), @owner, params: { look_preset: "save", preset_name: "Theirs" }

      assert_response 403
      assert_empty(CreatorGalleryPreset.all)
    end

    should "refuse a name already used, naming why" do
      save_preset!
      put_auth creator_gallery_path(@held), @owner, params: { look_preset: "save", preset_name: "Alpha look" }

      assert_redirected_to edit_creator_gallery_path(@held)
      assert_match(/Name has already been taken/, flash[:notice])
      assert_equal(1, CreatorGalleryPreset.count)
    end
  end

  context "The default preset" do
    should "be one at most, moved by making another the default" do
      first = save_preset!("First")
      second = save_preset!("Second")

      put_auth creator_gallery_path(@held), @owner, params: { look_preset: "default", preset_id: first.id }
      put_auth creator_gallery_path(@held), @owner, params: { look_preset: "default", preset_id: second.id }

      assert_equal([second.id], CreatorGalleryPreset.where(is_default: true).pluck(:id))
      assert_equal(second, CreatorGalleryPreset.default)
    end

    should "be copied by every new gallery, which then auto-fills" do
      save_preset!.make_default!(by: @owner)
      creator = create(:user, matrix_id: "@maple:41chan.net")
      post_auth creator_galleries_path, creator, params: { creator_gallery: { title: "Maple" }}, headers: { "X-Fourier-Identity" => "@maple:41chan.net" }

      made = CreatorGallery.find_by!(slug: "maple")
      layout = CreatorGalleryLayout.new(made).config
      assert_equal(["1-2", "float", 7, "B"], [layout["layout"], layout["hero"]["effect"], layout["depth"]["blur"], layout["tuner"]["placement"]])
      assert_equal([], layout["hero"]["tags"])
      assert_not(layout["tuner"]["enabled"])
      assert(made.autofill?)
    end

    should "leave new galleries as today when there is none" do
      creator = create(:user, matrix_id: "@maple:41chan.net")
      post_auth creator_galleries_path, creator, params: { creator_gallery: { title: "Maple" }}, headers: { "X-Fourier-Identity" => "@maple:41chan.net" }

      made = CreatorGallery.find_by!(slug: "maple")
      assert_equal({}, made.settings)
      assert_not(made.autofill?)
    end
  end

  context "Applying a preset to an existing gallery" do
    setup do
      @preset = save_preset!
      @other = CreatorGallery.create!(slug: "maple", matrix_id: "@maple:41chan.net",
                                      settings: { "headline" => "Maple's", "hero" => { "tags" => %w[maple_tag], "effect" => "glide" }, "layout" => "4" })
    end

    should "give it the look, keep its content, and turn on auto-fill" do
      put_auth creator_gallery_path(@other), @owner, params: { look_preset: "apply", preset_id: @preset.id }

      assert_redirected_to edit_creator_gallery_path(@other)
      config = CreatorGalleryLayout.new(@other.reload).config
      assert_equal(["1-2", "float", %w[maple_tag], "Maple's"], [config["layout"], config["hero"]["effect"], config["hero"]["tags"], config["headline"]])
      assert(@other.autofill?)
      assert_match(/applied gallery preset "Alpha look" to @maple:41chan.net/, ModAction.where(category: "creator_gallery_preset").last.description)
    end

    should "be the Owner's alone" do
      put_auth creator_gallery_path(@other), @admin, params: { look_preset: "apply", preset_id: @preset.id }

      assert_response 403
      assert_not(@other.reload.autofill?)
    end
  end

  context "The editor" do
    should "offer the Owner his presets, and nobody else" do
      save_preset!

      get_auth edit_creator_gallery_path(@held), @owner
      assert_response :success
      assert_select "#creator-presets input[name=preset_name]"
      assert_select "#creator-presets li", text: /Alpha look/

      @held.update!(held_since: nil, matrix_id: "@alpha:41chan.net")
      get_auth edit_creator_gallery_path(@held), @admin
      assert_response :success
      assert_select "#creator-presets", 0
    end
  end

  context "Auto-fill" do
    setup do
      @held.creator_gallery_posts.delete_all
    end

    should "draw an empty band's newest fitting posts on a preset-made gallery, per viewer" do
      @held.update!(autofill: true)
      member = create(:user, age_check_pending: false)

      assert_equal([@new_e.id, @new_g.id, @old_g.id], hero_ids(@held, member))
      assert_equal([@new_g.id, @old_g.id], hero_ids(@held, User.anonymous))
    end

    should "draw all of the creator's own in a band with no tags" do
      @held.update!(autofill: true, settings: LOOK.merge("hero" => LOOK["hero"].merge("tags" => [])))

      assert_equal([@new_g.id, @old_g.id], hero_ids(@held, User.anonymous))
      assert_not_includes(CreatorGalleryLayout.new(@held).draw(User.anonymous)[:owner_notices], CreatorGalleryLayout::LEGACY_NOTICE)
    end

    should "give way to chosen posts" do
      @held.update!(autofill: true)
      @held.creator_gallery_posts.create!(post: @old_g, band: "hero", position: 0)

      assert_equal([@old_g.id], hero_ids(@held, User.anonymous))
    end

    should "not touch a gallery no preset made" do
      assert_equal([], hero_ids(@held, User.anonymous))
    end

    should "not fill the editor's bands, so a Save never turns them into choices" do
      @held.update!(autofill: true)

      draw = CreatorGalleryLayout.new(@held).draw(User.anonymous, fill: false)
      assert_equal([], draw[:hero][:slides])
    end
  end
end
