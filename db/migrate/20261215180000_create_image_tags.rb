# What each registry last said about the image tags that run (ADR 0051).
class CreateImageTags < ActiveRecord::Migration[8.1]
  def change
    create_table :image_tags do |t|
      t.string :repository, null: false
      t.string :tag, null: false
      t.string :digest
      t.string :newest_tag
      t.string :newest_major_tag
      t.datetime :checked_at
      t.datetime :attempted_at
      t.string :check_error
      t.timestamps

      t.index [ :repository, :tag ], unique: true
    end
  end
end
