# Stacks claiming the same thing on a host (ADR 0044), kept open so each is
# alerted once. Worked out from git at every check, so a wiped table only
# loses history: the next check opens each again.
class CreateDeploymentCollisions < ActiveRecord::Migration[8.1]
  def change
    create_table :deployment_collisions do |t|
      t.string :host, null: false
      # What's claimed: name, container_name, port, volume or network.
      t.string :kind, null: false
      t.string :value, null: false
      # Each place that claims it, as the last check saw them.
      t.json :claimants, null: false, default: []
      t.datetime :opened_at, null: false
      t.datetime :resolved_at
      t.timestamps
    end
    add_index :deployment_collisions, %i[ host kind value ], unique: true, where: "resolved_at IS NULL",
      name: "index_deployment_collisions_open"

    add_reference :alerts, :collision, foreign_key: { to_table: :deployment_collisions }
  end
end
