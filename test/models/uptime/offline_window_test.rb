require "test_helper"

# Recording, after the fact, that Pedant was offline: what 0.12.0 and 0.12.1
# saw as down while they couldn't look names up becomes unknown, as
# Uptime::Connectivity would record it now.
class Uptime::OfflineWindowTest < ActiveSupport::TestCase
  setup do
    @source = monitor_source("monitors.yml" => {
      "booko-au" => { "http" => "https://booko.com.au/up" },
      "c2a2" => { "http" => "https://c2a2.booko.info/up" }
    })
    @source.sync!
    @booko, @c2a2 = @source.monitors.order(:key).to_a.values_at(0, 1)
    @start = Time.utc(2026, 11, 25, 20, 25)
    @finish = Time.utc(2026, 11, 25, 21, 17)
  end

  test "a down and its recovery in the window become unknown, and so do its failed checks" do
    history @booko, [ "pending", "up", @start - 50.days ], [ "up", "down", at(20, 31, 45) ], [ "down", "up", at(21, 16, 1) ]
    @booko.checks.create!(status: "down", message: "getaddrinfo", checked_at: at(20, 30, 45))
    @booko.checks.create!(status: "down", message: "getaddrinfo", checked_at: at(20, 31, 45))
    @booko.checks.create!(status: "up", checked_at: at(21, 16, 1))
    assert_equal 1, outages(@booko)

    result = Uptime::OfflineWindow.new(@start, @finish).apply!

    assert_equal [ %w[ pending up ], %w[ up unknown ], %w[ unknown up ] ], transitions(@booko)
    assert_equal %w[ unknown unknown up ], @booko.checks.order(:checked_at).pluck(:status)
    assert_equal 0, outages(@booko)
    assert_equal({ "booko-au" => { state_changes: 2, checks: 2 } }, result.corrected)
    assert_empty result.skipped
  end

  test "each down of a flap in the window becomes unknown, and each change after one starts from unknown" do
    history @c2a2, [ "pending", "up", @start - 50.days ], [ "up", "down", at(20, 34, 15) ], [ "down", "up", at(20, 36, 16) ],
      [ "up", "down", at(20, 38, 30) ], [ "down", "up", at(21, 16, 2) ]

    Uptime::OfflineWindow.new(@start, @finish).apply!

    assert_equal [ %w[ pending up ], %w[ up unknown ], %w[ unknown up ], %w[ up unknown ], %w[ unknown up ] ], transitions(@c2a2)
  end

  test "a monitor still down when the window ends is left as it is, and named" do
    history @booko, [ "pending", "up", @start - 50.days ], [ "up", "down", at(20, 31, 45) ], [ "down", "up", at(21, 30) ]
    @booko.checks.create!(status: "down", checked_at: at(20, 31, 45))

    result = Uptime::OfflineWindow.new(@start, @finish).apply!

    assert_equal [ %w[ pending up ], %w[ up down ], %w[ down up ] ], transitions(@booko)
    assert_equal %w[ down ], @booko.checks.pluck(:status)
    assert_equal [ "booko-au" ], result.skipped
    assert_empty result.corrected
  end

  test "outages outside the window, and one that began before it, are left as they are" do
    history @booko, [ "pending", "up", @start - 50.days ], [ "up", "down", @start - 2.days ], [ "down", "up", @start - 2.days + 5.minutes ],
      [ "up", "down", @start - 10.minutes ], [ "down", "up", at(20, 40) ], [ "up", "down", @finish + 1.hour ], [ "down", "up", @finish + 2.hours ]
    @booko.update!(state: "up")

    result = Uptime::OfflineWindow.new(@start, @finish).apply!

    assert_equal [ %w[ pending up ], %w[ up down ], %w[ down up ], %w[ up down ], %w[ down up ], %w[ up down ], %w[ down up ] ], transitions(@booko)
    assert_empty result.corrected
  end

  test "the window has to have ended, after it began" do
    assert_raises(ArgumentError) { Uptime::OfflineWindow.new(@finish, @start) }
    assert_raises(ArgumentError) { Uptime::OfflineWindow.new(1.hour.ago, 1.hour.from_now) }
  end

  private
    def at(hour, minute, second = 0) = Time.utc(2026, 11, 25, hour, minute, second)

    def history(monitor, *changes)
      changes.each { |from, to, at| monitor.state_changes.create!(from_state: from, to_state: to, changed_at: at) }
      monitor.update!(state: changes.last[1], state_changed_at: changes.last[2])
    end

    def transitions(monitor) = monitor.state_changes.order(:changed_at, :id).pluck(:from_state, :to_state)

    def outages(monitor) = Uptime::StateChange.outages_within([ monitor.id ], [ 7.days ], now: @finish + 1.day).fetch(monitor.id).sole
end
