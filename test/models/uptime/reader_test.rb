require "test_helper"

# A reader judges the answer another monitor's http check got (ADR 0052): one
# request to tuber's /status, and its memory and disk each a monitor of their
# own, with their own limits and alerts.
class Uptime::ReaderTest < ActiveJob::TestCase
  URL = "http://tuber.local:9100/status"
  # As booko-services watches each tuber: 503 and 500 are accepted, so that
  # an alert says which state it's in.
  TUBER = { "name" => "Tuber", "http" => URL, "expect_status" => "200, 500, 503", "expect_json" => { "state" => "primary" } }.freeze
  MEMORY = { "name" => "Tuber memory", "reads" => "tuber",
    "value" => { "json" => "memory_percent", "label" => "Memory", "unit" => "%", "warn_above" => 80, "down_above" => 95 } }.freeze
  DISK = { "name" => "Tuber disk", "reads" => "tuber", "value" => { "json" => "storage_percent", "label" => "Disk", "unit" => "%" } }.freeze

  setup do
    @source = monitor_source("monitors.yml" => { "tuber" => TUBER, "tuber-memory" => MEMORY, "tuber-disk" => DISK,
      "redis" => { "tcp" => "redis.local:6379" } })
    @source.sync!
    assert_empty @source.sync_error_list
    @tuber, @memory, @disk = %w[ tuber tuber-memory tuber-disk ].map { |key| @source.monitors.find_by!(key: key) }
  end

  test "a reader is the monitor it reads, and what it reads in the answer" do
    assert_equal [ "reads", "tuber", 1 ], [ @memory.kind, @memory.target, @memory.retries ]
    assert_equal MEMORY["value"], @memory.value_settings
    assert_nil @memory.next_check_at, "never due: it's recorded with its monitor's check"
    assert_equal @tuber, @memory.read_monitor
    assert_equal [ @memory, @disk ].sort_by(&:id), @tuber.readers.order(:id).to_a
  end

  test "one request, and each reader judges the answer" do
    status = stub_status(memory_percent: 72.0, storage_percent: 48.3)

    Uptime::CheckJob.perform_now(@tuber)

    assert_requested status, times: 1
    assert_equal "up", @tuber.reload.state
    assert_equal [ "up", 72.0 ], [ @memory.reload.state, @memory.last_value ]
    assert_equal [ "up", 48.3 ], [ @disk.reload.state, @disk.last_value ]
    assert_nil @memory.reload.next_check_at
  end

  test "a monitor with no body checks of its own still reads its answer for its readers" do
    write_monitor_files(@source.path, "monitors.yml" => { "tuber" => { "http" => URL }, "tuber-memory" => MEMORY })
    @source.sync!
    stub_status(memory_percent: 30)

    Uptime::CheckJob.perform_now(@tuber.reload)

    assert_equal [ "up", 30.0 ], [ @memory.reload.state, @memory.last_value ]
  end

  test "a reader is judged against its limits, and retried as a check is, before it alerts" do
    stub_status(memory_percent: 85)
    Uptime::CheckJob.perform_now(@tuber)
    assert_equal [ "warn", "Memory 85% (over 80%)" ], [ @memory.reload.state, @memory.last_message ]

    stub_status(memory_percent: 96)
    assert_no_difference(-> { Alert.count }) { Uptime::CheckJob.perform_now(@tuber) }
    assert_equal "warn", @memory.reload.state

    assert_difference(-> { Alert.count }, 1) { Uptime::CheckJob.perform_now(@tuber) }
    assert_equal [ "down", "Memory 96% (over 95%)" ], [ @memory.reload.state, @memory.last_message ]
    assert_equal "up", @tuber.reload.state
    alert = Alert.last
    assert_equal [ @memory, "Tuber memory is down" ], [ alert.monitor, alert.title ]
    assert_equal "Memory 96% (over 95%)\n#{URL}", alert.message, "says what it reads, not the key"
  end

  test "a reader can check a field as expect_json does" do
    write_monitor_files(@source.path, "monitors.yml" => { "tuber" => TUBER,
      "tuber-refusing" => { "reads" => "tuber", "retries" => 0, "expect_json" => { "refused_15m" => 0 } } })
    @source.sync!
    refusing = @source.monitors.find_by!(key: "tuber-refusing")
    stub_status(refused_15m: 3)

    Uptime::CheckJob.perform_now(@tuber)

    assert_equal "up", @tuber.reload.state
    assert_equal [ "down", "refused_15m is 3, expected 0" ], [ refusing.reload.state, refusing.last_message ]
  end

  test "when its monitor gets no answer, a reader is unknown, and only its monitor alerts" do
    stub_status(memory_percent: 72)
    Uptime::CheckJob.perform_now(@tuber)
    stub_request(:get, URL).to_raise(Errno::ECONNREFUSED)

    assert_difference(-> { Alert.count }, 1) { 2.times { Uptime::CheckJob.perform_now(@tuber) } }

    assert_equal "Tuber is down", Alert.last.title
    assert_equal "down", @tuber.reload.state
    assert_equal [ "unknown", "Can't read Tuber's answer: Connection refused" ], [ @memory.reload.state, @memory.last_message ]
    assert_equal 72.0, @memory.last_value, "the last value it read"
    assert_equal 0, @memory.consecutive_failures
  end

  test "while its monitor's answer is wrong, a reader is unknown, and keeps a value it can still read" do
    # Draining answers 503, which tuber's monitor accepts so that it can say why.
    stub_request(:get, URL).to_return(status: 503, body: { state: "draining", memory_percent: 40, storage_percent: 10 }.to_json)
    Uptime::CheckJob.perform_now(@tuber)

    assert_equal [ "unknown", "Can't read Tuber's answer: state is \"draining\", expected \"primary\"" ], [ @memory.reload.state, @memory.last_message ]
    assert_equal 40.0, @memory.checks.sole.value

    # Starting has no percentages yet.
    stub_request(:get, URL).to_return(status: 503, body: { state: "starting", step: "reading WAL", percent: 42 }.to_json)
    Uptime::CheckJob.perform_now(@tuber)

    assert_equal "unknown", @memory.reload.state
    assert_nil @memory.checks.order(:id).last.value
  end

  test "an outage a reader is in stays open while it's unknown, so it alerts once" do
    @memory.update!(retries: 0)
    stub_status(memory_percent: 99)
    Uptime::CheckJob.perform_now(@tuber)
    assert_equal "down", @memory.reload.state

    stub_request(:get, URL).to_timeout
    Uptime::CheckJob.perform_now(@tuber)
    assert_equal "unknown", @memory.reload.state

    stub_status(memory_percent: 99)
    assert_no_difference(-> { Alert.where(monitor: @memory).count }) { Uptime::CheckJob.perform_now(@tuber) }
    assert_equal "down", @memory.reload.state
  end

  test "while Pedant is offline, a reader is unknown too, and says why" do
    stub_request(:get, URL).to_timeout
    pedant_offline!

    Uptime::CheckJob.perform_now(@tuber)

    assert_equal [ "unknown", "unknown" ], [ @tuber.reload.state, @memory.reload.state ]
    assert_match(/\ACan't read Tuber's answer: Pedant is offline/, @memory.last_message)
  end

  test "a retired reader isn't recorded" do
    write_monitor_files(@source.path, "monitors.yml" => { "tuber" => TUBER, "tuber-memory" => MEMORY })
    @source.sync!
    assert @disk.reload.retired?
    stub_status(memory_percent: 30)

    Uptime::CheckJob.perform_now(@tuber)

    assert_empty @disk.checks
    assert_equal 1, @memory.checks.count
  end

  test "the scheduler never queues a reader" do
    Uptime::ScheduleChecksJob.perform_now

    assert_enqueued_jobs 2, only: Uptime::CheckJob
    [ @tuber, @source.monitors.find_by!(key: "redis") ].each { |due| assert_enqueued_with(job: Uptime::CheckJob, args: [ due ]) }
  end

  test "a reader may read a monitor in another of the repo's files" do
    write_monitor_files(@source.path, "monitors.yml" => { "tuber" => TUBER }, "tuber/monitors.yml" => { "tuber-memory" => MEMORY })
    @source.sync!

    assert_empty @source.sync_error_list
    assert_equal "tuber/monitors.yml", @memory.reload.defined_in
  end

  test "what a reader reads, and how, is checked" do
    assert_reader_error(/reads nothing-here, which isn't a monitor in this repo/, MEMORY.merge("reads" => "nothing-here"))
    assert_reader_error(/reads redis, a tcp monitor: only an http monitor's answer can be read/, MEMORY.merge("reads" => "redis"))
    assert_reader_error(/reads tuber-disk, a reads monitor/, MEMORY.merge("reads" => "tuber-disk"))
    assert_reader_error(/reads must be the key of an http monitor in this repo/, MEMORY.merge("reads" => "Not A Key"))
    assert_reader_error(/a reader needs value:, expect_json: or expect_body:/, MEMORY.except("value"))
    assert_reader_error(/unknown field for a reads monitor: interval/, MEMORY.merge("interval" => 60))
    assert_reader_error(/value needs json/, MEMORY.merge("value" => { "label" => "Memory" }))
    assert_reader_error(/expect_json should be a map/, MEMORY.merge("expect_json" => "primary"))
    assert_reader_error(/needs one of/, MEMORY.merge("http" => URL))
  end

  test "a reader reads only a monitor in its own repo" do
    other = monitor_source({ "monitors.yml" => { "other-memory" => MEMORY } }, "other")
    other.sync!

    assert_match(/other-memory: reads tuber, which isn't a monitor in this repo/, other.sync_error_list.join)
    assert_empty other.monitors
  end

  test "a reader keeps reading a monitor whose entry is broken, as that keeps its last definition" do
    write_monitor_files(@source.path, "monitors.yml" => { "tuber" => TUBER.merge("interval" => "often"), "tuber-memory" => MEMORY })
    @source.sync!

    assert_equal [ "monitors.yml: tuber: interval must be a whole number" ], @source.sync_error_list
    stub_status(memory_percent: 50)
    Uptime::CheckJob.perform_now(@tuber.reload)
    assert_equal 50.0, @memory.reload.last_value
  end

  test "a reader whose monitor is gone is an error, and keeps its last definition" do
    write_monitor_files(@source.path, "monitors.yml" => { "tuber-memory" => MEMORY })
    @source.sync!

    assert_match(/tuber-memory: reads tuber, which isn't a monitor in this repo/, @source.sync_error_list.join)
    assert @tuber.reload.retired?
    assert_not @memory.reload.retired?
  end

  private
    def stub_status(**fields)
      stub_request(:get, URL).to_return(status: 200, body: { state: "primary", memory_percent: 1, storage_percent: 1, refused_15m: 0, **fields }.to_json)
    end

    def assert_reader_error(pattern, settings)
      write_monitor_files(@source.path, "monitors.yml" => { "tuber" => TUBER, "tuber-disk" => DISK, "redis" => { "tcp" => "redis.local:6379" },
        "new-reader" => settings })
      @source.sync!

      assert_match pattern, @source.sync_error_list.join("\n")
      assert_nil @source.monitors.find_by(key: "new-reader"), "expected #{settings.inspect} to be refused"
    end
end
