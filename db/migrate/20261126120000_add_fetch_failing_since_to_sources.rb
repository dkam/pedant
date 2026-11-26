# When a source's fetches started failing, cleared by one that works. The
# heartbeat tells a fetch that has failed for a while from a blip (ADR 0039):
# synced_at moves at every attempt.
class AddFetchFailingSinceToSources < ActiveRecord::Migration[8.1]
  def change
    add_column :sources, :fetch_failing_since, :datetime
  end
end
