# frozen_string_literal: true

# The gallery's tag pop (coordinator #1138, Developer 2026-12-12): a post's
# tags opening when the pointer rests on its card become a switch beside the
# mouse wheel's, off by default.
class AddTagPopToModulationSettings < ActiveRecord::Migration[8.1]
  def change
    add_column :modulation_settings, :tag_pop, :boolean, null: false, default: false
  end
end
