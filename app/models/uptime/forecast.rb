# When a value will reach a level, from its trend (ADRs 0023, 0057): free
# space reaching 0, or percent used reaching 100.
#
# Each window (the last day, the last week, in clock hours) is fitted
# separately, and the sooner answer wins. Within a window:
#
# - Values are taken as the median of each clock hour, so a dip shorter than
#   half an hour doesn't move the line at all, and the same values give the
#   same line whichever minute it's asked.
# - The fit starts again after a cleanup: an hour further from the level than
#   every hour in the RESTART_LOOKBACK before it, by more than RESTART_JUMP of
#   its distance. A dip that recovers only gets back to where it was, so it
#   doesn't restart the fit.
# - The time left is read off the fitted line, not the latest value.
# - A line says nothing about further ahead than REACH times the hours it
#   covers. A day of values can say what happens in three, and not in 14.
#
# And it has to hold: asked again as of each quarter of the hour before (HOLD),
# it must have said so every time. The latest of those dates is the answer, so
# one near a limit doesn't go back and forth across it.
class Uptime::Forecast
  WINDOWS = [ 24, 168 ].freeze
  MIN_HOURS = 6
  RESTART_LOOKBACK = 6
  RESTART_JUMP = 0.1
  REACH = 3
  HOLD = [ 0, 15, 30, 45, 60 ].map(&:minutes).freeze
  # How far back it needs values from: a full week, as of an hour ago.
  LOOKBACK = WINDOWS.max.hours + HOLD.max

  # points: [time, value] pairs, oldest first.
  def initialize(points, reaches:, now: Time.current)
    @hours = points.group_by { |time, _| clock_hour(time) }.sort
    @medians = {}
    @now = now
    @reaches = reaches.to_f
  end

  # Seconds until the trend reaches the level, 0 if it already has, or nil if
  # it isn't heading there (or there's too little to say).
  def time_left
    dates = HOLD.map { |ago| reached_at(@now - ago) }
    [ (dates.max - @now).round, 0 ].max if dates.all?
  end

  private
    # When the level is reached, going by the values up to a moment.
    def reached_at(moment)
      hours = hourly_medians(moment)
      return if hours.empty?

      # Which way is "towards": free space falls to 0, percent used rises to 100.
      @falling = hours.first.last > @reaches
      WINDOWS.filter_map { |window| reached_within(window, hours, moment) }.min
    end

    def reached_within(window, hours, moment)
      hours = hours.select { |time, _| clock_hour(time) > clock_hour(moment) - window }
      hours = hours.drop(last_restart(hours))
      return if hours.size < MIN_HOURS

      slope, intercept = fit(hours)
      at_moment = intercept + slope * moment.to_f
      return moment if distance(at_moment) <= 0
      return unless @falling ? slope.negative? : slope.positive?

      left = (@reaches - at_moment) / slope
      covered = clock_hour(hours.last.first) - clock_hour(hours.first.first) + 1
      moment + left if left <= REACH * covered.hours
    end

    # How far a value is from the level, on the side it started.
    def distance(value)
      @falling ? value - @reaches : @reaches - value
    end

    def last_restart(hours)
      hours.each_index.reverse_each.find(-> { 0 }) do |index|
        before = hours[[ index - RESTART_LOOKBACK, 0 ].max...index].map { |_, value| distance(value) }
        before.any? && distance(hours[index].last) - before.max > RESTART_JUMP * distance(hours[index].last)
      end
    end

    def clock_hour(time) = time.to_i / 3600

    # Oldest first: [mean time, median value] for each clock hour of the
    # longest window, up to a moment, which cuts short the hour it falls in.
    def hourly_medians(moment)
      last = clock_hour(moment)
      @hours.filter_map do |hour, points|
        if hour == last
          so_far = points.select { |time, _| time <= moment }
          median_of(so_far) if so_far.any?
        elsif hour.between?(last - WINDOWS.max + 1, last)
          @medians[hour] ||= median_of(points)
        end
      end
    end

    def median_of(points)
      values = points.map(&:last).sort
      middle = values.size / 2
      median = values.size.odd? ? values[middle] : (values[middle - 1] + values[middle]) / 2
      [ Time.at(points.sum { |time, _| time.to_f } / points.size), median ]
    end

    # Least squares: value = intercept + slope * seconds.
    def fit(points)
      xs = points.map { |time, _| time.to_f }
      ys = points.map(&:last)
      x_mean = xs.sum / xs.size
      y_mean = ys.sum / ys.size
      slope = xs.zip(ys).sum { |x, y| (x - x_mean) * (y - y_mean) } / xs.sum { |x| (x - x_mean)**2 }
      [ slope, y_mean - slope * x_mean ]
    end
end
