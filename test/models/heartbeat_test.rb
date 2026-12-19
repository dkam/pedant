require "test_helper"

# Pedant's heartbeat says "ok" to Splat only while Pedant is doing its job
# (#21, ADR 0039). On grab01 on 2026-11-25 it ran for eight hours unable to
# fetch its sources or look names up, and nothing outside it noticed.
class HeartbeatTest < ActiveSupport::TestCase
  setup do
    @source = monitor_source("monitors.yml" => {
      "splat" => { "http" => "http://splat.local:3030/up" },
      "backup" => { "http" => "http://backup.local/up", "interval" => 3600 }
    })
    @source.sync!
    @splat, @backup = @source.monitors.find_by!(key: "splat"), @source.monitors.find_by!(key: "backup")
    [ @splat, @backup ].each { |monitor| monitor.record(Uptime::Result.new(status: "up")) }
    @started_at = 1.day.ago

    @sent = []
    Heartbeat.sender = ->(status) { @sent << status }
  end

  teardown { Heartbeat.sender = Heartbeat::SEND }

  test "Pedant is well while its checks are made, it can tell, and its sources are current" do
    assert_empty heartbeat.problems

    heartbeat.beat!

    assert_equal [ :ok ], @sent
  end

  test "a check overdue by five minutes past its interval is a fault, naming the monitor" do
    travel 5.minutes + 59.seconds
    assert_empty heartbeat.problems

    travel 2.seconds
    assert_equal [ "1 check overdue: splat" ], heartbeat.problems
  end

  test "an overdue certificate check is a fault too" do
    write_monitor_files(@source.path, "certs/monitors.yml" => { "booko-cert" => { "tls" => "booko.com.au" } })
    @source.sync!
    cert = @source.monitors.find_by!(key: "booko-cert")
    cert.record(Uptime::Result.new(status: "up"))

    travel 1.hour + 5.minutes + 1.second
    Uptime::Monitor.where.not(id: cert.id).update_all(last_checked_at: Time.current)
    @source.sync!

    assert_equal [ "1 check overdue: booko-cert" ], heartbeat.problems
  end

  test "each clock starts no earlier than Pedant did, so a restart isn't a fault" do
    travel 2.hours
    @started_at = 1.minute.ago

    assert_empty heartbeat.problems
  end

  # Unknown means Pedant couldn't tell (ADR 0008). Once is a blip; still
  # unknown at a check five minutes on, Pedant has been unable to tell for
  # five minutes. A monitor checked hourly stays unknown for an hour after a
  # blip, which isn't Pedant's fault.
  test "a monitor still unknown at a check five minutes after it went unknown is a fault, not one blip" do
    unknown = Uptime::Result.new(status: "unknown", message: "Pedant is offline")
    travel 1.second # on a whole second, as every time after a travel is
    @splat.record(unknown)
    @backup.record(unknown)

    travel 4.minutes + 59.seconds
    @splat.record(unknown)
    assert_empty heartbeat.problems

    travel 1.second
    @splat.record(unknown)
    assert_equal [ "1 monitor unknown for 5 minutes, so Pedant can't tell whether it's up: splat" ], heartbeat.problems
  end

  # A reader (ADR 0052) has no interval of its own, and is unknown while the
  # monitor it reads gets no answer: that monitor is down, and says so.
  test "a reader is never overdue, and a reader that stays unknown isn't Pedant failing" do
    write_monitor_files(@source.path, "queue/monitors.yml" => { "splat-queue" => { "reads" => "splat", "expect_json" => { "queue" => "ok" } } })
    @source.sync!
    reader = @source.monitors.find_by!(key: "splat-queue")
    unknown = Uptime::Result.new(status: "unknown", message: "Can't read Splat's answer: Connection refused")
    travel 1.second
    reader.record(unknown)

    travel 10.minutes
    [ @splat, @backup ].each { |monitor| monitor.record(Uptime::Result.new(status: "down", message: "Connection refused")) }
    reader.record(unknown)
    @source.sync!

    assert_empty heartbeat.problems
  end

  test "a source that can't fetch for fifteen minutes is a fault, saying why" do
    url, = upstream_repo("monitors.yml" => { "kith" => { "http" => "http://kith.local:3040/up" } })
    source = Source.create!(name: "booko-services", url: url, branch: "main")
    source.sync!
    FileUtils.rm_rf(url.delete_prefix("file://"))
    source.sync!
    failing_since = source.fetch_failing_since.utc.iso8601

    travel 14.minutes
    source.sync!
    keep_up
    assert_empty heartbeat.problems

    travel 2.minutes
    source.sync!
    keep_up
    assert_equal 1, heartbeat.problems.size
    assert_match "booko-services has failed to fetch since #{failing_since}: Couldn't fetch main from #{url}", heartbeat.problems.sole
  end

  test "a source whose sync has stopped is a fault" do
    synced_at = @source.synced_at
    travel 15.minutes + 1.second
    Uptime::Monitor.update_all(last_checked_at: Time.current)

    assert_equal [ "koti hasn't synced since #{synced_at.utc.iso8601}" ], heartbeat.problems
  end

  test "a fault sends error, and the log says why" do
    travel 7.minutes
    log = StringIO.new
    logger, Rails.logger = Rails.logger, ActiveSupport::Logger.new(log)

    heartbeat.beat!

    assert_equal [ :error ], @sent
    assert_match "Heartbeat: error: 1 check overdue: splat", log.string
  ensure
    Rails.logger = logger
  end

  private
    def heartbeat = Heartbeat.new(now: Time.current, started_at: @started_at)

    # Everything but the source under test keeps up: its checks are made and
    # the local source syncs.
    def keep_up
      Uptime::Monitor.update_all(last_checked_at: Time.current)
      @source.sync!
    end
end
