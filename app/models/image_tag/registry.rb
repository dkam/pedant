require "net/http"

# One repository in an image registry, asked over HTTPS with no account (ADR
# 0051). It asks for a manifest's headers and for the list of tags, and never
# for an image. Docker Hub doesn't count either against its pull limit.
#
# What a registry answers is untrusted: it's read up to a limit, and the token
# it hands out goes only to that registry.
class ImageTag::Registry
  # What to say in check_error: a sentence with no address or token in it.
  class Error < StandardError; end

  TIMEOUT = 10
  MAX_BODY = 5.megabytes
  MAX_PAGES = 40
  PAGE = 1000
  # An index first, since that's the digest an image is pulled by.
  MANIFESTS = %w[
    application/vnd.oci.image.index.v1+json application/vnd.docker.distribution.manifest.list.v2+json
    application/vnd.oci.image.manifest.v1+json application/vnd.docker.distribution.manifest.v2+json
  ].join(", ").freeze

  # repository is as Deployments::Image writes it, with its registry.
  def initialize(repository)
    @registry, @name = repository.split("/", 2)
  end

  # The digest the tag points to now.
  def digest(tag)
    response, _body = ask(Net::HTTP::Head, "/v2/#{@name}/manifests/#{tag}", "Accept" => MANIFESTS)
    response["Docker-Content-Digest"].to_s[/\Asha256:\h{64}\z/] || raise(Error, "#{@registry} gave no digest for it")
  end

  # Every tag, kept for the repository's other tags.
  def tags
    @tags ||= begin
      tags, path, pages = [], "/v2/#{@name}/tags/list?n=#{PAGE}", 0
      while path
        raise Error, "#{@registry} lists more than #{MAX_PAGES} pages of tags" if (pages += 1) > MAX_PAGES

        response, body = ask(Net::HTTP::Get, path)
        found = parse(body)["tags"]
        tags.concat(found.grep(String)) if found.is_a?(Array)
        path = next_page(response)
      end
      tags
    end
  end

  private
    # Docker Hub's registry isn't at the name its images carry.
    def host = @registry == "docker.io" ? "registry-1.docker.io" : @registry

    # A registry that wants a token says where to get one, even for an image
    # anyone may pull.
    def ask(method, path, headers = {})
      response, body = request(method, "https://#{host}#{path}", headers.merge(authorization))
      if response.code == "401" && @token.nil?
        @token = token_for(response["WWW-Authenticate"])
        response, body = request(method, "https://#{host}#{path}", headers.merge(authorization))
      end
      check(response)
      [ response, body ]
    end

    def authorization = @token ? { "Authorization" => "Bearer #{@token}" } : {}

    def token_for(challenge)
      realm, service = bearer(challenge).values_at("realm", "service")
      raise Error, refused unless realm&.start_with?("https://")

      query = URI.encode_www_form({ service: service, scope: "repository:#{@name}:pull" }.compact)
      response, body = request(Net::HTTP::Get, "#{realm}?#{query}")
      check(response)
      answer = parse(body)
      token = answer["token"] || answer["access_token"]
      token.is_a?(String) && token.match?(/\A[!-~]+\z/) ? token : raise(Error, refused)
    end

    # The Bearer part of a WWW-Authenticate header. Gitea's offers Basic after
    # it, with a realm of its own, so the first of each name is the one.
    def bearer(challenge)
      challenge.to_s[/\bBearer\s+(.*)/im, 1].to_s.scan(/(\w+)="([^"]*)"/).each_with_object({}) { |(name, value), found| found[name.downcase] ||= value }
    end

    # Only its path: the next page is the same registry's.
    def next_page(response)
      link = response["Link"].to_s[/<([^>]+)>\s*;\s*rel="?next"?/i, 1]
      URI.join("https://#{host}", link).request_uri if link
    rescue URI::Error
      raise Error, "#{@registry} gave a next page that isn't an address"
    end

    def check(response)
      case response.code
      when "200" then nil
      when "401", "403" then raise Error, refused
      when "404" then raise Error, "#{@registry} doesn't have it"
      when "429" then raise Error, "#{@registry} is limiting requests"
      else raise Error, "#{@registry} answered HTTP #{response.code}"
      end
    end

    def refused = "#{@registry} wants a sign-in for it"

    def request(method, address, headers = {})
      uri, body = URI(address), +""
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: true,
          open_timeout: TIMEOUT, read_timeout: TIMEOUT, write_timeout: TIMEOUT, ssl_timeout: TIMEOUT) do |http|
        http.request(method.new(uri, { "User-Agent" => "Pedant/#{Pedant::VERSION}" }.merge(headers))) do |answer|
          answer.read_body do |chunk|
            body << chunk
            raise Error, "#{@registry} answered with more than #{MAX_BODY / 1.megabyte} MB" if body.bytesize > MAX_BODY
          end
        end
      end
      [ response, body ]
    rescue Timeout::Error
      raise Error, "#{@registry} didn't answer within #{TIMEOUT}s"
    rescue SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError, Net::HTTPBadResponse, Net::ProtocolError, URI::Error => error
      raise Error, "Couldn't reach #{@registry} (#{error.class.name})"
    end

    def parse(body)
      answer = JSON.parse(body)
      answer.is_a?(Hash) ? answer : {}
    rescue JSON::ParserError
      raise Error, "#{@registry} answered with something that isn't JSON"
    end
end
