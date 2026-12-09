# frozen_string_literal: true

# The hero band advances more slowly (Developer, 2026-12-09, Board
# q-booru-hero-idle: "Advance more slowly"): each slide holds 12 s, not 6 s.
# Every advance runs 850 ms of animation and the browser redraws through it,
# so the belt's cost at idle falls with the rate (bin/landing-cpu, Firefox,
# 30 s windows: 10.4 and 9.2 % of a core over rest at 6 s, 3.1 at 12 s).
# A row still at the old default moves; a value an admin chose stays.
class SlowHeroBandAdvance < ActiveRecord::Migration[8.1]
  def up
    change_column_default :landing_settings, :advance_ms, from: 6000, to: 12_000
    execute "UPDATE landing_settings SET advance_ms = 12000 WHERE advance_ms = 6000"
  end

  def down
    change_column_default :landing_settings, :advance_ms, from: 12_000, to: 6000
    execute "UPDATE landing_settings SET advance_ms = 6000 WHERE advance_ms = 12000"
  end
end
