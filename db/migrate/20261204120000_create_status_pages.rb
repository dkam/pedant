# Public status pages (ADR 0040). Like a monitor's definition, each row is a
# copy of a status_pages: entry in a source's monitors.yml, rewritten at every
# sync. What a page shows is worked out from its monitors' state changes, so
# nothing observed is kept here.
class CreateStatusPages < ActiveRecord::Migration[8.1]
  def change
    create_table :status_pages do |t|
      t.references :source, null: false, foreign_key: true
      t.string :key, null: false
      t.string :title, null: false
      t.string :host
      t.json :lines, null: false, default: []
      t.string :defined_in, null: false
      t.timestamps

      t.index :key, unique: true
      t.index :host, unique: true
    end
  end
end
