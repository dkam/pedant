require "test_helper"

class HostReportTest < ActiveSupport::TestCase
  setup do
    _token, digest = push_token
    @source = monitor_source("monitors.yml" => { "misc01-fleet" => { "push" => digest, "interval" => "1m", "reports" => "misc01" } })
    @source.sync!
    @monitor = @source.monitors.sole
  end

  def receive(containers) = HostReport.receive!(@monitor, { "architecture" => "amd64", "containers" => containers })

  test "only the latest report is kept" do
    receive [ { "name" => "one" } ]
    receive [ { "name" => "two", "state" => "running" }, { "name" => "three", "state" => "exited" } ]

    report = HostReport.sole
    assert_equal "misc01", report.host
    assert_equal %w[ two three ], report.containers.map { |container| container["name"] }
    assert_equal "2 containers, 1 running", report.summary
  end

  test "a field Pedant doesn't know is never stored" do
    receive [ { "name" => "one", "environment" => [ "PASSWORD=hunter2" ], "command" => "--password hunter2" } ]

    assert_no_match(/hunter2/, HostReport.sole.containers.to_json)
  end

  test "a field that isn't what it should be is left out" do
    receive [ { "name" => "one", "image" => { "a" => 1 }, "created_at" => "yesterday", "digests" => [ "x@sha256:1", 5 ], "state" => "", "status" => "x" * 900 } ]

    container = HostReport.sole.containers.sole
    assert_equal %w[ digests name status ], container.keys.sort
    assert_equal [ "x@sha256:1" ], container["digests"]
    assert_equal HostReport::MAX_TEXT, container["status"].length
  end

  test "what isn't a report is refused, and the last one stays" do
    receive [ { "name" => "one" } ]

    [ nil, "text", [], {}, { "containers" => "one" }, { "containers" => [ "one" ] }, { "containers" => [ {} ] }, { "containers" => [ { "name" => "x" } ] * 1001 } ].each do |junk|
      assert_raises(HostReport::Invalid, junk.inspect.truncate(60)) { HostReport.receive!(@monitor, junk) }
    end
    assert_equal "one", HostReport.sole.containers.sole["name"]
  end
end
