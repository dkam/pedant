# Words and colours for a public status page (ADR 0040).
module StatusPagesHelper
  STATE_WORDS = { "up" => "Up", "down" => "Down", "no_data" => "No data" }.freeze
  STATE_COLOURS = { "up" => "bg-good-wash text-good", "down" => "bg-bad-wash text-bad", "no_data" => "bg-well text-soft" }.freeze
  WINDOW_WORDS = { day: "24 hours", week: "7 days", quarter: "90 days" }.freeze

  def status_state_in_words(state) = STATE_WORDS.fetch(state)
  def status_colours(state) = STATE_COLOURS.fetch(state)
  def status_window_in_words(window) = WINDOW_WORDS.fetch(window)

  # "Up for 3 days", or "Up for over 90 days" when it hasn't changed in the
  # longest window.
  def status_since_in_words(line)
    words = status_state_in_words(line.state)
    line.since ? "#{words} for #{time_ago_in_words(line.since)}" : "#{words} for over 90 days"
  end

  # 99.95%: cut, not rounded, so any time down never shows as 100%.
  def uptime_percent(share)
    return "–" if share.nil?
    return "100%" if share >= 1

    "#{format("%.2f", (share * 10_000).floor / 100.0)}%"
  end
end
