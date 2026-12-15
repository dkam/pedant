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

  private
    def answered(name, tag, **answer)
      repository = name.include?("/") ? name : "docker.io/library/#{name}"
      ImageTag.create!({ repository: repository, tag: tag, checked_at: Time.current, attempted_at: Time.current }.merge(answer))
    end

    def update_for(image, running: [ OLD ]) = Readout::Updates.new.for(running.map { |digest| running(image, digest) })

    def running(image, digest, state: "running")
      Deployments::Running::Container.new(**Deployments::Running::Container.members.index_with(nil), image: image, state: state, digests: [ ("repo@#{digest}" if digest) ].compact)
    end
end
