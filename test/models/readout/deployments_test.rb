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
end
