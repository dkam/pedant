# A time Pedant was offline but recorded what it saw as down, set right after
# the fact (ADR 0041). Before 0.12.2, a Pedant that couldn't look names up
# recorded each failed check as down (#20), so on 2026-11-25 its own outage
# reads as twelve monitors going down at once. Uptime::Connectivity now records
# that as unknown, and so does this, for a window the owner names:
#
#   bin/rails "pedant:offline[2026-11-25T20:25Z,2026-11-25T21:17Z]"
#
# In the window, each change to down becomes a change to unknown, the change
# after it starts from unknown, and each failed check is unknown. A monitor
# still down when the window ends is left as it is and named: Pedant could
# tell again by then, and saw it down, so when that outage began can't be
# known. Changes outside the window, and an outage that began before it,
# aren't touched. Alerts are what was sent, so they stay.
class Uptime::OfflineWindow
  Result = Data.define(:corrected, :skipped)

  def initialize(from, to, now: Time.current)
    raise ArgumentError, "The window has to end after it begins." unless to > from
    raise ArgumentError, "The window has to have ended." if to > now

    @window = from..to
  end

  # corrected: { key => { state_changes:, checks: } }; skipped: [ key ].
  def apply!
    corrected = {}
    skipped = []

    Uptime::Monitor.transaction do
      monitors.each do |monitor|
        changes = monitor.state_changes.order(:changed_at, :id).to_a
        if down_when_it_ended?(changes)
          skipped << monitor.key
          next
        end

        rewritten = rewrite(changes)
        checks = monitor.checks.where(checked_at: @window, status: "down").update_all(status: "unknown")
        corrected[monitor.key] = { state_changes: rewritten, checks: checks } if rewritten.positive?
      end
    end

    Result.new(corrected: corrected, skipped: skipped)
  end

  private
    # Each monitor that went down in the window, in key order.
    def monitors
      Uptime::Monitor.where(id: Uptime::StateChange.where(changed_at: @window, to_state: "down").select(:monitor_id)).order(:key, :id)
    end

    def down_when_it_ended?(changes)
      changes.select { |change| change.changed_at <= @window.end }.last&.to_state == "down"
    end

    # How many changes were rewritten.
    def rewrite(changes)
      count = 0
      previous_rewritten = nil

      changes.each do |change|
        attributes = {}
        attributes[:from_state] = previous_rewritten if previous_rewritten
        attributes[:to_state] = "unknown" if change.to_state == "down" && @window.cover?(change.changed_at)
        change.update!(attributes) if attributes.any?
        count += 1 if attributes.any?
        previous_rewritten = attributes[:to_state]
      end
      count
    end
end
