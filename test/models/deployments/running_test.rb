require "test_helper"

class Deployments::RunningTest < ActiveSupport::TestCase
  REDIS = "redis:7.4.10-alpine@sha256:e7723ff73d963f5cc6d9c4643ea3d989527a402a319239054e9472a7fb9219a2"
  REDIS_PULLED_AS = "redis@sha256:e7723ff73d963f5cc6d9c4643ea3d989527a402a319239054e9472a7fb9219a2"

  def running(image, digests: [])
    host_reports "misc01", [ container("app", "web", image, digests: digests) ]
    Deployments::Running.new.host("misc01").containers.sole
  end

  test "a host's containers are what it last reported" do
    host_reports "misc01", [ container("app", "web", "ghcr.io/dkam/app:v1", version: "1.0") ]

    host = Deployments::Running.new.hosts.sole

    assert_equal "misc01", host.name
    assert_predicate host, :current?
    container = host.containers.sole
    assert_equal [ "app", "web", "ghcr.io/dkam/app:v1", "1.0", [] ], [ container.project, container.service, container.image, container.version, container.digests ]
    assert_in_delta 2.days.ago, container.created_at, 5
  end

  test "a host is current until its next report is missed" do
    host_reports "misc01", [], at: Time.current

    assert_predicate Deployments::Running.new(now: 6.minutes.from_now - 1).host("misc01"), :current?
    assert_not_predicate Deployments::Running.new(now: 6.minutes.from_now + 1).host("misc01"), :current?
  end

  test "a host that should report and hasn't isn't current" do
    _token, digest = push_token
    monitor_source("monitors.yml" => { "misc01-fleet" => { "push" => digest, "interval" => "1m", "reports" => "misc01" } }).sync!

    host = Deployments::Running.new.host("misc01")

    assert_nil host.reported_at
    assert_not_predicate host, :current?
    assert_empty host.containers
  end

  test "a host whose reporter was removed from git isn't there" do
    host_reports "misc01", [ container("app", "web", "app") ]
    source = Source.find_by!(name: "reporters")
    write_monitor_files source.path, "misc01/monitors.yml" => {}
    source.sync!

    assert_empty Deployments::Running.new.hosts
  end

  test "a tag is matched by name and tag" do
    assert running("ghcr.io/dkam/app:v1").runs?("ghcr.io/dkam/app:v1")
    assert_not running("ghcr.io/dkam/app:v1").runs?("ghcr.io/dkam/app:v2")
    assert_not running("ghcr.io/dkam/app:v1").runs?("ghcr.io/dkam/other:v1")
    assert running("redis").runs?("redis:latest")
  end

  test "a digest is matched by digest, whatever the tag says" do
    assert running(REDIS).runs?(REDIS)
    assert running("redis:7.4.10-alpine", digests: [ REDIS_PULLED_AS ]).runs?(REDIS)
    assert_not running("redis:7.4.10-alpine", digests: [ "redis@sha256:0000" ]).runs?(REDIS)
    assert_not running("redis:7.4.10-alpine").runs?(REDIS)
  end

  test "an image whose tag has moved on isn't the one the tag names now" do
    moved = running("sha256:aaaa", digests: [ REDIS_PULLED_AS ])

    assert_not moved.runs?("redis:7.4.10-alpine")
    assert moved.runs?(REDIS), "but git can still name it by digest"
  end
end
