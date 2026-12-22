# Tells Pedant what this host runs, every INTERVAL seconds (Pedant ADR 0046).
#
# It asks Docker for its containers and its images, picks out the fields below,
# and pushes them to a push monitor whose reports: names this host. What isn't
# picked out, such as a command line or a label, never leaves the host. An
# environment never even reaches this script: Docker's lists don't have one,
# and the socket it's given answers nothing but those lists (compose.yaml).
#
# Only Ruby's standard library, so it runs on the plain ruby image.
#
#   PEDANT_URL    http://pedant, without /api/push
#   PEDANT_TOKEN  the push monitor's token. Never printed: it's the credential
#   DOCKER_SOCKET /run/reporter/docker.sock
#   INTERVAL      60
require "json"
require "net/http"
require "openssl"
require "socket"
require "uri"

class FleetReporter
  # Docker gave no usable answer.
  class DockerFailed < StandardError; end

  # A container's labels that Pedant wants, and what it calls them.
  LABELS = {
    "project" => "com.docker.compose.project",
    "service" => "com.docker.compose.service",
    "version" => "org.opencontainers.image.version",
    "revision" => "org.opencontainers.image.revision",
    "deployment" => "cd.doco.deployment.name",
    "deployed_sha" => "cd.doco.deployment.target.sha",
    "deployed_from" => "cd.doco.source.name"
  }.freeze
  # A container `docker compose run` made, which isn't one of the stack's.
  ONE_OFF = "com.docker.compose.oneoff"

  ATTEMPTS = 3
  TIMEOUT = 20

  def self.from_env(env = ENV)
    missing = %w[ PEDANT_URL PEDANT_TOKEN ].select { |name| env[name].to_s.strip.empty? }
    abort "#{missing.join(" and ")} must be set" if missing.any?

    new(url: env["PEDANT_URL"].strip, token: env["PEDANT_TOKEN"].strip,
      docker_socket: env.fetch("DOCKER_SOCKET", "/run/reporter/docker.sock"), interval: Integer(env.fetch("INTERVAL", "60"), 10))
  end

  def initialize(url:, token:, docker_socket:, interval: 60, retry_after: 2)
    @url, @token, @docker_socket = URI(url.chomp("/")), token, docker_socket
    @interval, @retry_after = interval, retry_after
  end

  def run
    log "Reporting to #{@url.host} every #{@interval} seconds"
    loop do
      push_report
      sleep @interval
    end
  end

  # Silence would be noticed too, a few minutes later and with no reason.
  def push_report
    push(status: "up", report: report)
  rescue DockerFailed => error
    log error.message
    push(status: "down", msg: error.message)
  end

  def report
    digests = docker("/images/json").to_h { |image| [ image["Id"], Array(image["RepoDigests"]) ] }
    containers = docker("/containers/json?all=1").reject { |container| labels(container)[ONE_OFF] == "True" }
    { architecture: docker("/version")["Arch"], containers: containers.map { |container| fields(container, digests) } }
  end

  private
    def fields(container, digests)
      {
        "name" => Array(container["Names"]).first.to_s.delete_prefix("/"),
        "image" => container["Image"],
        "image_id" => container["ImageID"],
        # What the image was pulled by. Docker writes <none>@<none> for none.
        "digests" => digests.fetch(container["ImageID"], []).reject { |digest| digest.include?("<none>") },
        "state" => container["State"],
        "status" => container["Status"],
        "created_at" => container["Created"]
      }.merge(LABELS.transform_values { |label| labels(container)[label] }).compact
    end

    def labels(container) = container["Labels"] || {}

    # A few tries: the proxy may still be starting.
    def docker(path)
      attempt = 0
      begin
        attempt += 1
        ask_docker(path)
      rescue DockerFailed
        raise if attempt >= ATTEMPTS
        sleep @retry_after
        retry
      end
    end

    # HTTP/1.0, so the answer comes whole and the connection closes after it.
    def ask_docker(path)
      answer = UNIXSocket.open(@docker_socket) do |socket|
        socket.timeout = TIMEOUT
        socket.write("GET #{path} HTTP/1.0\r\nHost: docker\r\n\r\n")
        socket.read.to_s
      end
      head, body = answer.force_encoding(Encoding::UTF_8).split("\r\n\r\n", 2)
      status = head.to_s[/\AHTTP\/\S+ (\d+)/, 1]
      raise DockerFailed, "Docker answered #{status || "nothing"} to #{path}" unless status == "200"

      JSON.parse(body)
    rescue SystemCallError, IOError, JSON::ParserError => error
      raise DockerFailed, "Docker didn't answer #{path}: #{error.class}"
    end

    # The path has the token in it, so no message here names the path.
    def push(fields)
      response = Net::HTTP.start(@url.host, @url.port, use_ssl: @url.scheme == "https", open_timeout: TIMEOUT, read_timeout: TIMEOUT) do |http|
        http.post("#{@url.path}/api/push/#{@token}", JSON.generate(fields), "Content-Type" => "application/json")
      end
      log "Pedant answered #{response.code}: #{response.body.to_s[0, 200]}" unless response.is_a?(Net::HTTPSuccess)
    rescue SystemCallError, IOError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError, Net::ProtocolError => error
      log "Couldn't reach Pedant: #{error.class}"
    end

    def log(message) = warn(message)
end

FleetReporter.from_env.run if $PROGRAM_NAME == __FILE__
