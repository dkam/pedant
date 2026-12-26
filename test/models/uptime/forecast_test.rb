require "test_helper"

# When a value will reach a level, from its trend (ADRs 0023, 0057).
class Uptime::ForecastTest < ActiveSupport::TestCase
  NOW = Time.utc(2026, 10, 4, 12, 0)

  test "free space falling steadily reaches zero when the line says" do
    # 1 GB an hour, 60 GB left now.
    points = samples(hours: 24) { |hours_ago| 60 + hours_ago }

    assert_in_delta 60.hours, forecast(points, reaches: 0), 1.hour
  end

  test "a value rising towards its level works too, such as percent used towards 100" do
    points = samples(hours: 24) { |hours_ago| 70 - hours_ago * 0.5 }

    assert_in_delta 60.hours, forecast(points, reaches: 100), 1.hour
  end

  test "a trend heading away from the level is no forecast" do
    assert_nil forecast(samples(hours: 24) { |hours_ago| 50 - hours_ago }, reaches: 0)
  end

  test "a flat value is no forecast" do
    assert_nil forecast(samples(hours: 24) { 50 }, reaches: 0)
  end

  test "fewer than 6 hourly values is no forecast yet" do
    assert_nil forecast(samples(hours: 4) { |hours_ago| 10 + hours_ago }, reaches: 0)
  end

  # ADR 0057.
  test "a trend says nothing about further ahead than 3 times the hours it covers" do
    falling = ->(hours) { samples(hours: hours) { |hours_ago| 100 + hours_ago } }

    assert_nil forecast(falling.(24), reaches: 0)
    assert_in_delta 100.hours, forecast(falling.(48), reaches: 0), 1.hour
  end

  test "one step down isn't a trend" do
    # pg02 on 2026-12-26: 0.64 GB went at once, and it read as full in 5 days.
    points = samples(hours: 40) { |hours_ago| hours_ago > 8 ? 10.1 : 9.46 }

    assert_nil forecast(points, reaches: 0)
  end

  test "a forecast has to have held for the last hour" do
    falling = ->(hours) { samples(hours: hours) { |hours_ago| 10 + hours_ago } }

    # The sixth hour has only just begun.
    assert_nil forecast(falling.(5), reaches: 0)
    assert_in_delta 10.hours, forecast(falling.(6), reaches: 0), 1.hour
  end

  test "with no new values, the date it gives doesn't depend on the minute it's asked" do
    # A cleanup that took 6 hours, from 30 to 54 GB, then 2 GB an hour for 12.
    points = samples(hours: 30) do |hours_ago, minute|
      ago = hours_ago + (55 - minute) / 60.0
      if ago <= 12 then 30 + ago * 2
      elsif ago <= 18 then 54 - (ago - 12) * 4
      else 30
      end
    end

    dates = 0.step(55, 5).map { |minute| minute.minutes + forecast(points, reaches: 0, now: NOW + minute.minutes) }

    assert_operator dates.max - dates.min, :<, 1.hour
  end

  test "a cleanup starts the fit again, so the slope before it is forgotten" do
    # Falling 2 GB an hour for 3 days, then a prune freed 100 GB, and it's
    # been flat for the 12 hours since.
    points = samples(hours: 84) { |hours_ago| hours_ago > 12 ? 20 + (hours_ago - 12) * 2 : 120 }

    assert_nil forecast(points, reaches: 0)
  end

  test "after a cleanup, only the slope since counts" do
    # Fast fall before the prune; 2 GB an hour since, 100 GB left.
    points = samples(hours: 84) { |hours_ago| hours_ago > 24 ? 20 + (hours_ago - 24) * 3 : 100 + hours_ago * 2 }

    assert_in_delta 50.hours, forecast(points, reaches: 0), 2.hours
  end

  test "a dip that recovers, like a nightly backup, doesn't restart the fit" do
    # 0.25 GB an hour over a week, with a 40 GB dip for 10 minutes each night.
    points = samples(hours: 168) do |hours_ago, minute|
      level = 50 + hours_ago * 0.25
      hours_ago % 24 == 2 && minute < 10 ? level - 40 : level
    end

    assert_in_delta 200.hours, forecast(points, reaches: 0), 20.hours
  end

  test "a dip happening right now barely moves the forecast" do
    points = samples(hours: 24) { |hours_ago| 60 + hours_ago }
    points[-1] = [ NOW, 20.0 ]

    assert_in_delta 60.hours, forecast(points, reaches: 0), 6.hours
  end

  test "the sooner of the day and the week wins, so a change of pace shows quickly" do
    # 0.1 GB an hour for six days, then 2 GB an hour over the last day.
    points = samples(hours: 168) { |hours_ago| hours_ago > 24 ? 52 + (hours_ago - 24) * 0.1 : 4 + hours_ago * 2 }

    assert_in_delta 2.hours, forecast(points, reaches: 0), 1.hour
  end

  test "values older than the week are ignored" do
    # A steep fall long ago, flat for the last week.
    points = samples(hours: 300) { |hours_ago| hours_ago > 200 ? 50 + (hours_ago - 200) * 5 : 50 }

    assert_nil forecast(points, reaches: 0)
  end

  test "already past the level is no time left" do
    assert_equal 0, forecast(samples(hours: 24) { |hours_ago| -2 + hours_ago * 0.1 }, reaches: 0)
  end

  private
    # A sample every 5 minutes for the given hours, oldest first, ending now.
    # The block gets whole hours ago and the minute within that hour.
    def samples(hours:)
      (hours * 12).downto(0).map do |step|
        minutes_ago = step * 5
        [ NOW - minutes_ago.minutes, yield(minutes_ago / 60, 55 - minutes_ago % 60).to_f ]
      end
    end

    def forecast(points, reaches:, now: NOW)
      Uptime::Forecast.new(points, reaches: reaches, now: now).time_left
    end
end
