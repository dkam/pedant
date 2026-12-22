require "test_helper"

# The tools, called directly. They hold no logic of their own, so this checks
# that each hands its arguments to its readout, and turns a caller's mistake
# into a tool error they can read. A direct call skips the schema validation
# the transport does (test/integration/mcp_endpoint_test.rb), so the tools'
# own guards are tested here.
class PedantMcpTest < ActiveSupport::TestCase
  OLD_DIGEST = "sha256:#{"a" * 64}"

  setup do
    _token, digest = push_token
    @source = monitor_source("monitors.yml" => {
      "splat" => { "name" => "Splat", "http" => "http://splat.local:3030/up", "retries" => 0 },
      "nas-backup" => { "push" => digest, "interval" => "1h" }
    })
    @source.sync!
    @splat = @source.monitors.find_by!(key: "splat")
    @push = @source.monitors.find_by!(key: "nas-backup")
    @splat.record(Uptime::Result.new(status: "down", message: "HTTP 503"))
  end

  test "every tool is read-only" do
    PedantMcp.server.tools.each_value do |tool|
      annotations = tool.annotations_value.to_h
      assert_equal true, annotations[:readOnlyHint], tool.name_value
      assert_equal false, annotations[:destructiveHint], tool.name_value
    end
  end

  test "list_monitors is the monitor readout" do
    json = call(PedantMcp::ListMonitors, state: "down")

    assert_equal JSON.parse(Readout::Monitors.new(state: "down").to_h.to_json), json
  end

  test "list_sources is the sources readout" do
    json = call(PedantMcp::ListSources)

    assert_equal JSON.parse(Readout::Sources.new.to_h.to_json), json
    assert_equal [ "koti" ], json["sources"].map { |source| source["name"] }
  end

  test "list_stacks is the deployments readout, for every host or the one named" do
    git_source(".doco-cd.misc01.yml" => "name: app\nworking_dir: app\n", "app/compose.yaml" => compose_file(web: "ghcr.io/dkam/app:v2"))
    host_reports "misc01", [ container("app", "web", "ghcr.io/dkam/app:v2") ]

    assert_equal JSON.parse(Readout::Deployments.new.to_h.to_json), call(PedantMcp::ListStacks)
    json = call(PedantMcp::ListStacks, host: "misc01")
    assert_equal [ "misc01" ], json["hosts"].map { |host| host["name"] }
    assert_equal "running", json.dig("hosts", 0, "stacks", 0, "services", 0, "status")
  end

  test "list_stacks names the hosts there are, for one there isn't" do
    host_reports "misc01", []
    response = PedantMcp::ListStacks.call(host: "nope")

    assert response.error?
    assert_match(/"nope".*Hosts: misc01/, response.content.first[:text])
  end

  test "list_updates is the updates readout, for every host or the one named" do
    git_source(".doco-cd.misc01.yml" => "name: app\nworking_dir: app\n", "app/compose.yaml" => compose_file(web: "ghcr.io/dkam/app:v2"))
    host_reports "misc01", [ container("app", "web", "ghcr.io/dkam/app:v2", digests: [ "ghcr.io/dkam/app@sha256:#{"a" * 64}" ]) ]

    assert_equal JSON.parse(Readout::Updates.new.to_h.to_json), call(PedantMcp::ListUpdates)
    json = call(PedantMcp::ListUpdates, host: "misc01")
    assert_equal [ [ "ghcr.io/dkam/app:v2", "Not checked yet" ] ], json["updates"].map { |image| image.values_at("image", "unknown") }
    assert_equal [ [ "misc01", "app", "web" ] ], json.dig("updates", 0, "runs").map { |place| place.values_at("host", "stack", "service") }

    response = PedantMcp::ListUpdates.call(host: "nope")
    assert response.error?
    assert_match(/"nope".*Hosts: misc01/, response.content.first[:text])
  end

  test "the instructions say first that a newer Pedant is out, and nothing when it's current or can't tell" do
    tag = pedant_answered("v0.21.0", digest: OLD_DIGEST, newest_tag: "v0.22.0")
    pedant_runs "ghcr.io/dkam/pedant:v0.21.0", OLD_DIGEST

    with_revision do
      first = "This Pedant is out of date: it runs as ghcr.io/dkam/pedant:v0.21.0 on grab01, and v0.22.0 is out.\n\nPedant watches"
      assert_equal first, PedantMcp.server.instructions.first(first.size)

      tag.update!(newest_major_tag: "v1.0.0")
      assert_match "and v0.22.0 is out, and so is v1.0.0, a later major version.", PedantMcp.server.instructions

      tag.update!(newest_tag: "v0.21.0")
      assert_match "on grab01, and v1.0.0, a later major version, is out.", PedantMcp.server.instructions

      tag.update!(newest_major_tag: nil, digest: "sha256:#{"b" * 64}")
      assert_match "on grab01, and its tag now points to a newer build than grab01 pulled.", PedantMcp.server.instructions

      tag.update!(digest: OLD_DIGEST)
      assert_equal PedantMcp::INSTRUCTIONS, PedantMcp.server.instructions, "current"
    end
    assert_equal PedantMcp::INSTRUCTIONS, PedantMcp.server.instructions, "can't tell, which about says"
  end

  test "a failure finding Pedant itself is reported, and the server answers as ever" do
    Readout::Updates.define_singleton_method(:new) { |*| raise "boom" }

    instructions = nil
    assert_error_reported(RuntimeError) { instructions = PedantMcp.server.instructions }

    assert_equal PedantMcp::INSTRUCTIONS, instructions
  ensure
    Readout::Updates.singleton_class.remove_method(:new)
  end

  test "about is the about readout" do
    json = call(PedantMcp::About)

    assert_equal Pedant::VERSION, json.dig("pedant", "version")
    assert_equal JSON.parse(Readout::About.new.to_h.to_json).keys, json.keys
  end

  test "monitor_history is the history readout" do
    json = call(PedantMcp::MonitorHistory, monitor: "splat", checks: "1", state_changes: 1, hours: "24")

    assert_equal "splat", json.dig("monitor", "key")
    assert_equal 1, json["checks"].size
    assert_equal 1, json["state_changes"].size
  end

  test "counts out of range are kept in range" do
    json = call(PedantMcp::MonitorHistory, monitor: "splat", checks: "100000")

    assert_equal 1, json["checks"].size
  end

  test "a count that isn't a whole number is a tool error" do
    response = PedantMcp::MonitorHistory.call(monitor: "splat", checks: "lots")

    assert response.error?
    assert_match "lots", response.content.first[:text]
  end

  test "push_monitors lists push monitors only, or the one named" do
    assert_equal [ "nas-backup" ], call(PedantMcp::PushMonitors)["monitors"].map { |monitor| monitor["key"] }
    assert_equal [ "nas-backup" ], call(PedantMcp::PushMonitors, monitor: @push.id.to_s)["monitors"].map { |monitor| monitor["key"] }
    assert_equal [], call(PedantMcp::PushMonitors, state: "down")["monitors"]
  end

  test "push_monitors refuses a monitor that isn't a push monitor" do
    response = PedantMcp::PushMonitors.call(monitor: "splat")

    assert response.error?
    assert_match "http monitor, not a push monitor", response.content.first[:text]
  end

  test "recent_alerts filters by monitor and kind" do
    json = call(PedantMcp::RecentAlerts, monitor: "splat", kind: "down", limit: "5", hours: "1")

    assert_equal [ "Splat is down" ], json["alerts"].map { |alert| alert["title"] }
  end

  test "a monitor that doesn't exist is a tool error" do
    [ PedantMcp::MonitorHistory, PedantMcp::PushMonitors, PedantMcp::RecentAlerts ].each do |tool|
      response = tool.call(monitor: "nope")

      assert response.error?, tool.name_value
      assert_match "nope", response.content.first[:text]
    end
  end

  test "an unexpected failure is logged, without the caller's mistakes" do
    log = StringIO.new
    previous = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(log)

    PedantMcp.report_exception(MCP::Server::RequestHandlerError.new("Tool not found: x", {}, error_type: :invalid_params))
    assert_empty log.string

    PedantMcp.report_exception(MCP::Server::RequestHandlerError.new("Internal error", {}, original_error: RuntimeError.new("boom")))
    assert_match "RuntimeError: boom", log.string
  ensure
    Rails.logger = previous
  end

  private
    def call(tool, **arguments)
      response = tool.call(**arguments)
      assert_not response.error?, response.content.first[:text]
      JSON.parse(response.content.first[:text])
    end
end
