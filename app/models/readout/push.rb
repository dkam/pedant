# What a push monitor expects and what it last heard (ADRs 0018, 0019, 0023):
# for push_monitors and monitor_history over MCP.
class Readout::Push
  def initialize(monitor, now: Time.current)
    @monitor = monitor
    @now = now
  end

  def to_h
    {
      expected: expected,
      grace_seconds: @monitor.grace,
      max_runtime_seconds: @monitor.max_runtime,
      # Addresses, ranges, or "tailnet" (ADR 0027).
      pushes_from: @monitor.push_sources,
      last_pushed_at: Readout.iso(@monitor.last_pushed_at),
      silent_for_seconds: ((@now - @monitor.last_pushed_at).round if @monitor.last_pushed_at),
      # The scheduler looks again then: if no push has come by that time, it's
      # missed. Past it, the monitor is already down.
      missed_after: Readout.iso(@monitor.next_check_at),
      running_since: Readout.iso(@monitor.started_at),
      value: Readout::Value.new(@monitor).to_h
    }
  end

  private
    def expected
      if @monitor.scheduled?
        { schedule: @monitor.options["schedule"], timezone: @monitor.options["timezone"] }
      else
        { every_seconds: @monitor.interval }
      end
    end
end
