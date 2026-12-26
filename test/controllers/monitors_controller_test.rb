require "test_helper"

class MonitorsControllerTest < ActionDispatch::IntegrationTest
  setup do
    create_password_owner
    @source = monitor_source("monitors.yml" => {
      "splat" => { "name" => "Splat", "http" => "http://splat.local:3030/up", "retries" => 0 },
      "kith" => { "name" => "Kith", "http" => "http://splat.local:3040/up" },
      "gone" => { "name" => "Gone", "http" => "http://splat.local:3050/up" }
    })
    @source.sync!
    @splat = @source.monitors.find_by!(key: "splat")
    @splat.record(Uptime::Result.new(status: "down", message: "HTTP 503"))
    @source.monitors.find_by!(key: "gone").update!(retired_at: Time.current)
  end

  test "the dashboard needs a login" do
    get root_url

    assert_redirected_to login_url
  end

  test "a source's sync errors show on the dashboard" do
    write_monitor_files(@source.path, "monitors.yml" => "nope: [")
    @source.sync!
    sign_in_with_password

    get root_url

    assert_select ".alert", /monitors.yml/
  end

  test "with no sources yet, the dashboard says where to add one" do
    AlertDelivery.delete_all
    Alert.delete_all
    Uptime::Check.delete_all
    Uptime::StateChange.delete_all
    Uptime::Monitor.delete_all
    Source.delete_all
    sign_in_with_password

    get root_url

    assert_select "a[href=?]", settings_path
  end

  test "a monitor's page shows its recent checks and state changes" do
    sign_in_with_password

    get monitor_url(@splat)

    assert_response :success
    assert_select "h1", /Splat/
    assert_select "[data-check]", 1
    assert_select "[data-state-change]", 1
    assert_includes response.body, "monitors.yml"
  end

  test "a monitor's page shows the version its stack runs, and where that isn't what git says" do
    source = git_source({
      ".doco-cd.hetz01.yml" => "name: spool\nworking_dir: hetz01/spool\n",
      "hetz01/spool/compose.yaml" => compose_file(web: "ghcr.io/dkam/spool:v0.11.7", worker: "ghcr.io/dkam/spool:v0.11.7", caddy: "caddy:2-alpine"),
      "hetz01/spool/monitors.yml" => { "monitors" => { "spool" => { "http" => "http://spool.local/up" } } }.to_yaml
    })
    host_reports "hetz01", [
      container("spool", "web", "ghcr.io/dkam/spool:v0.11.5", version: "0.11.5"), container("spool", "worker", "ghcr.io/dkam/spool:v0.11.5", version: "0.11.5"),
      container("spool", "caddy", "caddy:2-alpine", version: "v2.11.4")
    ]
    sign_in_with_password
    old = "sha256:#{"a" * 64}"
    HostReport.sole.then { |report| report.update!(containers: report.containers.map { |fields| fields.merge("digests" => [ "x@#{old}" ]) }) }
    ImageTag.create!(repository: "ghcr.io/dkam/spool", tag: "v0.11.5", digest: old, newest_tag: "v0.13.0", checked_at: Time.current, attempted_at: Time.current)

    get monitor_url(source.monitors.find_by!(key: "spool"))

    assert_select "[data-image='ghcr.io/dkam/spool'] [data-update]", "v0.13.0 is out"

    assert_select "dl [data-stack=spool]", 1
    assert_select "[data-stack=spool] a[href=?]", "/stacks#hetz01-spool", "spool on hetz01"
    assert_select "[data-image='ghcr.io/dkam/spool'][data-status=differs]", 1 do
      assert_select "[data-version]", "v0.11.5"
      assert_select "p", "Well, actually, hetz01 is running spool v0.11.5, and git says spool v0.11.7."
    end
    assert_select "[data-image='docker.io/library/caddy'][data-status=running]", /2-alpine\s+labelled v2.11.4\s+caddy/

    get stacks_url
    assert_select "tr#hetz01-spool"
  end

  test "a monitor that's in no stack shows none, and an error reading the deploy files leaves its page up" do
    sign_in_with_password

    get monitor_url(@splat)
    assert_response :success
    assert_select "[data-stack]", 0

    original = Deployments::Desired.instance_method(:hosts)
    Deployments::Desired.define_method(:hosts) { raise "can't read the deploy files" }
    assert_error_reported(RuntimeError) { get monitor_url(@splat) }
    assert_response :success
    assert_select "h1", /Splat/
  ensure
    Deployments::Desired.define_method(:hosts, original) if original
  end

  # ADR 0056.
  test "a monitor about a host names it, and not the stack its file is in" do
    disk = { "http" => "http://disk.local/", "host" => "hetz01" }
    source = git_source({
      ".doco-cd.hetz01.yml" => "name: host-reporter\nworking_dir: host-reporter\n",
      "host-reporter/compose.yaml" => compose_file(reporter: "alpine:3.22"),
      "host-reporter/monitors.yml" => { "monitors" => { "disk" => disk, "reporter" => disk.except("host") } }.to_yaml
    })
    sign_in_with_password

    get monitor_url(source.monitors.find_by!(key: "disk"))
    assert_select "dl [data-about-host] dd", "hetz01"
    assert_select "[data-stack]", 0

    get monitor_url(source.monitors.find_by!(key: "reporter"))
    assert_select "dl [data-about-host]", 0
    assert_select "dl [data-stack=host-reporter]", 1
  end

  test "a push monitor shows when it last pushed and how to push, never a token" do
    token, digest = push_token
    monitor = monitor_source({ "monitors.yml" => { "nas-backup" => { "name" => "NAS backup", "push" => digest, "interval" => 86_400 } } }, "other").tap(&:sync!).monitors.sole
    monitor.record_push(Uptime::Result.new(status: "up"))
    sign_in_with_password

    get root_url
    assert_select "[data-monitor=nas-backup]", /Push, expected every 1 day \(last less than a minute ago\)/

    get monitor_url(monitor)
    assert_includes response.body, "/api/push/&lt;token&gt;"
    assert_not_includes response.body, token
    assert_select "[data-push-sources]", /only from the tailnet/
  end

  test "a push monitor's page says which addresses it takes pushes from (ADR 0027)" do
    _token, digest = push_token
    monitor = monitor_source({ "monitors.yml" => { "backups" => { "push" => digest, "interval" => "8d", "from" => [ "tailnet", "203.0.113.5" ] } } }, "other").tap(&:sync!).monitors.sole
    sign_in_with_password

    get monitor_url(monitor)

    assert_select "[data-push-sources]", /only from the tailnet or 203\.0\.113\.5/
  end

  test "a monitor's page graphs its values in their own unit, its run times, or its latency" do
    _token, digest = push_token
    disk = monitor_source({ "monitors.yml" => {
      "disk" => { "push" => digest, "interval" => 3600, "value" => { "label" => "Disk used", "unit" => "%" } }
    } }, "other").tap(&:sync!).monitors.sole
    [ 40, 55, 61 ].each { |value| disk.record_push(Uptime::Result.new(status: "up", value: value, duration_ms: value * 1000)) }
    [ 12, 30 ].each { |ms| @splat.record(Uptime::Result.new(status: "up", latency_ms: ms)) }
    sign_in_with_password

    get monitor_url(disk)
    assert_select "[data-chart=value]", /Disk used \(%\)/
    assert_select "[data-chart=value] svg polyline"
    assert_select "[data-chart=value]", /61/
    assert_select "[data-chart=duration]", /Run time/

    get monitor_url(@splat)
    assert_select "[data-chart=latency]", /Latency \(ms\)/
    assert_select "[data-chart=value]", 0
  end

  test "an http monitor's value is charted beside its latency, with its forecast" do
    source = monitor_source({ "monitors.yml" => { "tuber" => { "http" => "http://tuber.local/status",
      "value" => { "json" => "percent_full", "label" => "Full", "unit" => "%", "down_above" => 80, "forecast" => { "reaches" => 100, "down_within" => "2d" } } } } }, "queues")
    source.sync!
    monitor = source.monitors.sole
    [ 20, 21.5 ].each { |percent| monitor.record(Uptime::Result.new(status: "up", value: percent, latency_ms: 12)) }

    sign_in_with_password

    get monitor_url(monitor)

    assert_select "[data-chart=value]", /Full \(%\)/
    assert_select "[data-chart=value]", /21\.5%/
    assert_select "[data-chart=latency]", /Latency \(ms\)/
    assert_select "[data-forecast]", /No sign of reaching 100%/
  end

  test "a reader's page links to the monitor it reads, and charts its value, with no latency of its own" do
    source = monitor_source({ "monitors.yml" => {
      "tuber" => { "name" => "Tuber", "http" => "http://tuber.local/status" },
      "tuber-memory" => { "name" => "Tuber memory", "reads" => "tuber", "value" => { "json" => "memory_percent", "label" => "Memory", "unit" => "%" } }
    } }, "queues")
    source.sync!
    tuber, memory = source.monitors.find_by!(key: "tuber"), source.monitors.find_by!(key: "tuber-memory")
    memory.record(Uptime::Result.new(status: "up", value: 72))

    sign_in_with_password

    get monitor_url(memory)
    assert_select "[data-reads] a[href=?]", monitor_path(tuber), text: "Tuber"
    assert_select "[data-reads]", %r{tuber\.local/status}
    assert_select "dd", /with each check of Tuber, every 60s, 1 retry/
    assert_select "[data-chart=value]", /Memory \(%\)/
    assert_select "[data-chart=latency]", 0

    get root_url
    assert_select "[data-monitor=tuber-memory]", /Reads tuber's answer/
  end

  test "a value with a forecast shows when it reaches its level, or that it isn't heading there" do
    _token, digest = push_token
    disk = monitor_source({ "monitors.yml" => {
      "disk" => { "push" => digest, "interval" => 300, "value" => { "label" => "Free on /", "unit" => "GB", "forecast" => { "reaches" => 0, "warn_within" => "14d" } } }
    } }, "other").tap(&:sync!).monitors.sole
    disk.record_push(Uptime::Result.new(status: "up", value: 40))
    sign_in_with_password

    get monitor_url(disk)
    assert_select "[data-forecast]", /No sign of reaching 0 GB/

    now = Time.current
    (24 * 12).downto(1) { |step| disk.checks.create!(status: "up", value: 40 + step * 5 / 60, checked_at: now - (step * 5).minutes) }
    get monitor_url(disk)
    assert_select "[data-forecast]", /Reaches 0 GB in about 2 days/

    get monitor_url(@splat)
    assert_select "[data-forecast]", 0
  end
end
