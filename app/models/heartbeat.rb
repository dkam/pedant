# Pedant's heartbeat (ADRs 0008, 0039): a check-in to Splat every minute
# (config/recurring.yml), so that when Pedant goes quiet, something that
# isn't Pedant says so. It says "ok" only while Pedant is doing its job, not
# merely running:
#
# - its checks are being made: no active check (http, tcp or tls) has gone
#   SLACK past its interval unchecked;
# - it can tell up from down: no monitor is still unknown at a check SLACK
#   after it went unknown (Uptime::Connectivity). Once is a blip;
# - its sources are current: each has synced within STALE, and none has failed
#   to fetch for STALE.
#
# Readers (ADR 0052) count for neither of the first two. One has no interval:
# it's recorded with its monitor's check, which is counted. And one that's
# unknown is waiting on that monitor's answer, which isn't Pedant failing.
#
# Otherwise it says "error", and the log says why. Every clock starts no
# earlier than Pedant did, so a restart isn't a fault, and neither are the
# minutes after Pedant was down.
class Heartbeat
  SLUG = "pedant"
  SLACK = 5.minutes
  STALE = 15.minutes

  # Splat registers the monitor from this, and counts a check-in missed five
  # minutes after it was due: longer than a deploy's restart.
  SEND = ->(status) do
    Sentry.capture_check_in(SLUG, status,
      monitor_config: Sentry::Cron::MonitorConfig.from_interval(1, :minute, checkin_margin: 5))
  end
  cattr_accessor :sender, default: SEND

  def initialize(now: Time.current, started_at: Rails.application.config.x.started_at)
    @now, @started_at = now, started_at
  end

  def problems
    [ overdue, unknown, *sources ].compact
  end

  def beat!
    found = problems
    Rails.logger.warn("Heartbeat: error: #{found.join("; ")}") if found.any?
    sender.call(found.empty? ? :ok : :error)
  end

  private
    def overdue
      late = Uptime::Monitor.active.where.not(kind: %w[ push reads ]).order(:key).select do |monitor|
        since(monitor.last_checked_at || monitor.created_at) < @now - monitor.interval.seconds - SLACK
      end
      "#{late.size} #{"check".pluralize(late.size)} overdue: #{late.map(&:key).join(", ")}" if late.any?
    end

    def unknown
      stuck = Uptime::Monitor.active.where(state: "unknown").where.not(kind: "reads").order(:key).select do |monitor|
        monitor.last_checked_at && monitor.last_checked_at - since(monitor.state_changed_at) >= SLACK
      end
      if stuck.any?
        "#{stuck.size} #{"monitor".pluralize(stuck.size)} unknown for #{SLACK.inspect}, " \
          "so Pedant can't tell whether #{stuck.one? ? "it's" : "they're"} up: #{stuck.map(&:key).join(", ")}"
      end
    end

    def sources
      Source.order(:name).map do |source|
        synced = source.synced_at || source.created_at
        if since(synced) < @now - STALE
          "#{source.name} hasn't synced since #{iso(synced)}"
        elsif source.fetch_failing_since && since(source.fetch_failing_since) < @now - STALE
          "#{source.name} has failed to fetch since #{iso(source.fetch_failing_since)}: #{source.sync_error_list.first}"
        end
      end
    end

    def since(time) = [ time, @started_at ].compact.max
    def iso(time) = time.utc.iso8601
end
