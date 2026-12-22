require "test_helper"

class Readout::StacksTest < ActiveSupport::TestCase
  test "what needs attention is worst first across every stack: down, unknown, warn, then hidden" do
    _token, digest = push_token
    source = monitor_source(
      "hetz01/a/monitors.yml" => { "a-warn" => push(digest), "a-down" => http },
      "hetz01/b/monitors.yml" => { "b-hidden" => http, "b-down" => http, "b-up" => http, "b-pending" => http, "b-unknown" => http }
    ).tap(&:sync!)
    states = { "a-warn" => "warn", "a-down" => "down", "b-hidden" => "down", "b-down" => "down", "b-up" => "up", "b-unknown" => "unknown" }
    states.each { |key, state| monitor(source, key).record(Uptime::Result.new(status: state)) }
    monitor(source, "b-hidden").hide!

    readout = Readout::Stacks.new

    assert_equal %w[ a-down b-down b-unknown a-warn b-hidden ], readout.attention.map(&:key)
    b = stacks(readout).find { |stack| stack.name == "b" }
    assert_equal({ "down" => 1, "unknown" => 1, "pending" => 1, "hidden" => 1, "up" => 1 }, b.states)
    assert_equal %w[ down unknown pending hidden up ], b.states.keys
    assert_equal "down", b.state
  end

  test "stacks go by host and name whatever their state, with those on no one host last and the top of the repo after them" do
    source = monitor_source(
      "monitors.yml" => { "top" => http }, "aardvark/monitors.yml" => { "no-host" => http },
      "misc01/zed/monitors.yml" => { "zed" => http }, "misc01/app/monitors.yml" => { "app" => http }, "hetz01/web/monitors.yml" => { "web" => http }
    ).tap(&:sync!)
    monitor(source, "zed").record(Uptime::Result.new(status: "down"))

    assert_equal [ [ "hetz01", %w[ web ] ], [ "misc01", %w[ app zed ] ], [ nil, %w[ aardvark koti ] ] ],
      Readout::Stacks.new.hosts.map { |host, stacks| [ host, stacks.map(&:name) ] }
  end

  test "a deploy file says which host a folder is on and what the stack is called" do
    git_source({
      ".doco-cd.hetz01.yml" => "name: relay\nworking_dir: iroh-relay\n",
      "iroh-relay/compose.yaml" => compose_file(relay: "example/relay:1.2.0"),
      "iroh-relay/monitors.yml" => monitors_file("ping")
    })

    host, stacks = Readout::Stacks.new.hosts.sole
    assert_equal "hetz01", host
    assert_equal [ "relay", "iroh-relay", [ "example/relay:1.2.0" ] ], [ stacks.sole.name, stacks.sole.folder, stacks.sole.images ]
  end

  test "a monitor in a folder under a stack's is the stack's" do
    git_source({
      ".doco-cd.hetz01.yml" => "name: app\nworking_dir: hetz01/app\n",
      "hetz01/app/compose.yaml" => compose_file(app: "example/app:1"),
      "hetz01/app/jobs/monitors.yml" => monitors_file("jobs")
    })

    stack = stacks.sole
    assert_equal "app", stack.name
    assert_equal [ "jobs" ], stack.monitors.map(&:key)
  end

  test "a folder deployed to several hosts is one stack, on no one host" do
    git_source({
      ".doco-cd.hetz01.yml" => "name: host-reporter\nworking_dir: host-reporter\n",
      ".doco-cd.misc01.yml" => "name: host-reporter\nworking_dir: host-reporter\n",
      "host-reporter/compose.yaml" => compose_file(reporter: "alpine:3.22"),
      "host-reporter/monitors.yml" => monitors_file("disk")
    })

    host, stacks = Readout::Stacks.new.hosts.sole
    assert_nil host
    assert_equal [ "host-reporter", [ "alpine:3.22" ], 1 ], [ stacks.sole.name, stacks.sole.images, stacks.sole.monitors.size ]
  end

  test "two repos' folders of the same name are two stacks" do
    monitor_source({ "hetz01/app/monitors.yml" => { "one" => http } }, "booko").sync!
    monitor_source({ "hetz01/app/monitors.yml" => { "two" => http } }, "silo").sync!

    assert_equal [ [ "app", "booko" ], [ "app", "silo" ] ], stacks.map { |stack| [ stack.name, stack.source.name ] }
  end

  test "deploy files are read once for a commit, and again once a source is at another" do
    source = git_source({ ".doco-cd.hetz01.yml" => "name: app\nworking_dir: app\n", "app/compose.yaml" => compose_file(app: "example/app:1") })

    with_cache do
      assert_equal [ "example/app:1" ], stacks.sole.images
      File.write(File.join(source.path, "app/compose.yaml"), compose_file(app: "example/app:2"))
      git_commit_all(source.path)
      no_git { assert_equal [ "example/app:1" ], stacks.sole.images }
      no_git { assert_equal [ "example/app:1" ], Readout::Stacks.new.deployed_with(Uptime::Monitor.new(source: source, defined_in: "app/monitors.yml")).sole.images }

      source.sync!
      assert_equal [ "example/app:2" ], stacks.sole.images
    end
  end

  test "while a source's commit can't be read, nothing is kept" do
    source = git_source({ ".doco-cd.hetz01.yml" => "name: app\nworking_dir: app\n", "app/compose.yaml" => compose_file(app: "example/app:1") })
    git = File.join(source.path, ".git")

    with_cache do
      File.rename(git, "#{git}-away")
      assert_empty stacks
      File.rename("#{git}-away", git)
      assert_equal [ "app" ], stacks.map(&:name)
    end
  end

  test "an error reading the deploy files is reported, and the monitors still show" do
    monitor_source({ "hetz01/app/monitors.yml" => { "app" => http } }).sync!

    no_git do
      assert_error_reported(RuntimeError) { assert_equal [ "app" ], stacks.sole.monitors.map(&:key) }
    end
  end

  private
    def http = { "http" => "http://app.local/up", "retries" => 0 }
    def push(digest) = { "push" => digest, "interval" => 300 }
    def monitors_file(key) = { "monitors" => { key => http } }.to_yaml
    def monitor(source, key) = source.monitors.find_by!(key: key)
    def stacks(readout = Readout::Stacks.new) = readout.hosts.flat_map(&:last)

    def with_cache
      saved, Rails.cache = Rails.cache, ActiveSupport::Cache::MemoryStore.new
      yield
    ensure
      Rails.cache = saved
    end

    # Reading the deploy files fails the test, or whoever rescues it.
    def no_git
      original = Deployments::Desired.instance_method(:hosts)
      Deployments::Desired.define_method(:hosts) { raise "read the deploy files" }
      yield
    ensure
      Deployments::Desired.define_method(:hosts, original)
    end
end
