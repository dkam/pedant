require "test_helper"

# Asking a registry over HTTPS, with no account (ADR 0051).
class ImageTag::RegistryTest < ActiveSupport::TestCase
  DIGEST = "sha256:#{"ab" * 32}"

  def registry(repository = "ghcr.io/dkam/spool") = ImageTag::Registry.new(repository)
  def manifest(tag = "v1.0.0", base = "https://ghcr.io/v2/dkam/spool") = "#{base}/manifests/#{tag}"
  def said(&) = assert_raises(ImageTag::Registry::Error, &).message

  test "a tag's digest comes from the manifest's headers, asking for an index first" do
    stub_request(:head, manifest).to_return(headers: { "Docker-Content-Digest" => DIGEST })

    assert_equal DIGEST, registry.digest("v1.0.0")
    assert_requested(:head, manifest) { |request| request.headers["Accept"].start_with?("application/vnd.oci.image.index.v1+json") }
  end

  test "Docker Hub is asked at its registry's own address" do
    hub = manifest("8.6.3", "https://registry-1.docker.io/v2/library/redis")
    stub_request(:head, hub).to_return(headers: { "Docker-Content-Digest" => DIGEST })

    assert_equal DIGEST, registry("docker.io/library/redis").digest("8.6.3")
  end

  test "a registry that wants a token is asked for one, once" do
    stub_request(:any, /ghcr\.io\/v2/).to_return(status: 401, headers: { "WWW-Authenticate" => 'Bearer realm="https://ghcr.io/token",service="ghcr.io",scope="repository:dkam/spool:pull"' })
    token = stub_request(:get, "https://ghcr.io/token").with(query: { service: "ghcr.io", scope: "repository:dkam/spool:pull" }).to_return(body: { token: "anyone" }.to_json)
    with_token = { headers: { "Authorization" => "Bearer anyone" } }
    stub_request(:head, manifest).with(**with_token).to_return(headers: { "Docker-Content-Digest" => DIGEST })
    stub_request(:get, "https://ghcr.io/v2/dkam/spool/tags/list?n=1000").with(**with_token).to_return(body: { tags: %w[ v1.0.0 ] }.to_json)

    asked = registry
    assert_equal DIGEST, asked.digest("v1.0.0")
    assert_equal %w[ v1.0.0 ], asked.tags
    assert_requested token, times: 1
  end

  test "Gitea offers Basic after Bearer in one header, and the token comes from Bearer's realm" do
    base = "https://git.example.test/v2/booko/shopo"
    stub_request(:head, manifest("v1", base)).to_return(status: 401, headers: {
      "WWW-Authenticate" => 'Bearer realm="https://git.example.test/v2/token",service="container_registry",scope="*",Basic realm="Gitea Container Registry"' })
    stub_request(:get, "https://git.example.test/v2/token").with(query: hash_including({})).to_return(status: 401)

    assert_equal "git.example.test wants a sign-in for it", said { registry("git.example.test/booko/shopo").digest("v1") }
  end

  test "a token is never asked for over plain HTTP, nor one sent that isn't a token" do
    stub_request(:head, manifest).to_return(status: 401, headers: { "WWW-Authenticate" => 'Bearer realm="http://ghcr.io/token"' })
    assert_match "wants a sign-in", said { registry.digest("v1.0.0") }

    stub_request(:head, manifest).to_return(status: 401, headers: { "WWW-Authenticate" => 'Bearer realm="https://ghcr.io/token"' })
    stub_request(:get, "https://ghcr.io/token?scope=repository:dkam/spool:pull").to_return(body: { token: "a\r\nX-Other: b" }.to_json)
    assert_match "wants a sign-in", said { registry.digest("v1.0.0") }
  end

  test "every page of tags is read, from the same registry whatever the link says" do
    list = "https://ghcr.io/v2/dkam/spool/tags/list"
    stub_request(:get, "#{list}?n=1000").to_return(body: { tags: %w[ a b ] }.to_json, headers: { "Link" => '</v2/dkam/spool/tags/list?last=b&n=1000>; rel="next"' })
    stub_request(:get, "#{list}?last=b&n=1000").to_return(body: { tags: [ "c", 5 ] }.to_json, headers: { "Link" => '<https://elsewhere.example/v2/dkam/spool/tags/list?last=c>; rel="next"' })
    stub_request(:get, "#{list}?last=c").to_return(body: { tags: nil }.to_json)

    assert_equal %w[ a b c ], registry.tags
  end

  test "a list that never ends is given up on" do
    stub_request(:get, /tags\/list/).to_return(body: { tags: %w[ a ] }.to_json, headers: { "Link" => '</v2/dkam/spool/tags/list?last=a>; rel="next"' })

    assert_match "more than 40 pages", said { registry.tags }
  end

  test "what goes wrong is said in words, with no address or token" do
    { 404 => "ghcr.io doesn't have it", 429 => "ghcr.io is limiting requests", 403 => "ghcr.io wants a sign-in for it", 503 => "ghcr.io answered HTTP 503" }.each do |status, words|
      stub_request(:head, manifest).to_return(status: status)
      assert_equal words, said { registry.digest("v1.0.0") }
    end

    stub_request(:head, manifest).to_return(status: 200)
    assert_equal "ghcr.io gave no digest for it", said { registry.digest("v1.0.0") }
    stub_request(:head, manifest).to_timeout
    assert_equal "ghcr.io didn't answer within 10s", said { registry.digest("v1.0.0") }
    stub_request(:head, manifest).to_raise(SocketError.new("getaddrinfo: nope"))
    assert_equal "Couldn't reach ghcr.io (SocketError)", said { registry.digest("v1.0.0") }
    stub_request(:get, /tags\/list/).to_return(body: "<html>")
    assert_equal "ghcr.io answered with something that isn't JSON", said { registry.tags }
    stub_request(:get, /tags\/list/).to_return(body: "x" * (5.megabytes + 1))
    assert_equal "ghcr.io answered with more than 5 MB", said { registry.tags }
  end
end
