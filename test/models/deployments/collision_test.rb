require "test_helper"

# A stack name declared more than once for a host is alerted once when it
# appears and once when it's gone (ADR 0044).
class Deployments::CollisionTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  def shelflife_files(name = "shelflife")
    {
      ".doco-cd.hetz01.yml" => "name: #{name}\nworking_dir: hetz01/shelflife\n",
      "hetz01/shelflife/compose.yaml" => compose_file(web: "ghcr.io/getshelflife/shelflife:1")
    }
  end

  def recommit(source, files)
    files.each { |relative, content| File.write(File.join(source.path, relative), content) }
    git_commit_all(source.path)
    source.sync!
  end

  setup do
    @booko = git_source(shelflife_files)
    @shelflife = git_source(shelflife_files, "shelflife-infra")
  end

  test "a stack declared for the same host in two sources is alerted once, naming both files" do
    ntfy_channel!

    assert_enqueued_jobs 1, only: DeliverAlertJob do
      Deployments::Collision.check!
    end

    collision = Deployments::Collision.sole
    assert_equal [ "hetz01", "name", "shelflife" ], collision.identity
    assert_equal [ "booko-services .doco-cd.hetz01.yml", "shelflife-infra .doco-cd.hetz01.yml" ], collision.claimants
    alert = collision.alerts.sole
    assert_equal [ "collision", "hetz01: shelflife is declared twice" ], [ alert.kind, alert.title ]
    assert_equal "Declared in booko-services .doco-cd.hetz01.yml and shelflife-infra .doco-cd.hetz01.yml. Each one that " \
      "deploys recreates the running shelflife project to its own compose files, so the last to deploy wins.", alert.message

    assert_no_difference(-> { Alert.count }) { 3.times { Deployments::Collision.check! } }
  end

  test "it's alerted as fixed once no two files declare it" do
    Deployments::Collision.check!

    travel 2.hours + 5.minutes
    recommit(@shelflife, shelflife_files("shelflife-web"))
    assert_difference(-> { Alert.count }, 1) { Deployments::Collision.check! }

    collision = Deployments::Collision.sole
    assert_equal Time.current, collision.resolved_at
    alert = Alert.last
    assert_equal [ "collision_resolved", collision ], [ alert.kind, alert.collision ]
    assert_equal "hetz01: shelflife is no longer declared more than once", alert.title
    assert_equal "It was for 2 hours and 5 minutes.", alert.message

    assert_no_difference(-> { Alert.count }) { Deployments::Collision.check! }
  end

  test "one that comes back is a new collision, alerted again" do
    Deployments::Collision.check!
    recommit(@shelflife, shelflife_files("shelflife-web"))
    Deployments::Collision.check!

    recommit(@shelflife, shelflife_files)
    assert_difference(-> { Alert.where(kind: "collision").count }, 1) { Deployments::Collision.check! }

    assert_equal 2, Deployments::Collision.count
    assert_equal 1, Deployments::Collision.unresolved.count
  end

  test "it isn't resolved while a source's deploy files can't be read" do
    Deployments::Collision.check!
    @shelflife.update!(commit_sha: "0" * 40)

    assert_no_difference(-> { Alert.count }) { Deployments::Collision.check! }
    assert_nil Deployments::Collision.sole.resolved_at

    @shelflife.sync!
    assert_no_difference(-> { Alert.count }) { Deployments::Collision.check! }
  end

  # doco-cd doesn't deploy a file it can't read, so the clash still runs.
  test "it isn't resolved while the host's deploy file has a problem, and one on another host doesn't hold it back" do
    Deployments::Collision.check!
    git_source({ ".doco-cd.grab01.yml" => "name: [ unclosed\n" }, "koti-stacks")

    recommit(@shelflife, ".doco-cd.hetz01.yml" => "name: [ unclosed\n")
    assert_no_difference(-> { Alert.count }) { Deployments::Collision.check! }
    assert_nil Deployments::Collision.sole.resolved_at

    recommit(@shelflife, shelflife_files("shelflife-web"))
    assert_difference(-> { Alert.where(kind: "collision_resolved").count }, 1) { Deployments::Collision.check! }
  end

  test "two checks that both find it gone alert it fixed once" do
    Deployments::Collision.check!
    recommit(@shelflife, shelflife_files("shelflife-web"))
    first, second = Deployments::Collision.find(Deployments::Collision.sole.id), Deployments::Collision.sole

    first.resolve!(Time.current)
    second.resolve!(Time.current)

    assert_equal 1, Alert.where(kind: "collision_resolved").count
  end

  test "one fixed within a minute says so" do
    Deployments::Collision.check!
    travel 20.seconds
    recommit(@shelflife, shelflife_files("shelflife-web"))
    Deployments::Collision.check!

    assert_equal "It was for under a minute.", Alert.last.message
  end

  test "a source that isn't a git checkout doesn't hold back a fix" do
    Deployments::Collision.check!
    monitor_source("monitors.yml" => {}).sync!

    recommit(@shelflife, shelflife_files("shelflife-web"))

    assert_difference(-> { Alert.where(kind: "collision_resolved").count }, 1) { Deployments::Collision.check! }
  end

  test "a third file declaring it updates the open collision without alerting again" do
    Deployments::Collision.check!
    git_source(shelflife_files, "koti-stacks")

    assert_no_difference(-> { Alert.count }) { Deployments::Collision.check! }
    assert_equal 3, Deployments::Collision.sole.claimants.size
  end

  test "a name declared twice in one file is a collision too" do
    recommit(@shelflife, shelflife_files("shelflife-web"))
    recommit(@booko, ".doco-cd.hetz01.yml" => "name: shelflife\nworking_dir: hetz01/shelflife\n---\nname: shelflife\nworking_dir: hetz01/shelflife\n")

    Deployments::Collision.check!

    assert_match "Declared in booko-services .doco-cd.hetz01.yml (twice).", Alert.sole.message
  end

  test "the same name on different hosts isn't a collision" do
    recommit(@shelflife, ".doco-cd.hetz02.yml" => "name: shelflife\nworking_dir: hetz01/shelflife\n")
    File.delete(File.join(@shelflife.path, ".doco-cd.hetz01.yml"))
    recommit(@shelflife, {})

    Deployments::Collision.check!

    assert_empty Deployments::Collision.all
  end

  test "a port two stacks publish is alerted as a collision of its own, with the stacks that publish it" do
    recommit(@shelflife, shelflife_files("shelflife-web"))
    recommit(@booko, "hetz01/shelflife/compose.yaml" => "services:\n  web:\n    image: app:1\n    ports: [ \"3000:3000\" ]\n")
    recommit(@shelflife, "hetz01/shelflife/compose.yaml" => "services:\n  web:\n    image: app:1\n    ports: [ \"127.0.0.1:3000:3000\" ]\n")

    Deployments::Collision.check!

    collision = Deployments::Collision.sole
    assert_equal [ "hetz01", "port", "3000/tcp" ], collision.identity
    assert_equal "hetz01: port 3000/tcp is published twice", Alert.sole.title
    assert_match "Published by booko-services hetz01/shelflife (web, 3000/tcp) and shelflife-infra hetz01/shelflife (web, 127.0.0.1:3000/tcp).",
      Alert.sole.message

    recommit(@shelflife, "hetz01/shelflife/compose.yaml" => "services:\n  web:\n    image: app:1\n    ports: [ \"127.0.0.1:3001:3000\" ]\n")
    Deployments::Collision.check!

    assert_equal "hetz01: port 3000/tcp is no longer published more than once", Alert.last.title
  end

  test "the job runs the check" do
    Deployments::CheckCollisionsJob.perform_now

    assert_equal 1, Deployments::Collision.count
  end
end
