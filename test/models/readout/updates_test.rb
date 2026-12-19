require "test_helper"

# What's newer than what runs (ADR 0051).
class Readout::UpdatesTest < ActiveSupport::TestCase
  OLD, NEW = "sha256:#{"a" * 64}", "sha256:#{"b" * 64}"

  test "a newer release, and one in a later major version" do
    answered "matomo", "5.3.2-apache", digest: NEW, newest_tag: "5.14.3-apache", newest_major_tag: "6.0.0-apache"

    update = update_for("matomo:5.3.2-apache")

    assert_equal [ "5.14.3", "6.0.0", nil, nil ], [ update.release.to_s, update.major.to_s, update.rebuilt, update.unknown ], "that it was rebuilt is beside the point"
  end

  test "a tag that points to another image was rebuilt, for any container that runs the old one" do
    answered "caddy", "2-alpine", digest: NEW

    assert_equal "2-alpine", update_for("caddy:2-alpine").rebuilt
    assert_equal "2-alpine", update_for("caddy:2-alpine", running: [ NEW, OLD ]).rebuilt
    assert_nil update_for("caddy:2-alpine", running: [ NEW, NEW ])
  end

  test "the newest release, running the image its tag points to, is current" do
    answered "redis", "8.12.2", digest: OLD, newest_tag: "8.12.2"

    assert_nil update_for("redis:8.12.2")
  end

  test "what Pedant can't tell is never current, and says why" do
    assert_equal "Not checked yet", update_for("redis:8.6.3").unknown
    assert_match "built on its host", update_for("tinyproxy", running: [ nil ]).unknown
    assert_match "no tag", update_for("redis@#{OLD}").unknown

    answered "ghcr.io/getshelflife/shelflife", "771c54157fb6fed9", digest: OLD
    assert_match "doesn't say which", update_for("ghcr.io/getshelflife/shelflife:771c54157fb6fed9").unknown

    ImageTag.create!(repository: "ghcr.io/dkam/private", tag: "v1.0", attempted_at: Time.current, check_error: "ghcr.io wants a sign-in for it")
    assert_equal "ghcr.io wants a sign-in for it", update_for("ghcr.io/dkam/private:v1.0").unknown
  end

  test "an answer outlives a failed check, but not for ever" do
    answered "redis", "8.12.2", digest: OLD, newest_tag: "8.12.2", checked_at: 2.days.ago, check_error: "docker.io is limiting requests"
    assert_nil update_for("redis:8.12.2")

    travel 2.days
    assert_equal "docker.io is limiting requests", update_for("redis:8.12.2").unknown
  end

  test "it says nothing of what doesn't run, or runs two images at once" do
    assert_nil Readout::Updates.new.for([])
    assert_nil Readout::Updates.new.for([ running("redis:8.6.3", OLD, state: "exited") ])
    assert_nil Readout::Updates.new.for([ running("redis:8.6.3", OLD), running("redis:8.12.2", NEW) ])
  end

  # list_updates over MCP (ADR 0053)

  test "each image that isn't current, once, with where it runs, and the current ones counted" do
    a_fleet_with_some_of_everything

    readout = Readout::Updates.new.to_h

    assert_equal({ release: 1, rebuilt: 1, major: 1, unknown: 2, current: 1 }, readout[:counts], "redis runs in two places, and is one image")
    assert_equal [ "wss01" ], readout[:not_reporting]
    assert_equal [ "matomo:5.3.2-apache", "caddy:2-alpine", "mysql:8.0.46", "sha256:aaaa", "tinyproxy:1.11" ], readout[:updates].map { |image| image[:image] },
      "a newer release first, then rebuilt, only a later major version and can't tell; the stopped worker isn't there at all"
    assert_equal({ image: "matomo:5.3.2-apache", version: "5.3.2", release: "5.14.3-apache", major: "6.0.0-apache", unknown: nil,
                   checked_at: Readout.iso(ImageTag.find_by!(tag: "5.3.2-apache").checked_at),
                   runs: [ { host: "misc01", stack: "app", service: "web", source: "booko-services", working_dir: "app", rebuilt: false } ] },
      readout[:updates].first, "a release is its whole tag, as a compose file names it")
  end

  test "whether an image was rebuilt is each host's, since each pulled it when it did" do
    a_fleet_with_some_of_everything

    caddy = Readout::Updates.new.to_h[:updates].second

    assert_equal [ nil, nil, nil ], caddy.values_at(:release, :major, :unknown)
    assert_equal [ [ "hetz01", "edge", "caddy", nil, nil, false ], [ "misc01", "app", "proxy", "booko-services", "app", true ] ],
      caddy[:runs].map { |place| place.values_at(:host, :stack, :service, :source, :working_dir, :rebuilt) }
  end

  test "what Pedant can't tell about is listed, with why" do
    a_fleet_with_some_of_everything

    adhoc, tinyproxy = Readout::Updates.new.to_h[:updates].last(2)

    assert_match "built on its host", adhoc[:unknown]
    assert_equal [ nil, "adhoc" ], adhoc[:runs].sole.values_at(:stack, :service), "what Compose didn't start goes by its container's name"
    assert_equal [ "Not checked yet", nil ], tinyproxy.values_at(:unknown, :checked_at)
    assert_equal [ "tools", nil ], tinyproxy[:runs].sole.values_at(:stack, :source), "no deploy file declares it"
  end

  test "one host, or a refusal that names the hosts there are" do
    a_fleet_with_some_of_everything

    readout = Readout::Updates.new.to_h(host: "misc01")
    assert_equal({ release: 1, rebuilt: 1, major: 0, unknown: 2, current: 1 }, readout[:counts])
    assert_equal [ "misc01" ], readout[:updates].flat_map { |image| image[:runs] }.map { |place| place[:host] }.uniq
    assert_equal({ counts: { release: 0, rebuilt: 0, major: 0, unknown: 0, current: 0 }, not_reporting: [ "wss01" ], updates: [] },
      Readout::Updates.new.to_h(host: "wss01"), "a host that has gone quiet says so, rather than seeming current")
    error = assert_raises(Readout::NotFound) { Readout::Updates.new.to_h(host: "nope") }
    assert_match "Hosts: hetz01, misc01, wss01", error.message
  end

  test "two images in one service while a deploy is going on are two images" do
    answered "redis", "8.6.3", digest: OLD, newest_tag: "8.12.2"
    answered "redis", "8.12.2", digest: NEW, newest_tag: "8.12.2"
    host_reports "misc01", [ container("cache", "redis", "redis:8.6.3", name: "cache-redis-1", digests: [ "redis@#{OLD}" ]),
                             container("cache", "redis", "redis:8.12.2", name: "cache-redis-2", digests: [ "redis@#{NEW}" ]) ]

    readout = Readout::Updates.new.to_h

    assert_equal [ [ "redis:8.6.3", "8.12.2" ] ], readout[:updates].map { |image| image.values_at(:image, :release) }
    assert_equal 1, readout[:counts][:current]
  end

  # Pedant's own (ADR 0054)

  test "Pedant finds itself by its revision label, and says what's newer" do
    pedant_answered "v0.21.0", digest: OLD, newest_tag: "v0.22.0"
    host_reports "hetz01", [ container("other", "web", "ghcr.io/dkam/pedant:v0.20.0", revision: "0" * 40, digests: [ "ghcr.io/dkam/pedant@#{NEW}" ]) ]
    pedant_runs "ghcr.io/dkam/pedant:v0.21.0", OLD

    own = with_revision { Readout::Updates.new.pedant }

    assert_equal [ "grab01", "ghcr.io/dkam/pedant:v0.21.0", "v0.22.0" ], [ own.host, own.image, own.update.release.tag ]
  end

  test "running the newest release, Pedant is current" do
    pedant_answered "v0.21.0", digest: OLD
    pedant_runs "ghcr.io/dkam/pedant:v0.21.0", OLD

    assert_nil with_revision { Readout::Updates.new.pedant }.update
  end

  test "Pedant can't tell when no host that reports runs its revision" do
    pedant_answered "v0.21.0", digest: OLD, newest_tag: "v0.22.0"
    pedant_runs "ghcr.io/dkam/pedant:v0.21.0", OLD, revision: "unknown"
    assert_equal [ nil, Readout::Updates::NOT_FOUND ], [ Readout::Updates.new.pedant.host, Readout::Updates.new.pedant.update.unknown ],
      "with no revision of its own, as in a test, it matches nothing"
    assert_equal Readout::Updates::NOT_FOUND, with_revision { Readout::Updates.new.pedant }.update.unknown, "another revision runs"

    pedant_runs "ghcr.io/dkam/pedant:v0.21.0", OLD, at: 3.hours.ago
    assert_equal Readout::Updates::NOT_FOUND, with_revision { Readout::Updates.new.pedant }.update.unknown, "its host has gone quiet"
  end

  private
    def a_fleet_with_some_of_everything
      git_source(".doco-cd.misc01.yml" => "name: app\nworking_dir: app\n",
        "app/compose.yaml" => compose_file(web: "matomo:5.3.2-apache", proxy: "caddy:2-alpine", redis: "redis:8.12.2", worker: "redis:8.6.3"))
      answered "matomo", "5.3.2-apache", digest: OLD, newest_tag: "5.14.3-apache", newest_major_tag: "6.0.0-apache"
      answered "caddy", "2-alpine", digest: NEW
      answered "redis", "8.12.2", digest: OLD, newest_tag: "8.12.2"
      answered "redis", "8.6.3", digest: OLD, newest_tag: "8.12.2"
      answered "mysql", "8.0.46", digest: OLD, newest_tag: "8.0.46", newest_major_tag: "26.10.0"
      host_reports "misc01", [
        container("app", "web", "matomo:5.3.2-apache", version: "5.3.2", digests: [ "matomo@#{OLD}" ]),
        container("app", "proxy", "caddy:2-alpine", digests: [ "caddy@#{OLD}" ]),
        container("app", "redis", "redis:8.12.2", digests: [ "redis@#{OLD}" ]),
        container("app", "worker", "redis:8.6.3", state: "exited", status: "Exited (1) 3 minutes ago", digests: [ "redis@#{OLD}" ]),
        container("tools", "tinyproxy", "tinyproxy:1.11", digests: [ "tinyproxy@#{OLD}" ], deployment: nil),
        container(nil, nil, "sha256:aaaa", name: "adhoc", deployment: nil)
      ]
      host_reports "hetz01", [
        container("edge", "caddy", "caddy:2-alpine", digests: [ "caddy@#{NEW}" ], deployment: nil),
        container("cache", "redis", "redis:8.12.2", digests: [ "redis@#{OLD}" ], deployment: nil),
        container("db", "mysql", "mysql:8.0.46", digests: [ "mysql@#{OLD}" ], deployment: nil)
      ]
      host_reports "wss01", [ container("ghost", "web", "ghost:6.44.1", digests: [ "ghost@#{OLD}" ]) ], at: 3.hours.ago
    end

    def answered(name, tag, **answer)
      repository = name.include?("/") ? name : "docker.io/library/#{name}"
      ImageTag.create!({ repository: repository, tag: tag, checked_at: Time.current, attempted_at: Time.current }.merge(answer))
    end

    def update_for(image, running: [ OLD ]) = Readout::Updates.new.for(running.map { |digest| running(image, digest) })

    def running(image, digest, state: "running")
      Deployments::Running::Container.new(**Deployments::Running::Container.members.index_with(nil), image: image, state: state, digests: [ ("repo@#{digest}" if digest) ].compact)
    end
end
