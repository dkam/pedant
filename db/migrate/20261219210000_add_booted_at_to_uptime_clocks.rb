# When the process that last ticked the scheduler booted, so a restart shorter
# than Uptime::Clock::GAP still counts as Pedant's own outage (ADR 0055).
class AddBootedAtToUptimeClocks < ActiveRecord::Migration[8.1]
  def change
    add_column :uptime_clocks, :booted_at, :datetime
  end
end
