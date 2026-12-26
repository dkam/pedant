# A monitor's value: a number a push carries (ADR 0019), or that an http check
# reads from its answer (ADR 0047). It's judged against the limits in
# monitors.yml, and against when its trend gets to a level (ADRs 0023, 0057).
module Uptime::Monitor::Value
  extend ActiveSupport::Concern

  def value_settings = options["value"] || {}
  def forecast? = value_settings["forecast"].is_a?(Hash)

  # Seconds until the values reach the forecast's level (ADR 0023), or nil if
  # they aren't heading there, as far as they can say. A number given is counted as the value now.
  def forecast_time_left(number = nil)
    now = Time.current
    points = checks.where(checked_at: (now - Uptime::Forecast::LOOKBACK)..).where.not(value: nil).order(:checked_at).pluck(:checked_at, :value)
    points << [ now, number ] if number
    Uptime::Forecast.new(points, reaches: value_settings["forecast"]["reaches"], now: now).time_left
  end

  def forecast_in_words(time_left = forecast_time_left)
    reaches = format_value(value_settings["forecast"]["reaches"].to_f)
    time_left ? "Reaches #{reaches} in about #{roughly(time_left)}" : "No sign of reaching #{reaches}"
  end

  def format_value(number)
    return if number.nil?
    shown = number % 1 == 0 ? number.to_i : number
    unit = value_settings["unit"]
    unit.blank? ? shown.to_s : (unit == "%" ? "#{shown}%" : "#{shown} #{unit}")
  end

  private
    # An http check's result, with the value it read judged. The check's own
    # down wins, as a push's does.
    def judged(result)
      return result if result.down?

      status, message = judge(result.value)
      result.with(status: status, message: message)
    end

    def judge(number)
      return [ "up", nil ] if number.nil?

      limits = value_settings
      forecast = limits["forecast"]
      time_left = forecast_time_left(number) if forecast
      { "down" => %w[ down_above down_below ], "warn" => %w[ warn_above warn_below ] }.each do |status, (above, below)|
        return [ status, limit_message(number, "over", limits[above]) ] if limits[above] && number > limits[above]
        return [ status, limit_message(number, "under", limits[below]) ] if limits[below] && number < limits[below]

        within = forecast && forecast["#{status}_within"]
        return [ status, forecast_message(number, time_left) ] if time_left && within && time_left <= within
      end
      [ "up", nil ]
    end

    def forecast_message(number, time_left)
      "#{value_settings["label"].presence || "Value"} #{format_value(number)}, reaches #{format_value(value_settings["forecast"]["reaches"].to_f)} in about #{roughly(time_left)}"
    end

    # Days once it's a day or more, then hours, then minutes.
    def roughly(seconds)
      name, size = { "day" => 1.day, "hour" => 1.hour, "minute" => 1.minute }.find { |_, size| seconds >= size } || [ "minute", 1.minute ]
      count = [ (seconds / size.to_f).round, 1 ].max
      "#{count} #{name.pluralize(count)}"
    end

    def limit_message(number, direction, limit)
      "#{value_settings["label"].presence || "Value"} #{format_value(number)} (#{direction} #{format_value(limit.to_f)})"
    end
end
