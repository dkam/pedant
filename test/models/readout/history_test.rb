require "test_helper"

class Readout::HistoryTest < ActiveSupport::TestCase
  setup do
    _token, digest = push_token
    @source = monitor_source("monitors.yml" => {
      "splat" => { "http" => "http://splat.local:3030/up", "retries" => 0 },
      "nas-backup" => { "push" => digest, "interval" => "1h" }
    })
    @source.sync!
    @splat = @source.monitors.find_by!(key: "splat")
    @push = @source.monitors.find_by!(key: "nas-backup")
  end

  test "checks and state changes are newest first, with the listed fields" do
    travel_to 2.hours.ago do
      @splat.record(Uptime::Result.new(status: "up", latency_ms: 12))
    end
    @splat.record(Uptime::Result.new(status: "down", message: "HTTP 503"))

    history = Readout::History.new(@splat).to_h

    assert_equal %w[ down up ], history[:checks].map { |check| check[:status] }
    assert_equal %i[ status at message latency_ms value duration_ms ], history[:checks].first.keys
    assert_equal [ [ "up", "down" ], [ "pending", "up" ] ], history[:state_changes].map { |change| [ change[:from], change[:to] ] }
    assert_equal %i[ from to at message ], history[:state_changes].first.keys
    assert_equal ReadoutTest::MONITOR_FIELDS + %i[ interval_seconds timeout_seconds ], history[:monitor].keys
    assert_equal 1, history[:monitor][:down_in_24h]
  end

  test "how many, and how far back" do
    travel_to 3.hours.ago do
      @splat.record(Uptime::Result.new(status: "up"))
    end
    3.times { @splat.record(Uptime::Result.new(status: "up")) }

    assert_equal 2, Readout::History.new(@splat, checks: 2).checks.size
    assert_equal 3, Readout::History.new(@splat, hours: 1).checks.size
    assert_equal 0, Readout::History.new(@splat, hours: 1).state_changes.size
    assert_equal 4, Readout::History.new(@splat).checks.size
  end

  test "a push monitor's history carries its push readout in place of interval and timeout" do
    monitor = Readout::History.new(@push).to_h[:monitor]

    assert_equal ReadoutTest::MONITOR_FIELDS + %i[ push ], monitor.keys
    assert_equal({ every_seconds: 3600 }, monitor[:push][:expected])
  end

  test "an http monitor's value comes with its limits and forecast" do
    source = monitor_source({ "monitors.yml" => { "tuber" => { "http" => "http://tuber.local/status",
      "value" => { "json" => "percent_full", "label" => "Full", "unit" => "%", "down_above" => 80 } } } }, "queues")
    source.sync!
    tuber = source.monitors.sole
    tuber.record(Uptime::Result.new(status: "up", value: 21.5))

    monitor = Readout::History.new(tuber).to_h[:monitor]

    assert_equal ReadoutTest::MONITOR_FIELDS + %i[ interval_seconds timeout_seconds value ], monitor.keys
    assert_equal({ label: "Full", unit: "%", last: 21.5, shown: "21.5%", limits: { "down_above" => 80 }, forecast: nil }, monitor[:value])
  end

  test "a reader's history says which monitor's answer it reads, in place of interval and timeout" do
    source = monitor_source({ "monitors.yml" => { "tuber" => { "http" => "http://tuber.local/status" },
      "tuber-memory" => { "reads" => "tuber", "value" => { "json" => "memory_percent", "label" => "Memory", "unit" => "%" } } } }, "queues")
    source.sync!
    memory = source.monitors.find_by!(key: "tuber-memory")
    memory.record(Uptime::Result.new(status: "up", value: 72))

    monitor = Readout::History.new(memory).to_h[:monitor]

    assert_equal ReadoutTest::MONITOR_FIELDS + %i[ reads value ], monitor.keys
    assert_equal [ "reads", "tuber", "tuber" ], monitor.values_at(:kind, :target, :reads)
    assert_equal "72%", monitor[:value][:shown]
  end

  test "the chart's checks are the latest, oldest first" do
    travel_to 1.hour.ago do
      @splat.record(Uptime::Result.new(status: "up", latency_ms: 10))
    end
    @splat.record(Uptime::Result.new(status: "up", latency_ms: 20))

    assert_equal [ 10, 20 ], Readout::History.new(@splat).chart_checks.map(&:latency_ms)
  end
end
