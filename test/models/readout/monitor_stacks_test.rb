require "test_helper"

# The stack a monitor is in, and what it runs (ADR 0050).
class Readout::MonitorStacksTest < ActiveSupport::TestCase
  SPOOL = "ghcr.io/dkam/spool:v0.11.7"
  TUBER = "ghcr.io/tuberq/tuber:0.29.0"

  setup do
    @source = git_source(
      ".doco-cd.hetz01.yml" => "name: spool\nworking_dir: hetz01/spool\n",
      "hetz01/spool/compose.yaml" => compose_file(tuber: TUBER, web: SPOOL, worker: SPOOL),
      "hetz01/spool/monitors.yml" => monitors_file("spool"),
      "hetz01/spool/jobs/monitors.yml" => monitors_file("spool-jobs"),
      "hetz01/gitea/monitors.yml" => monitors_file("gitea"),
      "monitors.yml" => monitors_file("top")
    )
  end

  test "each image is at the version that runs, with the services that run it together" do
    host_reports "hetz01", [ container("spool", "web", SPOOL), container("spool", "worker", SPOOL), container("spool", "tuber", TUBER), container("other", "web", "ghcr.io/dkam/other:v1") ]

    assert_equal [ [ "hetz01", "spool" ] ], stacks("spool").map { |stack| [ stack.host, stack.name ] }
    assert_equal [ "spool v0.11.7 web, worker: running", "tuber 0.29.0 tuber: running" ], lines("spool")
  end

  test "an image git has moved on from is at the version that still runs" do
    old = "ghcr.io/dkam/spool:v0.11.5"
    host_reports "hetz01", [ container("spool", "web", SPOOL), container("spool", "worker", old), container("spool", "tuber", TUBER) ]

    assert_equal [ "spool v0.11.5 worker: differs", "spool v0.11.7 web: running", "tuber 0.29.0 tuber: running" ], lines("spool")
  end

  test "with nothing to say what runs, it's the version git names, and says so" do
    assert_equal [ "spool v0.11.7 web, worker: unreported", "tuber 0.29.0 tuber: unreported" ], lines("spool")

    host_reports "hetz01", [ container("spool", "web", "ghcr.io/dkam/spool:v0.11.5") ], at: 1.hour.ago
    assert_equal [ "spool v0.11.7 web, worker: unknown", "tuber 0.29.0 tuber: unknown" ], lines("spool")
  end

  test "a monitor in a folder under a stack's is in the stack" do
    assert_equal [ "spool" ], stacks("spool-jobs").map(&:name)
  end

  test "a monitor in a folder doco-cd doesn't deploy has no stack to show" do
    host_reports "hetz01", [ container("gitea", "gitea", "gitea/gitea:28.4.0", deployment: nil) ]

    assert_empty stacks("gitea")
    assert_empty stacks("top")
  end

  test "a folder deployed to several hosts has a stack on each" do
    source = git_source({
      ".doco-cd.misc01.yml" => "name: proxy\nworking_dir: proxy\n", ".doco-cd.hetz01.yml" => "name: proxy\nworking_dir: proxy\n",
      "proxy/compose.yaml" => compose_file(proxy: "example/proxy:2"), "proxy/monitors.yml" => monitors_file("proxy")
    }, "other")
    host_reports "misc01", [ container("proxy", "proxy", "example/proxy:1") ]

    assert_equal({ "hetz01" => [ :unreported ], "misc01" => [ :differs ] },
      stacks("proxy", source).to_h { |stack| [ stack.host, stack.uses.map { |use| use.service.status } ] })
  end

  private
    def monitors_file(key) = { "monitors" => { key => { "http" => "http://#{key}.local/up" } } }.to_yaml
    def stacks(key, source = @source) = Readout::MonitorStacks.new(source.monitors.find_by!(key: key)).stacks

    # "spool v0.11.7 web, worker: running"
    def lines(key)
      stacks(key).sole.uses.map { |use| "#{File.basename(use.repository)} #{use.version} #{use.service.name}: #{use.service.status}" }
    end
end
