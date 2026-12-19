# A reader judges the answer another monitor's http check got, instead of
# asking for one of its own (ADR 0052): one request, and from it several
# values or conditions, each with its own state, limits, forecast and alerts.
#
# It's recorded straight after its monitor's check, so it has no interval or
# timeout of its own and is never due. When that check got no answer to read,
# the reader is unknown, which never alerts: the monitor it reads is the one
# that says so, once.
module Uptime::Monitor::Reads
  extend ActiveSupport::Concern

  def reads? = kind == "reads"

  # The http monitor a reader reads: the one with its target's key, in the
  # same repo.
  def read_monitor
    Uptime::Monitor.active.find_by(source_id: source_id, kind: "http", key: target) if reads?
  end

  # The readers of an http monitor's answers.
  def readers
    Uptime::Monitor.active.where(source_id: source_id, kind: "reads", target: key)
  end

  # Records what each reader makes of the answer this monitor's #check got,
  # once the check's own result is recorded: that result says why there's no
  # answer, if there isn't one.
  def record_readers(result)
    return unless kind == "http"

    readers.find_each { |reader| reader.record(reader.read(@answer, result, from: self)) }
  end

  # A reader's result, from the answer its monitor got. It's judged as an
  # http check judges its own answer. With no answer, or one its monitor's
  # own expect_body or expect_json found wrong, it's unknown; a value it can
  # still read is kept, so its graph has no gap.
  def read(answer, result, from:)
    body_check = Uptime::BodyCheck.new(options)

    if answer.nil? || answer.problem
      value, _problem = body_check.value(answer.body) if answer && body_check.value?
      why = answer&.problem || result.message || "it wasn't kept"
      return Uptime::Result.new(status: "unknown", value: value, message: "Can't read #{from.name}'s answer: #{why}")
    end

    problem, value = body_check.call(answer.body)
    judged(Uptime::Result.new(status: problem ? "down" : "up", message: problem, value: value))
  end
end
