# One monitor. Its definition is copied from monitors.yml on each sync (ADR
# 0016); everything else is observed.
#
# States:
# - pending: no conclusive result yet.
# - up / down: down only once failures in a row exceed `retries`. While
#   retrying it stays up (#retrying?), so a blip isn't counted as a flap.
# - warn: a value is past its warn limit, or a certificate expires within
#   warn_within. Not a failure, not a flap.
# - unknown: Pedant couldn't tell, because its own connection or name lookups
#   were down (Uptime::Connectivity), or, for a reader, because the monitor
#   it reads got no answer to read (ADR 0052). It neither counts as a failure
#   nor clears one.
#
# Push monitors' own behaviour (runs, schedules) is in Uptime::Monitor::Push,
# the values that pushes and http checks carry in Uptime::Monitor::Value, and
# readers of another monitor's answer in Uptime::Monitor::Reads.
class Uptime::Monitor < ApplicationRecord
  include Push, Value, Reads, Outages

  STATES = %w[ pending up warn down unknown ].freeze
  KINDS = %w[ http tcp tls push reads ].freeze

  belongs_to :source
  has_many :checks, dependent: :delete_all
  has_many :state_changes, dependent: :delete_all
  # What a push monitor with reports: last said its host runs (ADR 0046).
  has_one :host_report, dependent: :delete

  scope :active, -> { where(retired_at: nil) }
  # Push monitors that report what a host runs. options is JSON, in which a
  # monitor without reports: has no such key.
  scope :reporters, -> { active.where(kind: "push").where("json_extract(options, '$.reports') IS NOT NULL") }
  # Down first, then unknown, warn and pending, then up; alphabetical within each.
  scope :by_urgency, -> { in_order_of(:state, %w[ down unknown warn pending up ]).order(:name) }

  validates :state, inclusion: { in: STATES }
  validates :kind, inclusion: { in: KINDS }

  def retired? = retired_at.present?
  def retrying? = state == "up" && consecutive_failures.positive?

  def record(result)
    now = Time.current

    transaction do
      checks.create!(status: result.status, latency_ms: result.latency_ms, message: result.message,
        value: result.value, duration_ms: result.duration_ms, checked_at: now)

      self.consecutive_failures = case result.status
      when "up", "warn" then 0
      when "down" then consecutive_failures + 1
      else consecutive_failures
      end

      previous_state = state
      change_state_to next_state(result), message: result.message, at: now
      track_outage previous_state, state, now, result.message
      self.last_value = result.value unless result.value.nil?
      update!(last_checked_at: now, next_check_at: next_due_from(now), last_latency_ms: result.latency_ms, last_message: result.message)
    end
  end

  # When it's next due: an active check one interval on (or now, for a new
  # one). Push monitors work it out from their interval or schedule. A
  # reader is never due: it's recorded with its monitor's check.
  def next_due_from(time, first: false)
    if push? then next_push_due_from(time)
    elsif reads? then nil
    elsif first then time
    else time + interval
    end
  end

  # When it's due after a sync redefined it (Source#sync!). A new monitor, or
  # one whose kind changed, is due as a new one is. A change to when it's due
  # (its interval, grace, schedule or max runtime) counts again from its last
  # push or check (#22). Any other change keeps the due time, which may be a
  # claimed check's lease or the extra interval after Pedant was down.
  def due_after_sync(now)
    if new_record? || kind_changed? || next_check_at.nil? then next_due_from(now, first: true)
    elsif timing_changed?
      last = push? ? last_pushed_at : last_checked_at
      last ? next_due_from(last) : next_due_from(now, first: true)
    else next_check_at
    end
  end

  def timing_changed?
    interval_changed? || grace_changed? ||
      options_was.to_h.values_at("schedule", "max_runtime") != options.to_h.values_at("schedule", "max_runtime")
  end

  def push? = kind == "push"

  # The host it's about, when that's the machine itself and not a stack on it
  # (ADR 0056): its host:, or the host whose containers it reports.
  def host = options["host"] || reports

  # Marks a due monitor as queued, by pushing next_check_at past the time its
  # check could take (the timeout plus LEASE). Only one of two racing callers
  # wins. Recording the result sets the real next time; if the check is lost,
  # the lease runs out and it's claimed again.
  LEASE = 60.seconds

  def claim_for_check(now = Time.current)
    leased_until = now + timeout + LEASE
    claimed = self.class.where(id: id, next_check_at: next_check_at).update_all(next_check_at: leased_until) == 1
    self.next_check_at = leased_until if claimed
    claimed
  end

  # How many outages overlap the window, counting one still open from before
  # it: the "how often does it flap" half of the liveness model (ADR 0026).
  def flaps(within: 24.hours)
    Uptime::StateChange.outages_within([ id ], [ within ]).fetch(id).sole
  end

  # An active check asks the target. A push monitor is only checked once it's
  # overdue, so its check is the miss. An http check keeps its answer for
  # its readers, if it has any (#record_readers).
  def check
    case kind
    when "http"
      http = Uptime::HttpCheck.new(target: target, timeout: timeout, options: options, keep_answer: readers.exists?)
      judged(http.call).tap { @answer = http.answer }
    when "tcp" then Uptime::TcpCheck.new(target: target, timeout: timeout).call
    when "tls" then Uptime::TlsCheck.new(target: target, timeout: timeout, options: options).call
    when "push" then missed_push
    end
  end

  private
    def next_state(result)
      case result.status
      when "down" then consecutive_failures > retries ? "down" : state
      else result.status
      end
    end

    def change_state_to(new_state, message:, at:)
      return if new_state == state

      state_changes.create!(from_state: state, to_state: new_state, message: message, changed_at: at)
      self.state = new_state
      self.state_changed_at = at
    end
end
