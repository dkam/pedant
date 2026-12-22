# What each host last said it runs (ADR 0046): observed, and only the latest,
# so wiping it loses nothing that the next minute's push doesn't bring back.
# The host is the monitor's reports:, in git, so it isn't copied here.
class CreateHostReports < ActiveRecord::Migration[8.1]
  def change
    create_table :host_reports do |t|
      t.references :monitor, null: false, foreign_key: { to_table: :uptime_monitors }, index: { unique: true }
      t.datetime :reported_at, null: false
      t.string :architecture
      t.json :containers, null: false, default: []
      t.timestamps
    end
  end
end
