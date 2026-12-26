require "test_helper"

class SourceTest < ActiveSupport::TestCase
  test "monitors are read from the root file and from each stack's file, with defaults filled in" do
    source = monitor_source(
      "monitors.yml" => { "caddy" => { "http" => "https://clinch.aapamilne.com/" } },
      "splat/monitors.yml" => { "splat" => { "name" => "Splat", "http" => "http://splat.local:3030/up", "interval" => 30, "timeout" => 5, "retries" => 3 } }
    )

    source.sync!

    caddy = source.monitors.find_by!(key: "caddy")
    assert_equal [ "Caddy", "http", "https://clinch.aapamilne.com/", 60, 10, 1, "monitors.yml" ],
      [ caddy.name, caddy.kind, caddy.target, caddy.interval, caddy.timeout, caddy.retries, caddy.defined_in ]
    assert_equal({ "expect_status" => "200-299", "tls_verify" => true, "remind_every" => 86_400 }, caddy.options)

    splat = source.monitors.find_by!(key: "splat")
    assert_equal [ "Splat", 30, 5, 3, "splat/monitors.yml" ], [ splat.name, splat.interval, splat.timeout, splat.retries, splat.defined_in ]

    assert_empty source.sync_error_list
    assert source.synced_at.present?
  end

  test "a stack's file is read at any depth, as monitors.yml or monitors.yaml" do
    source = monitor_source(
      "hetz01/meili/monitors.yml" => { "meili" => { "http" => "http://meili.local:7700/health" } },
      "misc01/clinch/monitors.yaml" => { "clinch" => { "http" => "https://clinch.aapamilne.com/" } },
      "iroh-relay/monitors.yaml" => { "relay" => { "http" => "https://relay.silodrive.io/ping" } }
    )

    source.sync!

    assert_equal({ "clinch" => "misc01/clinch/monitors.yaml", "meili" => "hetz01/meili/monitors.yml", "relay" => "iroh-relay/monitors.yaml" },
      source.monitors.order(:key).pluck(:key, :defined_in).to_h)
    assert_empty source.sync_error_list
  end

  test "a hidden folder's file isn't read" do
    source = monitor_source(".github/monitors.yml" => { "splat" => { "http" => "http://splat.local:3030/up" } })

    source.sync!

    assert_empty source.monitors
  end

  test "the root file is read first, so a key it shares with a stack's file keeps the root's definition" do
    source = monitor_source(
      "monitors.yml" => { "meili" => { "http" => "http://meili.local:7700/health" } },
      "hetz01/meili/monitors.yml" => { "meili" => { "http" => "http://other.local/" } }
    )

    source.sync!

    assert_equal "http://meili.local:7700/health", source.monitors.sole.target
    assert_includes source.sync_error_list, "hetz01/meili/monitors.yml: meili is already defined in monitors.yml"
  end

  test "a new monitor is checked straight away" do
    source = monitor_source("monitors.yml" => { "splat" => { "http" => "http://splat.local:3030/up" } })

    freeze_time do
      source.sync!
      assert_equal Time.current, source.monitors.sole.next_check_at
    end
  end

  test "syncing again rewrites the definition and keeps what was observed" do
    source = monitor_source("monitors.yml" => { "splat" => { "http" => "http://splat.local:3030/up" } })
    source.sync!
    monitor = source.monitors.sole
    monitor.update!(state: "up", state_changed_at: 2.hours.ago)

    write_monitor_files(source.path, "monitors.yml" => { "splat" => { "http" => "http://splat.local:3030/up", "interval" => 120 } })
    source.sync!

    monitor.reload
    assert_equal 120, monitor.interval
    assert_equal "up", monitor.state
  end

  # #22: on 2026-12-03 Reformers Freshness went from a push (1h, 2h grace) to
  # an HTTP check, and kept the push's due time three hours out.
  test "a push monitor that becomes a check is checked straight away" do
    _token, digest = push_token
    source = monitor_source("monitors.yml" => { "reformers" => { "push" => digest, "interval" => 3600, "grace" => 7200 } })
    source.sync!
    source.monitors.sole.record_push(Uptime::Result.new(status: "up"))

    write_monitor_files(source.path, "monitors.yml" => { "reformers" => { "http" => "http://shopo.local/healthy" } })
    freeze_time do
      source.sync!
      assert_equal Time.current, source.monitors.sole.next_check_at
    end
  end

  test "a push monitor's new grace counts from its last push" do
    _token, digest = push_token
    source = monitor_source("monitors.yml" => { "amazon-queue" => { "push" => digest, "interval" => 120, "grace" => 3600 } })
    source.sync!
    travel_to Time.current.change(usec: 0)
    pushed_at = Time.current
    source.monitors.sole.record_push(Uptime::Result.new(status: "up"))

    travel 1.minute
    write_monitor_files(source.path, "monitors.yml" => { "amazon-queue" => { "push" => digest, "interval" => 120, "grace" => 300 } })
    source.sync!

    assert_equal pushed_at + 120 + 300, source.monitors.sole.next_check_at
  end

  test "a check's new interval counts from its last check" do
    source = monitor_source("monitors.yml" => { "backup" => { "http" => "http://backup.local/up", "interval" => 3600 } })
    source.sync!
    travel_to Time.current.change(usec: 0)
    checked_at = Time.current
    source.monitors.sole.record(Uptime::Result.new(status: "up"))

    travel 1.minute
    write_monitor_files(source.path, "monitors.yml" => { "backup" => { "http" => "http://backup.local/up", "interval" => 60 } })
    source.sync!

    assert_equal checked_at + 60, source.monitors.sole.next_check_at
  end

  # A claimed check's lease, and a push monitor's extra interval after
  # Pedant was down, live in next_check_at too, so a sync that doesn't change
  # the timing leaves it alone.
  test "a sync that doesn't change when a monitor is due keeps its due time" do
    source = monitor_source("monitors.yml" => { "backup" => { "http" => "http://backup.local/up", "interval" => 3600 } })
    source.sync!
    leased_until = 1.minute.from_now.change(usec: 0)
    source.monitors.sole.update_columns(next_check_at: leased_until)

    write_monitor_files(source.path, "monitors.yml" => { "backup" => { "name" => "Backup", "http" => "http://backup.local/up", "interval" => 3600 } })
    source.sync!

    assert_equal leased_until, source.monitors.sole.next_check_at
  end

  test "removing an entry retires the monitor, keeping its history, and putting it back resumes it" do
    source = monitor_source("monitors.yml" => { "splat" => { "http" => "http://splat.local:3030/up" }, "kith" => { "http" => "http://splat.local:3040/up" } })
    source.sync!
    kith = source.monitors.find_by!(key: "kith")
    kith.checks.create!(status: "up", checked_at: Time.current)

    write_monitor_files(source.path, "monitors.yml" => { "splat" => { "http" => "http://splat.local:3030/up" } })
    source.sync!

    assert kith.reload.retired?
    assert_equal 1, kith.checks.count
    assert_not source.monitors.find_by!(key: "splat").retired?

    write_monitor_files(source.path, "monitors.yml" => { "splat" => { "http" => "http://splat.local:3030/up" }, "kith" => { "http" => "http://splat.local:3040/up" } })
    source.sync!

    assert_not kith.reload.retired?
  end

  test "removing a stack's file retires its monitors" do
    source = monitor_source("splat/monitors.yml" => { "splat" => { "http" => "http://splat.local:3030/up" } })
    source.sync!

    remove_monitor_file(source.path, "splat/monitors.yml")
    source.sync!

    assert source.monitors.sole.retired?
  end

  test "a file that doesn't parse changes nothing, and says why" do
    source = monitor_source("monitors.yml" => { "splat" => { "http" => "http://splat.local:3030/up" } })
    source.sync!

    write_monitor_files(source.path, "monitors.yml" => "monitors:\n  splat: [unclosed\n")
    source.sync!

    assert_not source.monitors.sole.retired?
    assert_match %r{monitors.yml}, source.sync_error_list.join
  end

  test "an invalid entry keeps its last good definition, and the rest still apply" do
    source = monitor_source("monitors.yml" => { "splat" => { "http" => "http://splat.local:3030/up" } })
    source.sync!

    write_monitor_files(source.path, "monitors.yml" => {
      "splat" => { "http" => "http://splat.local:3030/up", "interval" => 5 },
      "kith" => { "http" => "http://splat.local:3040/up" }
    })
    source.sync!

    splat = source.monitors.find_by!(key: "splat")
    assert_equal 60, splat.interval
    assert_not splat.retired?
    assert source.monitors.find_by(key: "kith")
    assert_match(/splat.*interval/, source.sync_error_list.join)
  end

  test "an unknown field is an error, not a silent default" do
    source = monitor_source("monitors.yml" => { "splat" => { "http" => "http://splat.local:3030/up", "retires" => 3 } })

    source.sync!

    assert_empty source.monitors
    assert_match(/splat.*retires/, source.sync_error_list.join)
  end

  test "entries are checked" do
    source = monitor_source("monitors.yml" => {
      "no-target" => { "name" => "Nothing" },
      "ftp" => { "http" => "ftp://splat.local/" },
      "slow" => { "http" => "http://splat.local/", "interval" => 30, "timeout" => 30 },
      "Bad Key" => { "http" => "http://splat.local/" },
      "negative" => { "http" => "http://splat.local/", "retries" => -1 },
      "too-often" => { "http" => "http://splat.local/", "interval" => 10, "timeout" => 5 }
    })

    source.sync!

    assert_empty source.monitors
    errors = source.sync_error_list.join("\n")
    %w[ no-target ftp slow Bad\ Key negative too-often ].each { |key| assert_includes errors, key }
  end

  test "a key used in two files is refused in the second" do
    source = monitor_source(
      "monitors.yml" => { "splat" => { "http" => "http://splat.local:3030/up" } },
      "splat/monitors.yml" => { "splat" => { "http" => "http://other.local/" } }
    )

    source.sync!

    assert_equal "http://splat.local:3030/up", source.monitors.sole.target
    assert_includes source.sync_error_list, "splat/monitors.yml: splat is already defined in monitors.yml"
  end

  test "a missing directory changes nothing" do
    source = monitor_source("monitors.yml" => { "splat" => { "http" => "http://splat.local:3030/up" } })
    source.sync!

    FileUtils.rm_rf(source.path)
    source.sync!

    assert_not source.monitors.sole.retired?
    assert_match(/can't read/i, source.sync_error_list.join)
  end

  # A mount whose checkout is gone: Docker makes the missing directory, empty,
  # when the container starts, and a checkout deleted under a running container
  # leaves its mount empty. Neither is a repo with its monitors removed.
  test "an empty directory changes nothing, and says why" do
    source = git_source({ "monitors.yml" => { "monitors" => { "splat" => { "http" => "http://splat.local:3030/up" } } }.to_yaml })

    FileUtils.rm_rf(Dir.children(source.path).map { |child| File.join(source.path, child) })
    source.sync!

    assert_not source.monitors.sole.retired?
    assert_match(/is empty/, source.sync_error_list.join)
  end

  test "the path must be an absolute path to a directory" do
    assert_not Source.new(name: "koti", path: "relative/path").valid?
    assert_not Source.new(name: "koti", path: "/does/not/exist").valid?
    assert Source.new(name: "koti", path: Dir.tmpdir).valid?
  end

  test "a push monitor holds its token's digest, needs an interval, and gets a minute's grace" do
    _token, digest = push_token
    source = monitor_source("monitors.yml" => { "nas-backup" => { "push" => digest, "interval" => 86_400 } })

    source.sync!

    monitor = source.monitors.sole
    assert_equal [ "push", digest, 86_400, 60, 0 ], [ monitor.kind, monitor.target, monitor.interval, monitor.grace, monitor.retries ]
    assert_empty source.sync_error_list
  end

  test "a new push monitor isn't missed before it's had a chance to push" do
    _token, digest = push_token
    source = monitor_source("monitors.yml" => { "nas-backup" => { "push" => digest, "interval" => 3600, "grace" => 600 } })

    freeze_time do
      source.sync!
      assert_equal (3600 + 600).seconds.from_now, source.monitors.sole.next_check_at
    end
  end

  test "push entries are checked" do
    token, digest = push_token
    _other, other_digest = push_token("another-token")
    source = monitor_source("monitors.yml" => {
      "plain-token" => { "push" => token, "interval" => 3600 },
      "no-interval" => { "push" => other_digest },
      "http-fields" => { "push" => other_digest, "interval" => 3600, "timeout" => 5 },
      "grace-on-http" => { "http" => "http://splat.local/", "grace" => 60 },
      "first" => { "push" => digest, "interval" => 3600 },
      "same-token" => { "push" => digest, "interval" => 3600 }
    })

    source.sync!

    assert_equal [ "first" ], source.monitors.pluck(:key)
    errors = source.sync_error_list.join("\n")
    assert_match(/plain-token: .*sha256:.*pedant:push_token/, errors)
    assert_match(/no-interval: .*interval/, errors)
    assert_match(/http-fields: .*timeout/, errors)
    assert_match(/grace-on-http: .*grace/, errors)
    assert_match(/same-token: .*first/, errors)
  end

  test "a push token can't be shared with another source's monitor" do
    _token, digest = push_token
    monitor_source({ "monitors.yml" => { "backup" => { "push" => digest, "interval" => 3600 } } }, "booko").sync!
    source = monitor_source("monitors.yml" => { "nas-backup" => { "push" => digest, "interval" => 3600 } })

    source.sync!

    assert_empty source.monitors
    assert_match(/nas-backup: .*booko/, source.sync_error_list.join)
  end

  test "remind_every is a duration or never, for either kind, and defaults to a day" do
    _token, digest = push_token
    source = monitor_source("monitors.yml" => {
      "default" => { "http" => "http://splat.local/" },
      "quick" => { "http" => "http://splat.local/", "remind_every" => "6h" },
      "quiet" => { "push" => digest, "interval" => 3600, "remind_every" => "never" },
      "bad" => { "http" => "http://splat.local/", "remind_every" => "sometimes" }
    })

    source.sync!

    assert_equal({ "default" => 86_400, "quick" => 21_600, "quiet" => nil },
      source.monitors.to_h { |monitor| [ monitor.key, monitor.options["remind_every"] ] })
    assert_match(/bad: .*remind_every/, source.sync_error_list.join)
  end
  test "a tcp monitor dials host:port, with the active-check defaults" do
    source = monitor_source("monitors.yml" => { "pg01" => { "name" => "PG01 PSQL", "tcp" => "100.122.23.60:5432", "interval" => "1m", "retries" => 1 } })

    source.sync!

    assert_empty source.sync_error_list
    monitor = source.monitors.sole
    assert_equal [ "tcp", "100.122.23.60:5432", 60, 10, 1 ], [ monitor.kind, monitor.target, monitor.interval, monitor.timeout, monitor.retries ]
    assert_equal({ "remind_every" => 86_400 }, monitor.options)
  end

  test "tcp entries are checked" do
    {
      "pg01" => /host:port/,
      "pg01:" => /host:port/,
      ":5432" => /host:port/,
      "pg01:99999" => /port/,
      "http://pg01:5432" => /host:port/
    }.each do |target, pattern|
      source = monitor_source("monitors.yml" => { "db" => { "tcp" => target } })
      source.sync!
      assert_empty source.monitors, "expected #{target.inspect} to be refused"
      assert_match pattern, source.sync_error_list.join
    end

    source = monitor_source("monitors.yml" => { "db" => { "tcp" => "pg01:5432", "expect_status" => "200" } })
    source.sync!
    assert_match(/unknown field.*expect_status/, source.sync_error_list.join)
  end

  test "a tls monitor watches a host's certificate, hourly, warning 14 days out and down 7 days out" do
    source = monitor_source("monitors.yml" => {
      "booko-cert" => { "name" => "booko.com.au certificate", "tls" => "booko.com.au" },
      "relay-cert" => { "tls" => "relay.silodrive.io:8443", "warn_within" => "30d", "down_within" => "10d", "interval" => "6h" }
    })

    source.sync!

    assert_empty source.sync_error_list
    booko = source.monitors.find_by!(key: "booko-cert")
    assert_equal [ "tls", "booko.com.au", 3600, 10, 1 ], [ booko.kind, booko.target, booko.interval, booko.timeout, booko.retries ]
    assert_equal({ "warn_within" => 14.days.to_i, "down_within" => 7.days.to_i, "remind_every" => 86_400 }, booko.options)

    relay = source.monitors.find_by!(key: "relay-cert")
    assert_equal [ "relay.silodrive.io:8443", 21_600 ], [ relay.target, relay.interval ]
    assert_equal [ 30.days.to_i, 10.days.to_i ], relay.options.values_at("warn_within", "down_within")
  end

  test "tls entries are checked" do
    {
      { "tls" => "https://booko.com.au/" } => /tls must be a host/,
      { "tls" => "booko.com.au:" } => /tls must be a host/,
      { "tls" => "booko.com.au:99999" } => /port/,
      { "tls" => "" } => /tls must be a host/,
      { "tls" => "booko.com.au", "warn_within" => "soon" } => /warn_within must be a duration/,
      { "tls" => "booko.com.au", "down_within" => 0 } => /down_within must be a duration/,
      { "tls" => "booko.com.au", "warn_within" => "7d", "down_within" => "7d" } => /warn_within must be longer than down_within/,
      { "tls" => "booko.com.au", "expect_status" => "200" } => /unknown field.*expect_status/
    }.each do |entry, pattern|
      source = monitor_source("monitors.yml" => { "cert" => entry })
      source.sync!
      assert_empty source.monitors, "expected #{entry.inspect} to be refused"
      assert_match pattern, source.sync_error_list.join
    end
  end

  test "an http monitor can check its body for text or JSON values" do
    source = monitor_source("monitors.yml" => {
      "tuber" => { "http" => "http://100.111.0.120:9101/metrics", "expect_body" => "tuber_" },
      "splat-queue" => { "http" => "https://splat.booko.info/_health", "expect_json" => { "queue_status" => "healthy", "workers.0.alive" => true } }
    })

    source.sync!

    assert_empty source.sync_error_list
    assert_equal "tuber_", source.monitors.find_by!(key: "tuber").options["expect_body"]
    assert_equal({ "queue_status" => "healthy", "workers.0.alive" => true }, source.monitors.find_by!(key: "splat-queue").options["expect_json"])
  end

  test "body checks are checked" do
    {
      { "expect_body" => "" } => /expect_body/,
      { "expect_body" => 42 } => /expect_body/,
      { "expect_json" => "healthy" } => /expect_json/,
      { "expect_json" => {} } => /expect_json/,
      { "expect_json" => { "queues" => { "fetch" => "ok" } } } => /expect_json.*queues/,
      { "expect_json" => { "a..b" => 1 } } => /expect_json.*a\.\.b/
    }.each do |settings, pattern|
      source = monitor_source("monitors.yml" => { "web" => { "http" => "http://splat.local/" }.merge(settings) })
      source.sync!
      assert_empty source.monitors, "expected #{settings.inspect} to be refused"
      assert_match pattern, source.sync_error_list.join
    end

    source = monitor_source("monitors.yml" => { "db" => { "tcp" => "pg01:5432", "expect_body" => "ok" } })
    source.sync!
    assert_match(/unknown field.*expect_body/, source.sync_error_list.join)
  end

  # Which commit Pedant read, so drift can tell a stale checkout from a stale
  # host (ADR 0030, #16), and so #12's own clone has somewhere to record it.
  test "a git checkout records the commit it was synced at" do
    source = monitor_source("monitors.yml" => { "splat" => { "http" => "http://splat.local/" } })
    sha = git_commit_all(source.path)

    source.sync!

    assert_equal [ sha, false ], [ source.commit_sha, source.dirty ]
  end

  test "an edited file in the checkout is recorded as local changes" do
    source = monitor_source("monitors.yml" => { "splat" => { "http" => "http://splat.local/" } })
    git_commit_all(source.path)
    write_monitor_files(source.path, "monitors.yml" => { "splat" => { "http" => "http://splat.local:3030/" } })

    source.sync!

    assert source.dirty
  end

  # The sync reads every monitors.yml on disk, committed or not.
  test "a file git doesn't track is recorded as local changes" do
    source = monitor_source("monitors.yml" => { "splat" => { "http" => "http://splat.local/" } })
    git_commit_all(source.path)
    write_monitor_files(source.path, "kith/monitors.yml" => { "kith" => { "http" => "http://kith.local/" } })

    source.sync!

    assert source.dirty
  end

  test "a directory that isn't a git checkout has no commit, and syncs as before" do
    source = monitor_source("monitors.yml" => { "splat" => { "http" => "http://splat.local/" } })

    source.sync!

    assert_equal [ nil, nil ], [ source.commit_sha, source.dirty ]
    assert_equal [ "splat" ], source.monitors.pluck(:key)
  end

  # Which host a push monitor reports on (ADR 0046).
  test "a push monitor can report what a host runs" do
    source = monitor_source("monitors.yml" => { "misc01-fleet" => reporter("misc01") })

    source.sync!

    assert_empty source.sync_error_list
    assert_equal "misc01", source.monitors.sole.reports
    assert_equal [ source.monitors.sole ], Uptime::Monitor.reporters.to_a
  end

  test "reports: is checked, and only goes on a push monitor" do
    source = monitor_source("monitors.yml" => {
      "a-list" => reporter([ "misc01" ]), "a-path" => reporter("../misc01"), "empty" => reporter(""),
      "site" => { "http" => "http://site.local/", "reports" => "misc01" }
    })

    source.sync!

    assert_empty source.monitors
    assert_equal 3, source.sync_error_list.grep(/reports must be the host whose containers it reports/).size
    assert_includes source.sync_error_list, "monitors.yml: site: unknown field for a http monitor: reports"
  end

  test "a host is reported by one monitor, in this repo or another" do
    source = monitor_source("monitors.yml" => { "first" => reporter("misc01"), "second" => reporter("misc01"), "other-host" => reporter("hetz01") })
    other = monitor_source({ "monitors.yml" => { "third" => reporter("misc01") } }, "other")

    [ source, other ].each(&:sync!)

    assert_equal [ "monitors.yml: second: reports misc01, as first already does" ], source.sync_error_list
    assert_equal %w[ first other-host ], source.monitors.pluck(:key).sort
    assert_equal [ "monitors.yml: third: reports misc01, as first in koti already does" ], other.sync_error_list
  end

  # Which host a monitor is about (ADR 0056).
  test "any kind of monitor can say which host it's about" do
    _token, digest = push_token
    source = monitor_source("monitors.yml" => {
      "http" => { "http" => "http://a.local/" }, "tcp" => { "tcp" => "a.local:1" }, "tls" => { "tls" => "a.local" },
      "push" => { "push" => digest, "interval" => "5m" }, "reads" => { "reads" => "http", "expect_body" => "ok" }
    }.transform_values { |entry| entry.merge("host" => "pg02") }.merge("none" => { "http" => "http://b.local/" }, "fleet" => reporter("misc01")))

    source.sync!

    assert_empty source.sync_error_list
    assert_equal({ "http" => "pg02", "tcp" => "pg02", "tls" => "pg02", "push" => "pg02", "reads" => "pg02", "none" => nil, "fleet" => "misc01" },
      source.monitors.to_h { |monitor| [ monitor.key, monitor.host ] })
  end

  test "host: is checked, and can't differ from the host a monitor reports" do
    site = { "http" => "http://site.local/" }
    source = monitor_source("monitors.yml" => {
      "a-list" => site.merge("host" => [ "pg02" ]), "a-path" => site.merge("host" => "../pg02"), "empty" => site.merge("host" => nil),
      "same" => reporter("misc01").merge("host" => "misc01"), "other" => reporter("hetz01").merge("host" => "pg02")
    })

    source.sync!

    assert_equal %w[ same ], source.monitors.pluck(:key)
    assert_equal 3, source.sync_error_list.grep(/host must be the name of the host it's about/).size
    assert_includes source.sync_error_list, "monitors.yml: other: host is pg02, but it reports hetz01"
  end

  private
    def reporter(host)
      @reporters = @reporters.to_i + 1
      _token, digest = push_token("reporter #{@reporters}")
      { "push" => digest, "interval" => "1m", "reports" => host }
    end
end
