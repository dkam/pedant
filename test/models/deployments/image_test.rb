require "test_helper"

class Deployments::ImageTest < ActiveSupport::TestCase
  def same?(one, other) = Deployments::Image.parse(one) == Deployments::Image.parse(other)

  test "an image's registry and tag are filled in as Docker does" do
    assert same?("redis", "docker.io/library/redis:latest")
    assert same?("redis:8", "docker.io/redis:8")
    assert same?("redis:8", "index.docker.io/library/redis:8")
    assert same?("getmeili/meilisearch:v1.18", "docker.io/getmeili/meilisearch:v1.18")
    assert_not same?("getmeili/meilisearch:v1.18", "ghcr.io/getmeili/meilisearch:v1.18")
  end

  test "a registry's port isn't a tag" do
    image = Deployments::Image.parse("localhost:5000/app")

    assert_equal [ "localhost:5000/app", "latest", nil ], [ image.repository, image.tag, image.digest ]
    assert_equal "v2", Deployments::Image.parse("localhost:5000/app:v2").tag
  end

  test "a digest is kept, and stands in for a tag" do
    assert_equal [ "8", "sha256:abc" ], Deployments::Image.parse("redis:8@sha256:abc").then { |image| [ image.tag, image.digest ] }
    assert_equal [ nil, "sha256:abc" ], Deployments::Image.parse("redis@sha256:abc").then { |image| [ image.tag, image.digest ] }
  end

  test "an image's id isn't a reference" do
    assert_nil Deployments::Image.parse("sha256:5c1b8955c72c")
    assert_nil Deployments::Image.parse(nil)
    assert_nil Deployments::Image.parse("")
  end
end
