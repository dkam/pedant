# A status page as the public sees it (ADR 0040): its lines' names, states,
# since when and uptimes, and a headline. Nothing about the monitors behind a
# line: no key, name, URL, host, message, latency or push detail, and not the
# page's own host. The HTML page and to_h (for a JSON endpoint later) both
# read from here.
class Readout::StatusPage
  def initialize(page, now: Time.current)
    @page = page
    @now = now
  end

  def title = @page.title
  def updated_at = @now

  def lines
    @lines ||= @page.status_lines(now: @now)
  end

  # "down" if any line is down, "up" if every line is up, otherwise "no_data".
  def state
    states = lines.map(&:state)
    if states.include?("down") then "down"
    elsif states.all?("up") then "up"
    else "no_data"
    end
  end

  def headline
    case state
    when "down"
      down = lines.select { |line| line.state == "down" }.map(&:name)
      "#{down.to_sentence} #{down.one? ? "is" : "are"} down"
    when "up" then "Everything is working"
    else
      unseen = lines.select { |line| line.state == "no_data" }.map(&:name)
      unseen.size == lines.size ? "No current data" : "No current data for #{unseen.to_sentence}"
    end
  end

  def to_h
    {
      title: title,
      headline: headline,
      state: state,
      lines: lines.map do |line|
        {
          name: line.name,
          state: line.state,
          since: Readout.iso(line.since),
          uptime: StatusPage::Line::WINDOWS.transform_values { |window| line.uptime(window) }
        }
      end,
      updated_at: Readout.iso(updated_at)
    }
  end
end
