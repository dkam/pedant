require "test_helper"

# What git says beside what runs (dkam/pedant#16, ADR 0046).
class Readout::DeploymentsTest < ActiveSupport::TestCase
  APP = "ghcr.io/dkam/app:v2"

  setup do
    git_source(
      ".doco-cd.misc01.yml" => "name: app\nworking_dir: app\n",
      "app/compose.yaml" => compose_file(web: APP, db: "postgres:18")
    )
  end

  def host(name = "misc01") = Readout::Deployments.new.hosts.find { |host| host.name == name }
  def stack = host.stacks.sole
  def statuses = stack.services.to_h { |service| [ service.name, service.status ] }

  test "a service that runs the image git names is running" do
    host_reports "misc01", [ container("app", "web", APP), container("app", "db", "docker.io/library/postgres:18") ]

    assert_equal({ "db" => :running, "web" => :running }, statuses)
    assert_not stack.by_hand
  end

  test "another image differs, and no container is missing" do
    host_reports "misc01", [ container("app", "web", "ghcr.io/dkam/app:v1") ]

    assert_equal({ "db" => :missing, "web" => :differs }, statuses)
  end

  test "a service differs if any of its containers does" do
    host_reports "misc01", [ container("app", "web", APP), container("app", "web", "ghcr.io/dkam/app:v1", name: "app-web-2"), container("app", "db", "postgres:18") ]

    assert_equal :differs, statuses["web"]
  end

  test "a container that isn't running is stopped, whatever its image" do
    host_reports "misc01", [ container("app", "web", APP, state: "restarting"), container("app", "db", "postgres:18", state: "exited") ]

    assert_equal({ "db" => :stopped, "web" => :stopped }, statuses)
  end

  test "a host that has gone quiet is unknown, never drifted" do
    host_reports "misc01", [ container("app", "web", "ghcr.io/dkam/app:v1"), container("other", "x", "x") ], at: 1.hour.ago

    assert_equal({ "db" => :unknown, "web" => :unknown }, statuses)
    assert_empty host.undeclared
    assert_not host.reporting?
  end

  test "a host nothing reports on says nothing about what runs" do
    assert_equal({ "db" => :unreported, "web" => :unreported }, statuses)
    assert_nil host.running
  end

  test "an image git gives only in part can't be compared" do
    git_source({ ".doco-cd.hetz01.yml" => "name: tagged\nworking_dir: .\n", "compose.yaml" => compose_file(web: "ghcr.io/dkam/app:${TAG}") }, "other")
    host_reports "hetz01", [ container("tagged", "web", "ghcr.io/dkam/app:v1") ]

    assert_equal [ :uncertain ], host("hetz01").stacks.sole.services.map(&:status)
  end

  test "a container in a stack's project that its compose file doesn't name is said to be" do
    host_reports "misc01", [ container("app", "web", APP), container("app", "db", "postgres:18"), container("app", "old-worker", "ghcr.io/dkam/app:v1") ]

    assert_equal :undeclared, statuses["old-worker"]
    assert_empty host.undeclared
  end

  test "a stack that runs without doco-cd's labels was started by hand" do
    host_reports "misc01", [ container("app", "web", APP, deployment: nil), container("app", "db", "postgres:18") ]
    assert_not stack.by_hand, "doco-cd started some of it"

    host_reports "misc01", [ container("app", "web", APP, deployment: nil), container("app", "db", "postgres:18", deployment: nil) ]
    assert stack.by_hand

    host_reports "misc01", []
    assert_not stack.by_hand, "none of it runs"
  end

  test "what no stack accounts for is undeclared, by project" do
    host_reports "misc01", [ container("app", "web", APP), container("matomo", "web", "matomo:5.3.2-apache"), container("matomo", "db", "mariadb:11"), container(nil, nil, "busybox", name: "adhoc") ]

    assert_equal({ "matomo" => %w[ matomo-db-1 matomo-web-1 ], nil => %w[ adhoc ] }, host.undeclared.transform_values { |containers| containers.map(&:name) })
  end

  test "a host that reports with no deploy file is there, with everything undeclared" do
    host_reports "grab01", [ container("pedant", "pedant", "ghcr.io/dkam/pedant:v1") ]

    grab01 = host("grab01")
    assert_not grab01.declared
    assert_empty grab01.stacks
    assert_equal [ "pedant" ], grab01.undeclared.keys
  end

  test "a stack on one host isn't found running on another" do
    host_reports "misc01", []
    host_reports "hetz01", [ container("app", "web", APP), container("app", "db", "postgres:18") ]

    assert_equal({ "db" => :missing, "web" => :missing }, statuses)
  end

  # By source (ADR 0048)

  test "each source has the stacks its deploy files declare, whichever host they're on" do
    silo = git_source({
      ".doco-cd.hetz01.yml" => "name: relay\nworking_dir: .\n",
      ".doco-cd.misc01.yml" => "name: site\nworking_dir: .\n---\nname: relay\nworking_dir: .\n",
      "compose.yaml" => compose_file(web: "nginx")
    }, "silodrive-infra")
    monitor_source({}, "monitors-only").sync!

    sources = Readout::Deployments.new.sources

    assert_equal %w[ booko-services monitors-only silodrive-infra ], sources.map { |read, _stacks| read.source.name }
    assert_equal [ %w[ app misc01 ] ], sources.first.last.map { |stack| [ stack.name, stack.host ] }
    assert_empty sources.second.last
    assert_equal silo.commit_sha, sources.third.first.commit_sha
    assert_equal [ %w[ relay hetz01 ], %w[ relay misc01 ], %w[ site misc01 ] ], sources.third.last.map { |stack| [ stack.name, stack.host ] }
  end

  # By image (ADR 0048)

  def images = Readout::Deployments.new.images
  # { repository => { version => ["host stack service: status"] } }
  def image_uses
    images.to_h do |image|
      [ image.repository, image.versions.transform_values { |uses| uses.map { |use| "#{[ use.host, use.stack, use.service.name ].compact.join(" ")}: #{use.service.status}" } } ]
    end
  end

  test "an image lists everything that uses it, by version, oldest first" do
    git_source({
      ".doco-cd.hetz01.yml" => "name: gr\nworking_dir: gr\n---\nname: spool\nworking_dir: spool\n",
      "gr/compose.yaml" => compose_file(tuber: "ghcr.io/tuberq/tuber:0.27.0"), "spool/compose.yaml" => compose_file(tuber: "ghcr.io/tuberq/tuber:0.9.0")
    }, "other")
    host_reports "hetz01", [
      container("gr", "tuber", "ghcr.io/tuberq/tuber:0.27.0"), container("spool", "tuber", "ghcr.io/tuberq/tuber:0.9.0"),
      container("byhand", "queue", "ghcr.io/tuberq/tuber:0.27.0")
    ]

    assert_equal({
      "0.9.0" => [ "hetz01 spool tuber: running" ],
      "0.27.0" => [ "hetz01 byhand queue: unlisted", "hetz01 gr tuber: running" ]
    }, image_uses["ghcr.io/tuberq/tuber"])
    assert_equal %w[ 0.9.0 0.27.0 ], images.find { |image| image.repository.end_with?("tuber") }.versions.keys
  end

  test "images are in order of their last name, however git writes them" do
    host_reports "misc01", [ container("app", "web", APP), container("app", "db", "postgres:18"), container("other", "db", "docker.io/library/postgres:17") ]

    assert_equal %w[ ghcr.io/dkam/app docker.io/library/postgres ], images.map(&:repository)
    assert_equal %w[ 17 18 ], images.last.versions.keys
  end

  test "an image is listed at the version that runs, not the one git names" do
    host_reports "misc01", [ container("app", "web", "ghcr.io/dkam/app:v1"), container("app", "db", "postgres:18") ]

    assert_equal({ "v1" => [ "misc01 app web: differs" ] }, image_uses["ghcr.io/dkam/app"])
  end

  test "where nothing runs or nothing reports, an image is listed at the version git names" do
    assert_equal({ "v2" => [ "misc01 app web: unreported" ] }, image_uses["ghcr.io/dkam/app"])

    host_reports "misc01", [ container("app", "db", "postgres:18") ]
    assert_equal({ "v2" => [ "misc01 app web: missing" ] }, image_uses["ghcr.io/dkam/app"])

    host_reports "misc01", [ container("app", "web", "ghcr.io/dkam/app:v1") ], at: 1.hour.ago
    assert_equal({ "v2" => [ "misc01 app web: unknown" ] }, image_uses["ghcr.io/dkam/app"])
  end

  test "a service running two versions is under both, and only the one git doesn't name differs" do
    host_reports "misc01", [ container("app", "web", APP), container("app", "web", "ghcr.io/dkam/app:v1", name: "app-web-2"), container("app", "db", "postgres:18") ]

    assert_equal({ "v1" => [ "misc01 app web: differs" ], "v2" => [ "misc01 app web: running" ] }, image_uses["ghcr.io/dkam/app"])
  end

  test "an image with no tag is listed by its digest" do
    digest = "sha256:#{"ab" * 32}"
    host_reports "misc01", [ container("app", "web", "sha256:1234", digests: [ "ghcr.io/dkam/app@#{digest}" ]) ]

    assert_equal [ "sha256:abababababab" ], image_uses["ghcr.io/dkam/app"].keys
  end

  test "what has no image to name comes last" do
    git_source({
      ".doco-cd.hetz01.yml" => "name: odd\nworking_dir: .\n",
      "compose.yaml" => { "services" => { "built" => { "build" => "." }, "var" => { "image" => "${IMAGE}:v1" }, "tag" => { "image" => "ghcr.io/dkam/app:${TAG}" } } }.to_yaml
    }, "other")
    host_reports "misc01", [ container("loose", "old", "sha256:1234") ]

    assert_nil images.last.repository
    assert_equal({ nil => [ "misc01 loose old: unlisted", "hetz01 odd built: unreported", "hetz01 odd var: unreported" ] }, image_uses[nil])
    assert_equal [ "hetz01 odd tag: unreported" ], image_uses["ghcr.io/dkam/app"]["${TAG}"]
  end

  test "an image's own version label is kept, for a tag that says little" do
    host_reports "misc01", [ container("web", "caddy", "caddy:2-alpine", version: "v2.11.2"), container("app", "web", APP, version: "") ]
    labelled = images.flat_map(&:uses).to_h { |use| [ use.service.name, use.labelled ] }

    assert_equal [ "v2.11.2" ], labelled["caddy"]
    assert_empty labelled["web"]
  end

  # --- list_stacks over MCP (ADR 0049) ----------------------------------------

  test "to_h names each field, host by host" do
    digest = "ghcr.io/dkam/app@sha256:#{"a" * 64}"
    host_reports "misc01", [ container("app", "web", APP, version: "2.0.1", digests: [ digest ]),
      container("other", "x", "x:1", deployment: nil, deployed_sha: nil) ]
    hash = Readout::Deployments.new.to_h
    host = hash[:hosts].sole

    assert_equal({ name: "misc01", has_deploy_file: true, has_reporter: true, reporting: true, architecture: "amd64" },
      host.slice(:name, :has_deploy_file, :has_reporter, :reporting, :architecture))
    stack = host[:stacks].sole
    assert_equal({ name: "app", source: "booko-services", deploy_file: ".doco-cd.misc01.yml", working_dir: "app", started_by_hand: false, notes: [] },
      stack.except(:services))

    web, db = stack[:services].partition { |service| service[:name] == "web" }.map(&:sole)
    assert_equal({ name: "web", status: "running", git_image: APP, git_image_as_written: false }, web.except(:containers))
    assert_equal({ name: "app-web-1", image: APP, digests: [ digest ], state: "running", status: "Up 2 days", version: "2.0.1",
      revision: nil, deployment: "app", deployed_sha: "5bd73e6aaaa", deployed_from: nil }, web[:containers].sole.except(:created_at))
    assert_equal({ name: "db", status: "missing", git_image: "postgres:18", git_image_as_written: false, containers: [] }, db)

    assert_equal [ "other" ], host[:undeclared].map { |project| project[:project] }
    assert_equal({ name: "other-x-1", deployment: nil }, host[:undeclared].sole[:containers].sole.slice(:name, :deployment))

    source = hash[:sources].find { |read| read[:name] == "booko-services" }
    assert_equal({ name: "booko-services", dirty: false, note: nil, undeployed: [] }, source.slice(:name, :dirty, :note, :undeployed))
    assert_match(/\A\h{40}\z/, source[:commit_sha])
  end

  test "to_h is one host when asked, and names the hosts there are for one there isn't" do
    git_source({ ".doco-cd.hetz01.yml" => "name: other\nworking_dir: other\n", "other/compose.yaml" => compose_file(web: "x:1") }, "other")

    assert_equal [ "hetz01" ], Readout::Deployments.new.to_h(host: "hetz01")[:hosts].map { |host| host[:name] }
    error = assert_raises(Readout::NotFound) { Readout::Deployments.new.to_h(host: "nope") }
    assert_match "Hosts: hetz01, misc01", error.message
  end

  test "to_h of a host that has gone quiet lists nothing it last ran" do
    host_reports "misc01", [ container("app", "web", APP), container("other", "x", "x:1") ], at: 1.hour.ago
    host = Readout::Deployments.new.to_h[:hosts].sole

    assert_equal({ has_reporter: true, reporting: false }, host.slice(:has_reporter, :reporting))
    assert_equal [ "unknown" ], host[:stacks].sole[:services].map { |service| service[:status] }.uniq
    assert_empty host[:stacks].sole[:services].flat_map { |service| service[:containers] }
    assert_empty host[:undeclared]
  end

  test "to_h says when nothing reports on a host" do
    host = Readout::Deployments.new.to_h[:hosts].sole

    assert_equal({ has_reporter: false, reporting: false, reported_at: nil, architecture: nil },
      host.slice(:has_reporter, :reporting, :reported_at, :architecture))
  end
end
