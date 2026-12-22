# A monitor's value, its limits and its forecast (ADRs 0019, 0023, 0047): part
# of push_monitors and monitor_history over MCP.
class Readout::Value
  LIMITS = %w[ warn_above warn_below down_above down_below ].freeze

  def initialize(monitor)
    @monitor = monitor
  end

  # nil for a monitor without one.
  def to_h
    settings = @monitor.value_settings
    return if settings.empty?

    {
      label: settings["label"],
      unit: settings["unit"],
      last: @monitor.last_value,
      shown: @monitor.format_value(@monitor.last_value),
      limits: settings.slice(*LIMITS),
      forecast: (forecast(settings["forecast"]) if @monitor.forecast?)
    }
  end

  private
    def forecast(settings)
      time_left = @monitor.forecast_time_left
      {
        reaches: settings["reaches"],
        down_within_seconds: settings["down_within"],
        warn_within_seconds: settings["warn_within"],
        # nil while it isn't heading there, or has fewer than 6 hours of values.
        reaches_in_seconds: time_left,
        summary: @monitor.forecast_in_words(time_left)
      }
    end
end
