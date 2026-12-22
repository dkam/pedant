require "test_helper"

# A stack's compose files, read as compose reads them, and what the stack
# claims on its host (ADR 0044).
class Deployments::ComposeTest < ActiveSupport::TestCase
  # A Compose over these files, committed in a source: the first file is
  # compose.yaml unless the paths say otherwise.
  # options: paths, and Compose's own profiles and variables. A hash, so a
  # braceless hash of files isn't taken for keywords.
  def compose(files, options = {})
    source = git_source(files)
    Deployments::Compose.new(source.checkout, source.commit_sha, options.fetch(:paths, [ "compose.yaml" ]), **options.except(:paths))
  end

  def claims(compose) = compose.claims.map { |claim| [ claim.kind, claim.value.to_s, claim.service ] }

  def bindings(compose) = compose.claims.select { |claim| claim.kind == "port" }.map(&:value)

  def ports_file(ports) = { "services" => { "web" => { "image" => "app:1", "ports" => ports } } }.to_yaml

  test "a stack claims its container names, published ports, and the volumes and networks it names and creates" do
    compose = compose("compose.yaml" => <<~YAML)
      services:
        web:
          image: app:1
          container_name: app-web
          ports: [ "8080:80", "127.0.0.1:9090:90", "53:53/udp", "3000", "127.0.0.1::4000" ]
          volumes: [ "data:/data", "cache:/cache", "shared:/backups" ]
        worker:
          image: app:1
          ports:
            - target: 81
              published: "8081"
              host_ip: 10.0.0.1
            - target: 82
          networks: [ default, internal ]
      volumes:
        data:
          name: app-data
        cache: {}
        shared:
          name: backups
          external: true
      networks:
        default:
          name: caddy
          external: true
        internal:
          name: app-internal
    YAML

    assert_equal [
      [ "container_name", "app-web", "web" ],
      [ "port", "8080/tcp", "web" ], [ "port", "9090/tcp", "web" ], [ "port", "53/udp", "web" ],
      [ "port", "8081/tcp", "worker" ],
      [ "volume", "app-data", nil ], [ "network", "app-internal", nil ]
    ], claims(compose)
    assert_equal [ nil, "127.0.0.1", nil, "10.0.0.1" ], bindings(compose).map(&:ip)
  end

  # Compose is YAML 1.2. Psych reads 22:22 as a base-60 number, 80520.
  test "an unquoted port mapping is read as compose reads it, not as a base-60 number" do
    compose = compose("compose.yaml" => "services:\n  gitea:\n    image: gitea:1\n    ports:\n      - 22:22\n      - 2222:22\n")

    assert_equal [ [ "port", "22/tcp", "gitea" ], [ "port", "2222/tcp", "gitea" ] ], claims(compose)
  end

  test "a port range and an IPv6 address are read" do
    compose = compose("compose.yaml" => ports_file([ "5000-5010:5000-5010", "[::1]:6001:6001", "::1:6002:6002/UDP" ]))

    assert_equal [ [ 5000, 5010, nil, "tcp" ], [ 6001, 6001, "::1", "tcp" ], [ 6002, 6002, "::1", "udp" ] ],
      bindings(compose).map { |binding| [ binding.from, binding.to, binding.ip, binding.protocol ] }
  end

  test "a port that isn't a port is left out" do
    compose = compose("compose.yaml" => ports_file([ "0:80", "70000:80", "http:80", "8080-8070:80" ]))

    assert_empty compose.claims
  end

  test "an override file's ports are added to the first file's, and its container_name overrides" do
    compose = compose({
      "compose.yaml" => "services:\n  web:\n    image: app:1\n    container_name: app\n    ports: [ \"8080:80\" ]\n",
      "compose.prod.yaml" => "services:\n  web:\n    container_name: app-prod\n    ports: [ \"8080:80\", \"8443:443\" ]\n"
    }, paths: %w[ compose.yaml compose.prod.yaml ])

    assert_equal [ [ "container_name", "app-prod", "web" ], [ "port", "8080/tcp", "web" ], [ "port", "8443/tcp", "web" ] ], claims(compose)
  end

  test "a volume or network no service it starts uses isn't claimed, as compose doesn't create it" do
    compose = compose("compose.yaml" => <<~YAML)
      services:
        web:
          image: app:1
          volumes:
            - ./config:/config
            - /srv/media:/media
            - type: volume
              source: data
              target: /data
            - type: bind
              source: logs
              target: /logs
          networks:
            front: { aliases: [ web ] }
        host:
          image: app:1
          network_mode: host
        debug:
          image: app:1
          profiles: [ debug ]
          volumes: [ "scratch:/scratch" ]
          networks: [ debugging ]
      volumes:
        data: { name: app-data }
        logs: { name: app-logs }
        scratch: { name: app-scratch }
        spare: { name: app-spare }
      networks:
        default: { name: app-default }
        front: { name: app-front }
        debugging: { name: app-debug }
    YAML

    assert_equal [ [ "volume", "app-data", nil ], [ "network", "app-front", nil ] ], claims(compose)
  end

  test "a service that names no networks joins the default one" do
    compose = compose("compose.yaml" => "services:\n  web:\n    image: app:1\nnetworks:\n  default:\n    name: caddy\n")

    assert_equal [ [ "network", "caddy", nil ] ], claims(compose)
  end

  test "an override file's !override replaces the earlier ports, and !reset removes a setting" do
    compose = compose({
      "compose.yaml" => <<~YAML,
        services:
          web:
            image: app:1
            container_name: app
            ports: [ "8080:80" ]
            volumes: [ "data:/data" ]
          worker:
            image: app:1
            ports: [ "9000:9000" ]
        volumes:
          data: { name: app-data }
      YAML
      "compose.prod.yaml" => <<~YAML
        services:
          web:
            container_name: !reset null
            ports: !override [ "8081:80" ]
          worker:
            ports: !reset []
        volumes:
          data: !reset
      YAML
    }, paths: %w[ compose.yaml compose.prod.yaml ])

    assert_equal [ [ "port", "8081/tcp", "web" ] ], claims(compose)
  end

  test "a variable is filled in from what the stack's variables say, and the variables are read only once one is used" do
    variables = Deployments::Variables.new.tap { |known| known.set("PORT", "8080") }
    asked = 0
    compose = compose({ "compose.yaml" => ports_file([ "${PORT}:80", "${OTHER}:81" ]) },
      variables: -> { asked += 1 and variables })

    assert_equal [ [ "port", "8080/tcp", "web" ] ], claims(compose)
    assert_equal 1, asked

    plain = compose({ "compose.yaml" => ports_file([ "8080:80" ]) }, variables: -> { raise "not needed" })
    assert_equal [ [ "port", "8080/tcp", "web" ] ], claims(plain)
  end

  test "a service in a profile the stack doesn't enable is left out, with what it claims" do
    file = "services:\n  web:\n    image: app:1\n  debug:\n    image: app:1\n    profiles: [ debug ]\n    ports: [ \"9000:9000\" ]\n"

    assert_equal %w[ web ], compose("compose.yaml" => file).services.map(&:name)
    assert_empty compose("compose.yaml" => file).claims
    assert_equal [ [ "port", "9000/tcp", "debug" ] ], claims(compose({ "compose.yaml" => file }, profiles: [ "debug" ]))
  end

  test "a file that doesn't parse is a problem, and include and extends are noted" do
    broken = compose("compose.yaml" => "services: [ unclosed\n")
    assert_equal 1, broken.problems.size

    noted = compose("compose.yaml" => "include: [ other.yaml ]\nservices:\n  web:\n    extends: { service: base }\n")
    assert_equal [ "compose.yaml includes other files, which Pedant doesn't read", "web extends another service, which Pedant doesn't follow" ],
      noted.notes
  end
end
