require "test_helper"

# Whether Pedant was down between two of its scheduler's ticks (ADRs 0018,
# 0055): a gap, or a restart however short.
class Uptime::ClockTest < ActiveSupport::TestCase
  BOOTED = Time.utc(2026, 12, 19, 20, 53, 49, 123456)

  test "the first tick has none before it" do
    assert_nil Uptime::Clock.tick!(booted_at: BOOTED)
    assert_not Uptime::Clock.down_since?(nil, booted_at: BOOTED)
  end

  test "each tick says when the one before it was, and when the process that made it booted" do
    Uptime::Clock.tick!(BOOTED + 15.seconds, booted_at: BOOTED)

    previous = Uptime::Clock.tick!(BOOTED + 30.seconds, booted_at: BOOTED)

    assert_equal [ BOOTED + 15.seconds, BOOTED ], [ previous.ticked_at, previous.booted_at ], "to the microsecond"
  end

  test "the same process ticking within the gap was up throughout, and past it was down" do
    previous = Uptime::Clock::Previous.new(ticked_at: BOOTED + 1.minute, booted_at: BOOTED)

    assert_not Uptime::Clock.down_since?(previous, BOOTED + 1.minute + 15.seconds, booted_at: BOOTED)
    assert Uptime::Clock.down_since?(previous, BOOTED + 4.minutes, booted_at: BOOTED)
  end

  # The 0.22.0 deploy on 2026-12-19: a restart of under a minute, and a push
  # that came while it was going on.
  test "a process that booted after the last tick means Pedant restarted, however briefly" do
    previous = Uptime::Clock::Previous.new(ticked_at: BOOTED - 20.seconds, booted_at: BOOTED - 1.hour)

    assert Uptime::Clock.down_since?(previous, BOOTED + 10.seconds, booted_at: BOOTED)
  end

  test "a clock last ticked before processes said when they booted was ticked before a restart" do
    previous = Uptime::Clock::Previous.new(ticked_at: BOOTED - 20.seconds, booted_at: nil)

    assert Uptime::Clock.down_since?(previous, BOOTED + 10.seconds, booted_at: BOOTED)
  end

  test "two processes taking turns aren't a restart each time" do
    previous = Uptime::Clock::Previous.new(ticked_at: BOOTED + 1.minute, booted_at: BOOTED - 1.hour)

    assert_not Uptime::Clock.down_since?(previous, BOOTED + 1.minute + 15.seconds, booted_at: BOOTED)
  end
end
