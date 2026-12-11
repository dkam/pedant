require "test_helper"
require Rails.root.join("reporter/report").to_s

# The script each host runs (ADR 0046), against a Docker socket that answers
# as the proxy in reporter/compose.yaml does.
class FleetReporterTest < ActionDispatch::IntegrationTest
  SPOOL_DIGEST = "ghcr.io/dkam/spool@sha256:ceb5db9654b84c3945da931d67b3c137a04c093d8ab23f605bce5a558690200b"
  IMAGES = [
    { "Id" => "sha256:aaa", "RepoTags" => [ "ghcr.io/dkam/spool:v0.11.5" ], "RepoDigests" => [ SPOOL_DIGEST ] },
    { "Id" => "sha256:bbb", "RepoTags" => [ "built:latest" ], "RepoDigests" => [ "<none>@<none>" ] },
    { "Id" => "sha256:ccc", "RepoTags" => nil, "RepoDigests" => nil }
  ].freeze
  SPOOL = {
    "Id" => "c1", "Names" => [ "/spool-web-1" ], "Image" => "ghcr.io/dkam/spool:v0.11.5", "ImageID" => "sha256:aaa",
    "Command" => "server --password hunter2", "Created" => 1_765_400_000, "State" => "running", "Status" => "Up 5 days (healthy)",
    "Labels" => {
      "com.docker.compose.project" => "spool", "com.docker.compose.service" => "web", "com.docker.compose.oneoff" => "False",
      "org.opencontainers.image.version" => "0.11.5", "org.opencontainers.image.revision" => "0a1b2c3",
      "cd.doco.deployment.name" => "spool", "cd.doco.deployment.target.sha" => "5bd73e6", "cd.doco.source.name" => "Booko/booko-services",
      "traefik.http.middlewares.auth.basicauth.users" => "dan:hunter2"
    },
    "Mounts" => [ { "Source" => "/srv/hunter2" } ]
  }.freeze
  BUILT = { "Id" => "c2", "Names" => [ "/built" ], "Image" => "built", "ImageID" => "sha256:bbb", "Created" => 1, "State" => "exited", "Status" => "Exited (1) 2 hours ago", "Labels" => nil }.freeze
  ONE_OFF = { "Id" => "c3", "Names" => [ "/spool-web-run-1" ], "Image" => "ghcr.io/dkam/spool:v0.11.5", "ImageID" => "sha256:aaa", "State" => "running", "Labels" => { "com.docker.compose.oneoff" => "True" } }.freeze

  setup do
    @dir = Dir.mktmpdir("reporter")
    @socket = File.join(@dir, "d.sock")
    @token, @digest = push_token
    @asked = []
  end

  teardown do
    @server&.close
    @thread&.join(2)
    FileUtils.rm_rf(@dir)
  end

  test "it reports each container's image, digests, state and the labels Pedant wants" do
    docker_answers

    report = reporter.report

    assert_equal "amd64", report[:architecture]
    assert_equal({
      "name" => "spool-web-1", "image" => "ghcr.io/dkam/spool:v0.11.5", "image_id" => "sha256:aaa", "digests" => [ SPOOL_DIGEST ],
      "state" => "running", "status" => "Up 5 days (healthy)", "created_at" => 1_765_400_000,
      "project" => "spool", "service" => "web", "version" => "0.11.5", "revision" => "0a1b2c3",
      "deployment" => "spool", "deployed_sha" => "5bd73e6", "deployed_from" => "Booko/booko-services"
    }, report[:containers].first)
    assert_equal({
      "name" => "built", "image" => "built", "image_id" => "sha256:bbb", "digests" => [], "state" => "exited",
      "status" => "Exited (1) 2 hours ago", "created_at" => 1
    }, report[:containers].last)
  end

  test "a command line, a mount or any other label stays on the host" do
    docker_answers

    assert_no_match(/hunter2/, JSON.generate(reporter.report))
  end

  test "a container docker compose run made isn't reported" do
    docker_answers

    assert_equal %w[ spool-web-1 built ], reporter.report[:containers].map { |container| container["name"] }
  end

  test "it asks Docker only for what the proxy answers" do
    docker_answers
    reporter.report

    allowed = YAML.load_file(Rails.root.join("reporter/compose.yaml"), aliases: true).dig("services", "docker", "command").grep(/-allowGET=/).sole.delete_prefix("-allowGET=")
    assert_equal 3, @asked.size
    @asked.each { |path| assert_match(/\A#{allowed}\z/, path.split("?").first) }
  end

  test "Pedant takes what it pushes" do
    docker_answers
    monitor_source("monitors.yml" => { "hetz01-fleet" => { "push" => @digest, "interval" => "1m", "reports" => "hetz01" } }).sync!
    pushed = nil
    stub_request(:post, "http://pedant.test/api/push/#{@token}").with { |request| pushed = request.body }.to_return(status: 200, body: "{}")

    reporter.push_report
    post "/api/push/#{@token}", params: pushed, headers: { "Content-Type" => "application/json", "REMOTE_ADDR" => TAILNET_ADDRESS }

    assert_response :success
    spool = Deployments::Running.new.host("hetz01").containers.first
    assert_equal [ "spool", "web", "5bd73e6", true ], [ spool.project, spool.service, spool.deployed_sha, spool.running? ]
    assert spool.runs?("ghcr.io/dkam/spool:v0.11.5")
    assert spool.runs?("ghcr.io/dkam/spool:v0.11.5@sha256:ceb5db9654b84c3945da931d67b3c137a04c093d8ab23f605bce5a558690200b")
  end

  test "when Docker refuses or isn't there, it says so rather than going quiet" do
    url = "http://pedant.test/api/push/#{@token}"
    stub_request(:post, url).to_return(status: 200, body: "{}")

    assert_output(nil, /Docker didn't answer \/images\/json: Errno::ENOENT/) { reporter.push_report }
    assert_requested :post, url, body: hash_including("status" => "down", "msg" => "Docker didn't answer /images/json: Errno::ENOENT")

    docker_answers("/images/json" => [ 403, "" ])
    assert_output(nil, /Docker answered 403 to \/images\/json/) { reporter.push_report }
  end

  test "it tries Docker again, since the proxy may still be starting" do
    answers = [ [ 502, "" ], [ 200, IMAGES.to_json ] ]
    docker_answers("/images/json" => -> { answers.shift })

    assert_equal 2, reporter.report[:containers].size
  end

  test "a push that fails is logged without the token, and the next one goes ahead" do
    docker_answers
    url = "http://pedant.test/api/push/#{@token}"

    stub_request(:post, url).to_return(status: 404, body: '{"ok":false,"msg":"Monitor not found or not active."}')
    _out, refused = capture_io { reporter.push_report }
    stub_request(:post, url).to_raise(Errno::ECONNREFUSED)
    _out, unreachable = capture_io { reporter.push_report }

    assert_match(/Pedant answered 404: .*not found/, refused)
    assert_match(/Couldn't reach Pedant: Errno::ECONNREFUSED/, unreachable)
    assert_no_match(/#{@token}/, refused + unreachable)
  end

  test "it won't start without a URL and a token" do
    _out, error = capture_io { assert_raises(SystemExit) { FleetReporter.from_env({ "PEDANT_URL" => "http://pedant.test" }) } }

    assert_match(/PEDANT_TOKEN must be set/, error)
  end

  private
    def reporter = FleetReporter.new(url: "http://pedant.test/", token: @token, docker_socket: @socket, retry_after: 0)

    # A Docker socket. answers: { path => [status, body] }, or a lambda giving
    # that, in place of the usual answer.
    def docker_answers(answers = {})
      usual = { "/version" => { "Version" => "29.10.1", "Arch" => "amd64" }, "/images/json" => IMAGES, "/containers/json" => [ SPOOL, BUILT, ONE_OFF ] }
      @server = UNIXServer.new(@socket)
      @thread = Thread.new do
        loop do
          client = @server.accept
          path = client.gets.to_s.split[1]
          nil until client.gets.to_s.strip.empty?
          @asked << path
          name = path.split("?").first
          answer = answers[name] || [ 200, usual.fetch(name).to_json ]
          status, body = answer.respond_to?(:call) ? answer.call : answer
          client.write("HTTP/1.0 #{status} Answer\r\nContent-Type: application/json\r\n\r\n#{body}")
          client.close
        end
      rescue IOError, SystemCallError
        # The test is over, and closed the server.
      end
    end
end
