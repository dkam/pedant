# What a push monitor does beyond up and down (ADR 0019):
#
# - A value (value=87), judged against the limits monitors.yml gives it
#   (Uptime::Monitor::Value). The limits live in git, never in the push, so a
#   script can't loosen its own.
# - Runs: status=start, then the finish. The duration is kept, and a run
#   longer than max_runtime is down without waiting for the interval.
# - A cron schedule in place of an interval, so days off aren't missed.
# - A host's report: what runs on the host that reports: names (ADR 0046).
module Uptime::Monitor::Push
  extend ActiveSupport::Concern

  # Tailscale's addresses. A push monitor without from: takes pushes only
  # from these (ADRs 0024, 0027).
  TAILNET = %w[ 100.64.0.0/10 fd7a:115c:a1e0::/48 ].map { |range| IPAddr.new(range) }.freeze

  # Where this monitor takes pushes from: monitors.yml's from:, or the tailnet.
  def push_sources = options["from"] || [ "tailnet" ]

  # A push from anywhere else is refused as if its token were unknown. An
  # IPv4 address written as IPv6 (::ffff:192.0.2.1) is the IPv4 address.
  def accepts_push_from?(address)
    client = IPAddr.new(address.to_s).native
    push_sources.any? do |source|
      source == "tailnet" ? TAILNET.any? { |range| range.include?(client) } : IPAddr.new(source).include?(client)
    end
  rescue IPAddr::Error
    false
  end

  # Turns a push's parameters into a result. The job's own down wins; then
  # the down limits, the forecast's down_within, the warn limits, and the
  # forecast's warn_within.
  def push_result(status:, value: nil, message: nil, latency_ms: nil)
    number = Float(value) if value.present?
    return Uptime::Result.new(status: "down", message: message || "Job reported down", value: number, latency_ms: latency_ms) if status == "down"

    judged_status, limit_message = judge(number)
    Uptime::Result.new(status: judged_status, message: limit_message || message, value: number, latency_ms: latency_ms)
  rescue ArgumentError
    Uptime::Result.new(status: "down", message: "Pushed value #{value.to_s.truncate(40).inspect} isn't a number", latency_ms: latency_ms)
  end

  # A push arrived. A push monitor has no retries: the job said how it went.
  # If a run was started, this is its finish. It ends a hide that waited for
  # the next run (ADR 0033): recovering clears it, and a failure reminds.
  def record_push(result)
    now = Time.current
    if started_at
      result = result.with(duration_ms: ((now - started_at) * 1000).round)
      self.started_at = nil
    end
    self.last_pushed_at = now

    transaction do
      waited_for_this = hidden_until_next_push
      record(result)
      end_hide(now) if waited_for_this && hidden_until
    end
  end

  # status=start. With a max_runtime, the run must finish by then.
  def start_run!(now = Time.current)
    self.started_at = now
    self.next_check_at = [ next_check_at, now + max_runtime ].compact.min if max_runtime
    save!
  end

  def next_push_due_from(time)
    due = (scheduled? ? next_scheduled_after(time) : time + interval) + grace
    due = [ due, started_at + max_runtime ].min if started_at && max_runtime
    due
  end

  def scheduled? = options["schedule"].present?
  def max_runtime = options["max_runtime"]
  # The host whose containers its pushes report, or nil.
  def reports = options["reports"]

  def schedule_in_words
    "#{options["schedule"]} (#{options["timezone"]})" if scheduled?
  end

  private
    def missed_push
      if started_at && max_runtime && Time.current >= started_at + max_runtime
        Uptime::Result.new(status: "down", message: "Started #{Uptime.to_the_minute(Time.current - started_at)} ago, still running")
      else
        Uptime::Result.new(status: "down", message: "No push for #{Uptime.to_the_minute(Time.current - (last_pushed_at || created_at))}")
      end
    end

    def next_scheduled_after(time)
      Fugit.parse_cron("#{options["schedule"]} #{options["timezone"]}").next_time(time).to_t
    end
end
