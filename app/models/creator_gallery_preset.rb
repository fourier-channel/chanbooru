# frozen_string_literal: true

# A gallery's LOOK, saved by the Owner to start other galleries from
# (gallery gift, coordinator #1389 item 4; rulings #1391, #1394). It holds the
# layout, the depth, each band's effect, direction, hold and cells, and the
# Tuner's placement. Never content: no headline or subline, no banner, no band
# tags, no chosen posts, no harmonics, nothing that says whose gallery it was.
#
# At most one is THE default (a partial unique index): every new gallery
# copies it. A gallery that copied one, or that the Owner applied one to,
# auto-fills its empty bands (CreatorGalleryLayout#autofill); every other
# gallery is left as it is (ruling B, ii: "I can force a preset update on
# them at any point").
class CreatorGalleryPreset < ApplicationRecord
  belongs_to :created_by, class_name: "User"

  NAME_MAX = 60

  validates :name, presence: true, uniqueness: true, length: { maximum: NAME_MAX }

  scope :default_first, -> { order(is_default: :desc, name: :asc) }

  def self.default = find_by(is_default: true)

  # The look of `gallery` as it is saved, read through the layout's own
  # defaults, and only the look.
  def self.look_of(gallery)
    config = CreatorGalleryLayout.new(gallery).config
    {
      "layout" => config["layout"],
      "depth" => config["depth"],
      "hero" => config["hero"].slice("effect", "dir", "hold", "cells"),
      "minis" => config["minis"].map { |mini| mini.slice("effect", "dir", "hold") },
      "tuner" => config["tuner"].slice("placement"),
    }
  end

  # The look of the held gallery `gallery`, saved as a preset named `name`:
  # the Owner's act, from a gallery he built (build-as is the preset
  # generator, #1391), logged where only admins read.
  def self.save_from!(gallery, name:, by:)
    raise User::PrivilegeError, "A preset is saved by the site Owner only." unless by&.is_owner?
    raise User::PrivilegeError, "A preset is saved from a held gallery, one you build: #{gallery.handle} is its creator's own work." unless gallery.held?

    transaction do
      preset = create!(name: name.to_s.strip, settings: look_of(gallery), created_by: by)
      ModAction.log("saved the look of #{gallery.handle} as gallery preset \"#{preset.name}\"", :creator_gallery_preset, subject: nil, user: by)
      preset
    end
  end

  # This preset becomes the one every new gallery copies.
  def make_default!(by:)
    raise User::PrivilegeError, "The default preset is chosen by the site Owner only." unless by&.is_owner?

    transaction do
      CreatorGalleryPreset.where(is_default: true).where.not(id: id).find_each { |was| was.update!(is_default: false) }
      update!(is_default: true)
      ModAction.log("made gallery preset \"#{name}\" the default for new galleries", :creator_gallery_preset, subject: nil, user: by)
    end
  end

  # Gives `gallery` this look, keeping its content -- band tags, chosen posts,
  # banner, words, harmonics, the Tuner's switch -- and turns on auto-fill.
  # Not saved: a new gallery is saved by its create, an existing one by
  # apply_to!.
  def apply_to(gallery)
    current = gallery.settings.to_h
    look = settings
    minis = Array.new(CreatorGalleryLayout::LAYOUTS.fetch(look["layout"]).sum) { |i| current["minis"].to_a[i].to_h.merge(look["minis"].to_a[i].to_h) }
    gallery.settings = current.merge(
      "layout" => look["layout"],
      "depth" => look["depth"],
      "hero" => current["hero"].to_h.merge(look["hero"]),
      "minis" => minis,
      "tuner" => current["tuner"].to_h.merge(look["tuner"]),
    )
    gallery.autofill = true
    gallery
  end

  # The Owner forcing this look onto an existing gallery (#1394), logged.
  def apply_to!(gallery, by:)
    raise User::PrivilegeError, "A preset is applied by the site Owner only." unless by&.is_owner?

    transaction do
      apply_to(gallery).save!
      ModAction.log("applied gallery preset \"#{name}\" to #{gallery.handle}; its empty bands now show its newest fitting posts", :creator_gallery_preset, subject: gallery, user: by)
    end
  end
end
