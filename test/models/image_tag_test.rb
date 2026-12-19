require "test_helper"

# Which tags are asked about, and when (ADR 0051).
class ImageTagTest < ActiveSupport::TestCase
  OLD, NEW = "sha256:#{"a" * 64}", "sha256:#{"b" * 64}"

  test "each tag that runs is asked about once, its repository's tags are listed once, and the rest are forgotten" do
    runs container("one", "web", "ghost:6.44.1-alpine", digests: [ "ghost@#{OLD}" ]), container("two", "web", "ghost:6.44.1-alpine", digests: [ "ghost@#{OLD}" ]),
      container("three", "web", "ghost:6.56.0-alpine@#{OLD}", digests: [ "ghost@#{OLD}" ])
    ImageTag.create!(repository: "docker.io/library/ghost", tag: "5.0.0-alpine")
    head = stub_request(:head, %r{registry-1\.docker\.io/v2/library/ghost/manifests/6\.\d+\.\d-alpine}).to_return(headers: { "Docker-Content-Digest" => NEW })
    list = stub_request(:get, "https://registry-1.docker.io/v2/library/ghost/tags/list?n=1000").to_return(body: { tags: %w[ 6.44.1-alpine 6.84.0-alpine 7.0.0-alpine ] }.to_json)

    ImageTag.refresh

    assert_equal [ [ "6.44.1-alpine", NEW, "6.84.0-alpine", "7.0.0-alpine" ], [ "6.56.0-alpine", NEW, "6.84.0-alpine", "7.0.0-alpine" ] ],
      ImageTag.order(:tag).pluck(:tag, :digest, :newest_tag, :newest_major_tag)
    assert_requested head, times: 2
    assert_requested list, times: 1
  end

  test "nothing is asked about an image that was built on its host, has no tag, or doesn't run" do
    runs container("built", "web", "tinyproxy-tinyproxy", digests: []), container("untagged", "web", "n0computer/iroh-relay@#{OLD}", digests: [ "n0computer/iroh-relay@#{OLD}" ]),
      container("stopped", "web", "redis:8.6.3", digests: [ "redis@#{OLD}" ], state: "exited")

    ImageTag.refresh

    assert_empty ImageTag.all
  end

  test "a tag that isn't a release has only its digest asked for" do
    runs container("caddy", "caddy", "caddy:2-alpine", digests: [ "caddy@#{OLD}" ])
    stub_request(:head, "https://registry-1.docker.io/v2/library/caddy/manifests/2-alpine").to_return(headers: { "Docker-Content-Digest" => NEW })

    ImageTag.refresh

    assert_equal [ NEW, nil, nil ], ImageTag.sole.attributes.values_at("digest", "newest_tag", "check_error")
  end

  test "a tag is asked about once a day, and sooner after a failure, which keeps the last answer" do
    runs container("caddy", "caddy", "caddy:2-alpine", digests: [ "caddy@#{OLD}" ])
    head = stub_request(:head, /manifests/).to_return({ headers: { "Docker-Content-Digest" => NEW } }, { status: 503 }, { headers: { "Docker-Content-Digest" => OLD } })

    ImageTag.refresh
    travel 23.hours
    ImageTag.refresh
    assert_requested head, times: 1

    travel 2.hours
    ImageTag.refresh
    assert_requested head, times: 2
    tag = ImageTag.sole
    assert_equal [ NEW, "docker.io answered HTTP 503" ], [ tag.digest, tag.check_error ]
    assert_predicate tag, :answered?

    travel 2.hours
    ImageTag.refresh
    assert_requested head, times: 2
    travel 2.hours
    ImageTag.refresh
    assert_equal [ OLD, nil ], [ tag.reload.digest, tag.check_error ]
  end

  test "Pedant's own tag is asked about every hour, so a newer Pedant shows soon" do
    runs container("caddy", "caddy", "caddy:2-alpine", digests: [ "caddy@#{OLD}" ])
    caddy = stub_request(:head, %r{/library/caddy/manifests/}).to_return(headers: { "Docker-Content-Digest" => OLD })
    pedant = stub_request(:head, %r{/dkam/pedant/manifests/}).to_return(headers: { "Docker-Content-Digest" => OLD })
    stub_request(:get, %r{/dkam/pedant/tags/list}).to_return(body: { tags: %w[ v0.21.0 v0.22.0 ] }.to_json)

    with_revision do
      pedant_runs "dkam/pedant:v0.21.0", OLD
      ImageTag.refresh
      travel 61.minutes
      pedant_runs "dkam/pedant:v0.21.0", OLD
      ImageTag.refresh
    end

    assert_requested pedant, times: 2
    assert_requested caddy, times: 1
    assert_equal "v0.22.0", ImageTag.find_by!(repository: "docker.io/dkam/pedant").newest_tag
  end

  test "while Pedant is offline nothing is asked, and no registry is blamed" do
    runs container("caddy", "caddy", "caddy:2-alpine", digests: [ "caddy@#{OLD}" ])
    pedant_offline!

    ImageTag.refresh

    assert_equal [ nil, nil ], [ ImageTag.sole.attempted_at, ImageTag.sole.check_error ]
  end

  private
    def runs(*containers) = host_reports("hetz01", containers)
end
