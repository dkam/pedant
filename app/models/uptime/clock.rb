# When the check scheduler last ran, and when the process that ran it booted.
# Pedant was down since if the scheduler stopped for longer than GAP, or if
# Pedant restarted, however briefly, and pushes sent meanwhile were lost:
# that's Pedant's outage, not the jobs' (ADRs 0012, 0018, 0055).
class Uptime::Clock < ApplicationRecord
  GAP = 2.minutes

  # The clock as the tick before this one left it.
  Previous = Data.define(:ticked_at, :booted_at)

  # Records this tick, by a process that booted at booted_at, and returns the
  # one before it, or nil if there's never been one.
  def self.tick!(now = Time.current, booted_at: booted)
    clock = first_or_initialize
    previous = Previous.new(ticked_at: clock.ticked_at, booted_at: clock.booted_at) if clock.ticked_at
    clock.update!(ticked_at: now, booted_at: booted_at)
    previous
  end

  # Whether Pedant was down between the previous tick and now. A restart is a
  # tick by another process than the last one, which booted after that tick
  # was made: two processes taking turns aren't restarting each time.
  def self.down_since?(previous, now = Time.current, booted_at: booted)
    return false unless previous

    gap = previous.ticked_at < now - GAP
    restarted = previous.booted_at != booted_at && previous.ticked_at < booted_at
    gap || restarted
  end

  # This process's start (config/initializers/started_at.rb), as the database
  # keeps it: to the microsecond.
  def self.booted = Rails.application.config.x.started_at.floor(6)
end
