# frozen_string_literal: true

# GALLERY PRESETS (gallery gift; coordinator #1389 item 4, rulings #1391 and
# #1394, 2026-12-13). A preset is a gallery's LOOK, never its content: the
# layout, each band's effect, direction, hold and cells, the depth and the
# Tuner's placement. The Owner saves one from a gallery he builds and marks
# at most one as the default (the partial unique index), which every new
# gallery copies. A gallery made from a preset, or that the Owner applies one
# to, draws its newest fitting posts in a band nobody has chosen posts for
# (creator_galleries.autofill); every other gallery is left as it is (B, ii).
#
# EXPAND ONLY: a new table, and a column that is false for every existing row.
class CreateCreatorGalleryPresets < ActiveRecord::Migration[7.1]
  def change
    create_table :creator_gallery_presets do |t|
      t.string :name, null: false
      t.jsonb :settings, null: false, default: {}
      t.boolean :is_default, null: false, default: false
      t.references :created_by, null: false, foreign_key: { to_table: :users }
      t.timestamps
      t.index :name, unique: true
      t.index :is_default, unique: true, where: "is_default", name: "index_creator_gallery_presets_one_default"
    end

    add_column :creator_galleries, :autofill, :boolean, null: false, default: false
  end
end
