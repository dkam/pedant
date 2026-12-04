# A public status page (ADR 0040), defined under status_pages: in a source's
# monitors.yml. Each line rolls up monitors from the same repo
# (StatusPage::Line). Like a monitor's definition, the row is a copy of the
# file, rewritten at every sync (Source#sync!); what the page shows is worked
# out from the monitors' state changes.
#
# It's at /status/<key> on Pedant, and at / on its host, if it has one, which
# shows nothing else of Pedant (config/routes.rb).
class StatusPage < ApplicationRecord
  belongs_to :source

  normalizes :host, with: ->(host) { host.strip.downcase.presence }

  # The page whose own host this is, if any.
  def self.for_host(host)
    find_by(host: host.downcase) if host.present?
  end

  # Its lines in order, each with the monitors it rolls up. A monitor retired
  # since the page was last synced drops out.
  def status_lines(now: Time.current)
    monitors = source.monitors.active.where(key: lines.flat_map { |line| line["monitors"] }).index_by(&:key)
    lines.map do |line|
      StatusPage::Line.new(name: line["name"], monitors: monitors.values_at(*line["monitors"]).compact, now: now)
    end
  end
end
