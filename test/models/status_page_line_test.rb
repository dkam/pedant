require "test_helper"

# A status page's line rolls up its monitors (ADR 0040): down if any is down,
# up if any is up or warn, and no data if none of them can say.
class StatusPageLineTest < ActiveSupport::TestCase
  setup do
    @now = Time.utc(2026, 12, 4, 12)
    source = monitor_source("monitors.yml" => {
      "booko-au" => { "http" => "https://booko.com.au/up/db" },
      "booko-redis" => { "http" => "https://booko.com.au/up/redis" }
    })
    source.sync!
    @db, @redis = source.monitors.order(:key).to_a
  end

  test "a line is down if any of its monitors is down, hidden or not" do
    state @db, "up"
    state @redis, "down"
    assert_equal "down", line.state

    @redis.update!(outage_started_at: @now - 1.hour, hidden_at: @now, hidden_until: @now + 1.day)
    assert_equal "down", line.state
  end

  test "warn counts as up, and a monitor that's unknown or pending says nothing" do
    state @db, "warn"
    state @redis, "unknown"
    assert_equal "up", line.state

    state @db, "pending"
    assert_equal "no_data", line.state

    state @redis, "down"
    assert_equal "down", line.state
  end

  test "uptime is the share of the window it was up" do
    history @db, [ "pending", "up", @now - 100.days ], [ "up", "down", @now - 2.hours ], [ "down", "up", @now - 2.hours + 36.minutes ]
    history @redis, [ "pending", "up", @now - 100.days ]

    assert_in_delta 1 - 36.0 / 1440, line.uptime(24.hours)
    assert_in_delta 1 - 36.0 / (7 * 1440), line.uptime(7.days)
    assert_in_delta 1 - 36.0 / (90 * 1440), line.uptime(90.days)
  end

  test "an outage two monitors share counts once, from the first down to the last recovery" do
    history @db, [ "pending", "up", @now - 100.days ], [ "up", "down", @now - 5.hours ], [ "down", "up", @now - 5.hours + 30.minutes ]
    history @redis, [ "pending", "up", @now - 100.days ], [ "up", "down", @now - 5.hours + 15.minutes ], [ "down", "up", @now - 5.hours + 45.minutes ]

    assert_in_delta 1 - 45.0 / 1440, line.uptime(24.hours)
  end

  test "time Pedant couldn't tell is left out, rather than counted as up or down" do
    history @db, [ "pending", "up", @now - 100.days ], [ "up", "unknown", @now - 20.hours ], [ "unknown", "down", @now - 8.hours ], [ "down", "up", @now - 4.hours ]
    history @redis, [ "pending", "unknown", @now - 20.hours ], [ "unknown", "up", @now - 8.hours ]

    # Known for 12 of the 24 hours: 4 hours down while the other was up, 4 up
    # before that, and 4 since.
    assert_in_delta 8.0 / 12, line.uptime(24.hours)
  end

  test "a monitor that's newer than the window counts only from its first result" do
    history @db, [ "pending", "up", @now - 1.hour ]
    history @redis, [ "pending", "up", @now - 1.hour ]

    assert_equal 1.0, line.uptime(90.days)
  end

  test "a line that never had data has no uptime" do
    assert_nil line.uptime(24.hours)
    assert_nil line.since
  end

  test "since is when the line's current state began, whichever monitor began it" do
    history @db, [ "pending", "up", @now - 100.days ], [ "up", "down", @now - 3.hours ], [ "down", "up", @now - 1.hour ]
    history @redis, [ "pending", "up", @now - 100.days ]

    assert_equal "up", line.state
    assert_equal @now - 1.hour, line.since
  end

  test "since is nil when the line hasn't changed within the longest window" do
    history @db, [ "pending", "up", @now - 100.days ]
    history @redis, [ "pending", "up", @now - 95.days ]

    assert_nil line.since
  end

  private
    def line = StatusPage::Line.new(name: "Booko", monitors: [ @db, @redis ].map(&:reload), now: @now)

    def state(monitor, state) = monitor.update!(state: state)

    def history(monitor, *changes)
      changes.each { |from, to, at| monitor.state_changes.create!(from_state: from, to_state: to, changed_at: at) }
      monitor.update!(state: changes.last[1], state_changed_at: changes.last[2])
    end
end
