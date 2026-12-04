# One line of a status page: a rollup of its monitors (ADR 0040).
#
# - It's down if any of them is down, hidden or not: hiding only stops
#   reminders (ADR 0033).
# - Otherwise it's up if any is up or warn. Warn is a value past a limit, not
#   an outage.
# - A monitor that's unknown or pending says nothing either way, so Pedant's
#   own trouble never reads as an outage. A line none of whose monitors can
#   say has no data.
#
# Uptime and "since" come from the monitors' state changes over the longest
# window: a few rows each, not every check.
class StatusPage::Line
  WINDOWS = { day: 24.hours, week: 7.days, quarter: 90.days }.freeze
  PUBLIC = { "up" => "up", "warn" => "up", "down" => "down" }.freeze

  attr_reader :name

  def self.rollup(states)
    seen = states.map { |state| PUBLIC[state] }
    if seen.include?("down") then "down"
    elsif seen.include?("up") then "up"
    else "no_data"
    end
  end

  def initialize(name:, monitors:, now: Time.current)
    @name = name
    @monitors = monitors
    @now = now
  end

  # "up", "down" or "no_data".
  def state = self.class.rollup(@monitors.map(&:state))

  # The share of the window it was up, out of the time it was up or down. Nil
  # if it was neither: no data.
  def uptime(within)
    from = @now - within
    up = down = 0.0
    segments.each do |state, starts, ends|
      seconds = [ ends, @now ].min - [ starts, from ].max
      next unless seconds.positive?

      up += seconds if state == "up"
      down += seconds if state == "down"
    end
    up / (up + down) if (up + down).positive?
  end

  # When its current state began. Nil if it hasn't changed within the longest
  # window, or has never had data.
  def since
    starts = segments.last[1]
    starts unless starts == window_start
  end

  private
    def window_start = @now - WINDOWS.values.max

    # [ state, starts, ends ] over the longest window, oldest first, with no
    # two in a row the same.
    def segments
      @segments ||= begin
        states = states_at_window_start
        segments = [ [ self.class.rollup(states.values), window_start ] ]
        changes_in_window.each do |monitor_id, _from_state, to_state, at|
          states[monitor_id] = to_state
          state = self.class.rollup(states.values)
          segments << [ state, at ] unless state == segments.last.first
        end
        segments.each_with_index.map { |(state, starts), index| [ state, starts, segments[index + 1]&.last || @now ] }
      end
    end

    # Each monitor's state as the window opens: its last change before then,
    # or, for one newer than the window, what its first change was from.
    def states_at_window_start
      before = Uptime::StateChange.latest_by_monitor(Uptime::StateChange.where(monitor_id: monitor_ids, changed_at: ...window_start))
      first_from = changes_in_window.group_by(&:first).transform_values { |changes| changes.first[1] }

      @monitors.to_h { |monitor| [ monitor.id, before[monitor.id] || first_from[monitor.id] || monitor.state ] }
    end

    # [ monitor_id, from_state, to_state, changed_at ], oldest first.
    def changes_in_window
      @changes_in_window ||= Uptime::StateChange.where(monitor_id: monitor_ids, changed_at: window_start..@now)
        .order(:changed_at, :id).pluck(:monitor_id, :from_state, :to_state, :changed_at)
    end

    def monitor_ids = @monitors.map(&:id)
end
