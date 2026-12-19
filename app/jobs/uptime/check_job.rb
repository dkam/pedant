# Runs one monitor's check and records it, then what its readers make of the
# answer (ADR 0052). A failure while Pedant itself can't reach the world, or
# look a name up, is recorded as unknown, not down (Uptime::Connectivity).
# The dashboards refresh on the scheduler's next tick (Uptime::ScheduleChecksJob).
class Uptime::CheckJob < ApplicationJob
  queue_as :checks
  discard_on ActiveJob::DeserializationError

  def perform(monitor)
    return if monitor.retired?

    result = monitor.check
    if result.down? && !Uptime::Connectivity.online?
      result = Uptime::Result.new(status: "unknown", message: "Pedant is offline, or can't look names up: #{result.message}")
    end

    monitor.record(result)
    monitor.record_readers(result)
  end
end
