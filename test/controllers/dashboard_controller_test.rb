require "test_helper"

# The front page (ADR 0045): what needs attention, then every stack.
class DashboardControllerTest < ActionDispatch::IntegrationTest
  setup do
    create_password_owner
    @source = git_source({
      ".doco-cd.hetz01.yml" => "name: spool\nworking_dir: hetz01/spool\n---\nname: trial\nworking_dir: hetz01/trial\n",
      "hetz01/spool/compose.yaml" => compose_file(web: "ghcr.io/dkam/spool:v0.11.5@sha256:#{"a" * 64}", tuber: "ghcr.io/tuberq/tuber:0.24.0"),
      "hetz01/trial/compose.yaml" => compose_file(web: "traefik/whoami:v1.12.0"),
      "hetz01/spool/monitors.yml" => monitors("spool" => "http://spool.local/up", "spool-jobs" => "http://spool.local/jobs"),
      "wss01/caddy/monitors.yml" => monitors("caddy" => "http://caddy.local/up"),
      "monitors.yml" => monitors("tbdb" => "http://tbdb.local/up", "gone" => "http://gone.local/up")
    }, "booko-services")
    @source.monitors.find_by!(key: "gone").update!(retired_at: Time.current)
    %w[ spool spool-jobs caddy ].each { |key| record(key, "up") }
    record("spool-jobs", "down", "HTTP 503")
    sign_in_with_password
  end

  test "each host lists its stacks, with their monitors inside" do
    get root_url

    assert_response :success
    assert_select "[data-host=hetz01] details[data-stack=spool] [data-monitor]", 2
    assert_select "[data-host=wss01] details[data-stack=caddy] [data-monitor=caddy] [data-state=up]"
    assert_select "[data-host=''] details[data-stack=booko-services] [data-monitor=tbdb] [data-state=pending]"
    assert_select "[data-monitor=gone]", 0
  end

  test "a monitor that's down is listed first, with the stack it's in" do
    get root_url

    assert_select "[data-attention] [data-monitor]", 1
    assert_select "[data-attention] [data-monitor=spool-jobs]", /HTTP 503/
    assert_select "[data-attention] [data-monitor=spool-jobs] [data-in-stack]", "hetz01 spool"
    assert_select "[data-attention] ~ [data-host]"
    assert_select "details[data-stack=spool][data-worst=down] summary [data-states]", "1 down · 1 up"
  end

  # ADR 0056.
  test "a host's own monitors come before its stacks, and a host with no stacks shows" do
    disk = { "http" => "http://disk.local/", "retries" => 0 }
    monitor_source({ "monitors.yml" => { "hetz01-disk" => disk.merge("host" => "hetz01"), "pg02-disk" => disk.merge("host" => "pg02") } }, "disks").tap(&:sync!)
      .monitors.find_by!(key: "pg02-disk").record(Uptime::Result.new(status: "down", message: "9.46 GB"))

    get root_url

    assert_select "[data-host=hetz01] details[data-host-itself=hetz01] [data-monitor=hetz01-disk]"
    assert_select "[data-host=hetz01] details[data-host-itself] ~ [data-stack=spool]"
    assert_select "[data-host=pg02] details[data-host-itself=pg02][data-worst=down] summary [data-states]", "1 down"
    assert_select "[data-host=pg02] [data-stack]", 0
    assert_select "[data-stack=disks]", 0
    assert_select "[data-attention] [data-monitor=pg02-disk] [data-in-stack]", "pg02"
  end

  test "with everything up, nothing needs attention" do
    record("spool-jobs", "up")

    get root_url

    assert_select "[data-attention]", 0
  end

  test "a stack doco-cd deploys shows the images git gives it, and shows even with no monitors" do
    get root_url

    assert_select "[data-stack=spool] [data-images]", "tuber 0.24.0, spool v0.11.5"
    assert_select "[data-stack=spool] [data-images] [title*=?]", "ghcr.io/dkam/spool:v0.11.5@sha256:"
    assert_select "div[data-stack=trial] [data-states]", "no monitors"
    assert_select "details[data-stack=trial]", 0
  end

  test "every stack's line has an id of its own, for a refresh to match it by" do
    monitor_source({ "hetz01/spool/monitors.yml" => { "other" => { "http" => "http://other.local/up" } } }, "another").sync!

    get root_url

    ids = css_select("[data-stack]").map { |line| line["id"] }
    assert_equal 5, ids.size
    assert_equal ids.uniq, ids
  end

  private
    def monitors(urls)
      { "monitors" => urls.transform_values { |url| { "http" => url, "retries" => 0 } } }.to_yaml
    end

    def record(key, status, message = nil)
      @source.monitors.find_by!(key: key).record(Uptime::Result.new(status: status, message: message))
    end
end
