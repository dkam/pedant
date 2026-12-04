require "test_helper"

# What the public sees of a status page (ADR 0040): lines and a headline, and
# nothing about the monitors behind them.
class Readout::StatusPageTest < ActiveSupport::TestCase
  setup do
    @now = Time.utc(2026, 12, 4, 12)
    @source = monitor_source({ "monitors.yml" => {
      "monitors" => {
        "booko-au" => { "name" => "Booko Australia", "http" => "https://booko.com.au/up/db" },
        "booko-redis" => { "http" => "https://booko.com.au/up/redis" },
        "newsletter" => { "http" => "https://newsletter.booko.info/" }
      },
      "status_pages" => {
        "booko" => { "title" => "Booko", "host" => "status.booko.info",
                     "lines" => { "Booko" => %w[ booko-au booko-redis ], "Newsletter" => [ "newsletter" ] } }
      }
    }.to_yaml }, "booko")
    @source.sync!
    @page = @source.status_pages.sole
    @monitors = @source.monitors.index_by(&:key)
  end

  test "the headline says everything is working only when every line is up" do
    states "booko-au" => "up", "booko-redis" => "warn", "newsletter" => "up"
    assert_equal [ "up", "Everything is working" ], headline
  end

  test "the headline names the lines that are down" do
    states "booko-au" => "up", "booko-redis" => "down", "newsletter" => "up"
    assert_equal [ "down", "Booko is down" ], headline

    states "newsletter" => "down"
    assert_equal [ "down", "Booko and Newsletter are down" ], headline
  end

  test "Pedant's own trouble reads as no data, never as an outage" do
    states "booko-au" => "unknown", "booko-redis" => "unknown", "newsletter" => "pending"
    assert_equal [ "no_data", "No current data" ], headline

    states "booko-au" => "up", "booko-redis" => "unknown"
    assert_equal [ "no_data", "No current data for Newsletter" ], headline
  end

  test "it lists its fields, and nothing about the monitors behind a line" do
    states "booko-au" => "down", "booko-redis" => "up", "newsletter" => "up"
    @monitors["booko-au"].update!(last_message: "Failed to open TCP connection to pg01:6432", last_latency_ms: 812)

    readout = Readout::StatusPage.new(@page, now: @now).to_h

    assert_equal %i[ title headline state lines updated_at ], readout.keys
    assert_equal %i[ name state since uptime ], readout[:lines].first.keys
    assert_equal %i[ day week quarter ], readout[:lines].first[:uptime].keys
    assert_equal [ "Booko", "down" ], readout[:lines].first.values_at(:name, :state)
    json = readout.to_json
    [ "booko-au", "Booko Australia", "booko.com.au", "pg01", "812", "status.booko.info" ].each { |secret| assert_not_includes json, secret }
  end

  private
    def states(states) = states.each { |key, state| @monitors.fetch(key).update!(state: state) }

    def headline
      readout = Readout::StatusPage.new(@page.reload, now: @now)
      [ readout.state, readout.headline ]
    end
end
