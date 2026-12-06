# frozen_string_literal: true

# The Voice+ set (MatrixVoiceSet): the local Matrix ids that hold Voice in a
# side-panel room, as fourier-auth last pushed it, with the Synapse clock
# reading it was taken at. One row (id 1), replaced whole by a newer push. It
# decides only whose stock votes count; nothing reads it to show anyone.
class CreateMatrixVoiceSets < ActiveRecord::Migration[8.1]
  def change
    create_table :matrix_voice_sets do |t|
      t.bigint :at_ms, null: false
      t.integer :rooms, null: false
      t.text :matrix_ids, array: true, null: false, default: []
      # { matrix_id => registration time in epoch ms }, as fourier-auth sends
      # it: rounded up to the next UTC midnight, so it never reads older than
      # the account is (post #483).
      t.jsonb :created_ms, null: false, default: {}
      t.timestamps
    end

    add_check_constraint :matrix_voice_sets, "id = 1", name: "matrix_voice_sets_one_row"
    add_check_constraint :matrix_voice_sets, "at_ms > 0 AND rooms >= 0", name: "matrix_voice_sets_counts"
  end
end
