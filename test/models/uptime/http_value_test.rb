require "test_helper"

# A value an http monitor reads from its answer (ADR 0047): its settings in
# monitors.yml, and how it's judged.
class Uptime::HttpValueTest < ActiveSupport::TestCase
  URL = "http://tuber.local:9100/status"
  VALUE = { "json" => "percent_full", "label" => "Full", "unit" => "%" }.freeze

  test "an http monitor's value says where in the answer it is" do
    monitor = sync("value" => VALUE.merge("down_above" => 80, "forecast" => { "reaches" => 100, "down_within" => "2d" }))

    assert_equal VALUE.merge("down_above" => 80, "forecast" => { "reaches" => 100, "down_within" => 172_800 }), monitor.value_settings
  end

  test "its settings are checked, as a push's are" do
    assert_error(/value needs json/, "value" => VALUE.except("json"))
    assert_error(/value needs json/, "value" => VALUE.merge("json" => "a..b"))
    assert_error(/value needs json/, "value" => VALUE.merge("json" => 5))
    assert_error(/value.*colour/, "value" => VALUE.merge("colour" => "red"))
    assert_error(/down_above.*number/, "value" => VALUE.merge("down_above" => "lots"))
    assert_error(/forecast needs reaches/, "value" => VALUE.merge("forecast" => { "down_within" => "3d" }))
    assert_error(/value.*map/, "value" => "percent_full")
  end

  test "json is an http value's setting, not a push's" do
    _token, digest = push_token
    source = monitor_source("monitors.yml" => { "job" => { "push" => digest, "interval" => 3600, "value" => { "json" => "full" } } })
    source.sync!

    assert_match(/value has an unknown setting json/, source.sync_error_list.join)
  end

  test "it's judged against the limits" do
    monitor = sync("value" => VALUE.merge("warn_above" => 50, "down_above" => 80))

    assert_equal [ "up", nil, 12.5 ], check(monitor, 12.5)
    assert_equal [ "warn", "Full 62.4% (over 50%)", 62.4 ], check(monitor, 62.4)
    assert_equal [ "down", "Full 81% (over 80%)", 81 ], check(monitor, 81)
  end

  test "it's judged against its forecast" do
    monitor = sync("value" => VALUE.merge("forecast" => { "reaches" => 100, "down_within" => "12h", "warn_within" => "3d" }))
    # 2% an hour for a day: 50% now.
    fill(monitor, 24) { |hours_ago| 50 - hours_ago * 2 }

    assert_equal [ "warn", "Full 50%, reaches 100% in about 1 day", 50 ], check(monitor, 50)
  end

  test "a value with nothing to judge it by is up, and kept" do
    monitor = sync("value" => VALUE)
    monitor.record(answering(monitor, 99))

    assert_equal [ "up", 99.0 ], [ monitor.state, monitor.last_value ]
    assert_equal 99.0, monitor.checks.sole.value
  end

  test "what the answer should say comes before its value" do
    monitor = sync("expect_json" => { "refused" => 0 }, "value" => VALUE.merge("down_above" => 80))

    assert_equal [ "down", "refused is 3, expected 0", 90 ], check(monitor, 90, refused: 3)
  end

  # A limit passed once is a failed check like any other, so one odd reading
  # doesn't alert.
  test "a value past its down limit is down once the retries are spent" do
    monitor = sync("retries" => 1, "value" => VALUE.merge("down_above" => 80))
    monitor.record(answering(monitor, 10))

    monitor.record(answering(monitor, 90))
    assert_equal "up", monitor.state
    monitor.record(answering(monitor, 91))
    assert_equal "down", monitor.state
    assert_equal "Full 91% (over 80%)", monitor.last_message
  end

  private
    def sync(settings)
      source = monitor_source("monitors.yml" => { "tuber" => { "http" => URL }.merge(settings) })
      source.sync!
      assert_empty source.sync_error_list
      source.monitors.sole
    end

    def assert_error(pattern, settings)
      source = monitor_source("monitors.yml" => { "tuber" => { "http" => URL }.merge(settings) })
      source.sync!
      assert_empty source.monitors, "expected #{settings.inspect} to be refused"
      assert_match pattern, source.sync_error_list.join
    end

    def answering(monitor, percent, **others)
      stub_request(:get, URL).to_return(status: 200, body: { state: "primary", percent_full: percent, **others }.to_json)
      monitor.check
    end

    def check(...)
      result = answering(...)
      [ result.status, result.message, result.value ]
    end

    # A check every 5 minutes for so many hours, ending now.
    def fill(monitor, hours)
      (hours * 12).downto(1) do |step|
        hours_ago = step / 12.0
        monitor.checks.create!(status: "up", value: yield(hours_ago), checked_at: hours_ago.hours.ago)
      end
    end
end
