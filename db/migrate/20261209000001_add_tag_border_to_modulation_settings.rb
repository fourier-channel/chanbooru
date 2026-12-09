# frozen_string_literal: true

# The tag pill border (Developer, 2026-12-09, Board q-booru-pill-border-setting:
# "It becomes a toggle setting for the booru custom layouts"). Off is the soft
# tile, on is the compact outline (#611); off by default, as in Technetium.
class AddTagBorderToModulationSettings < ActiveRecord::Migration[8.1]
  def change
    add_column :modulation_settings, :tag_border, :boolean, null: false, default: false
  end
end
