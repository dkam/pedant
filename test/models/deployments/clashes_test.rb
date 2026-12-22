require "test_helper"

# What two stacks on one host both claim (ADR 0044).
class Deployments::ClashesTest < ActiveSupport::TestCase
  def stack_files(name, compose, host: "hetz01")
    { ".doco-cd.#{host}.yml" => "name: #{name}\nworking_dir: #{host}/#{name}\n", "#{host}/#{name}/compose.yaml" => compose }
  end

  def service(ports: nil, container_name: nil, volumes: nil, networks: nil, image: "app:1")
    { "image" => image, "ports" => ports, "container_name" => container_name, "volumes" => volumes, "networks" => networks }.compact
  end

  def compose(services = {}, volumes: nil, networks: nil)
    { "services" => services, "volumes" => volumes, "networks" => networks }.compact.to_yaml
  end

  def clashes = Deployments::Clashes.new(Deployments::Desired.new).to_a

  test "a container name two stacks use clashes" do
    git_source(stack_files("caddy", compose({ "caddy" => service(container_name: "proxy") })))
    git_source(stack_files("shelflife", compose({ "web" => service(container_name: "proxy") })), "shelflife-infra")

    clash = clashes.sole

    assert_equal [ "hetz01", "container_name", "proxy" ], [ clash.host, clash.kind, clash.value ]
    assert_equal [ "booko-services hetz01/caddy (caddy)", "shelflife-infra hetz01/shelflife (web)" ], clash.claimants
    assert_equal "hetz01: container name proxy is used twice", clash.title
    assert_equal "Used by booko-services hetz01/caddy (caddy) and shelflife-infra hetz01/shelflife (web). A container " \
      "name is unique on a host, so the second to deploy fails with a name conflict.", clash.message
  end

  test "two services in one stack with the same container name clash" do
    git_source(stack_files("app", compose({ "web" => service(container_name: "app"), "worker" => service(container_name: "app") })))

    assert_equal [ "booko-services hetz01/app (web)", "booko-services hetz01/app (worker)" ], clashes.sole.claimants
  end

  test "a port published on every address clashes with the same port on one address" do
    git_source(stack_files("caddy", compose({ "caddy" => service(ports: [ "80:80" ]) })))
    git_source(stack_files("shelflife", compose({ "web" => service(ports: [ "127.0.0.1:80:3000" ]) })), "shelflife-infra")

    clash = clashes.sole

    assert_equal [ "port", "80/tcp" ], [ clash.kind, clash.value ]
    assert_equal [ "booko-services hetz01/caddy (caddy, 80/tcp)", "shelflife-infra hetz01/shelflife (web, 127.0.0.1:80/tcp)" ], clash.claimants
    assert_equal "hetz01: port 80/tcp is published twice", clash.title
    assert_match "The second to start fails, because the port is already allocated.", clash.message
  end

  test "the same port on two addresses, or for tcp and udp, doesn't clash" do
    git_source(stack_files("dns", compose({ "dns" => service(ports: [ "10.0.0.1:53:53", "53:53/udp" ]) })))
    git_source(stack_files("other", compose({ "web" => service(ports: [ "127.0.0.1:53:53" ]) })), "shelflife-infra")

    assert_empty clashes
  end

  # Docker binds them apart: 8080:80 binds both.
  test "a port on every IPv4 address doesn't clash with it on every IPv6 one, and both clash with it on every address" do
    git_source(stack_files("caddy", compose({ "caddy" => service(ports: [ "0.0.0.0:80:80", "[::]:80:80", "[::1]:443:443" ]) })))
    git_source(stack_files("local", compose({ "web" => service(ports: [ "127.0.0.1:443:443" ]) })), "shelflife-infra")
    assert_empty clashes

    git_source(stack_files("other", compose({ "web" => service(ports: [ "80:80" ]) })), "koti-stacks")
    assert_equal [ "80/tcp", 3 ], clashes.sole.then { |clash| [ clash.value, clash.claimants.size ] }
  end

  test "clashes on one port at different addresses are told apart by the address" do
    git_source(stack_files("app", compose({
      "a" => service(ports: [ "127.0.0.1:8080:80" ]), "b" => service(ports: [ "127.0.0.1:8080:80" ]),
      "c" => service(ports: [ "10.0.0.1:8080:80" ]), "d" => service(ports: [ "10.0.0.1:8080:80" ]),
      "e" => service(ports: [ "0.0.0.0:9000:80" ]), "f" => service(ports: [ "127.0.0.1:9000:80" ]),
      "g" => service(ports: [ "[::]:9000:80" ]), "h" => service(ports: [ "[::1]:9000:80" ])
    })))

    assert_equal [ "0.0.0.0:9000/tcp", "10.0.0.1:8080/tcp", "127.0.0.1:8080/tcp", "[::]:9000/tcp" ], clashes.map(&:value).sort
    assert_equal "hetz01: port 127.0.0.1:8080/tcp is published twice", clashes.find { |clash| clash.value.start_with?("127") }.title
  end

  test "overlapping port ranges clash, named by the ports they span" do
    git_source(stack_files("a", compose({ "a" => service(ports: [ "5000-5010:5000-5010" ]) })))
    git_source(stack_files("b", compose({ "b" => service(ports: [ "5008:80" ]) })), "shelflife-infra")

    assert_equal "5000-5010/tcp", clashes.sole.value
  end

  test "the same port on another host doesn't clash" do
    git_source(stack_files("a", compose({ "a" => service(ports: [ "80:80" ]) }), host: "hetz01"))
    git_source(stack_files("b", compose({ "b" => service(ports: [ "80:80" ]) }), host: "misc01"), "shelflife-infra")

    assert_empty clashes
  end

  test "a volume two stacks name and create clashes, and one marked external doesn't" do
    git_source(stack_files("a", compose({ "db" => service(volumes: [ "data:/data" ]) }, volumes: { "data" => { "name" => "shared" } })))
    git_source(stack_files("b", compose({ "db" => service(volumes: [ "pgdata:/data" ]) }, volumes: { "pgdata" => { "name" => "shared" } })),
      "shelflife-infra")
    git_source(stack_files("c", compose({ "backup" => service(volumes: [ "data:/data" ]) },
      volumes: { "data" => { "name" => "shared", "external" => true } })), "koti-stacks")

    clash = clashes.sole

    assert_equal [ "volume", "shared" ], [ clash.kind, clash.value ]
    assert_equal [ "booko-services hetz01/a", "shelflife-infra hetz01/b" ], clash.claimants
    assert_equal "hetz01: volume shared is created twice", clash.title
    assert_match "which then share its data. If one means to use the other's, mark it external: true.", clash.message
  end

  test "a network that one stack creates and others join doesn't clash, and two creating it do" do
    git_source(stack_files("caddy", compose({ "caddy" => service }, networks: { "default" => { "name" => "caddy" } })))
    git_source(stack_files("app", compose({ "web" => service }, networks: { "default" => { "name" => "caddy", "external" => true } })),
      "shelflife-infra")
    assert_empty clashes

    git_source(stack_files("other", compose({ "web" => service(networks: [ "proxy" ]) }, networks: { "proxy" => { "name" => "caddy" } })),
      "koti-stacks")
    assert_equal [ "network", "caddy", 2 ], clashes.sole.then { |clash| [ clash.kind, clash.value, clash.claimants.size ] }
  end

  test "a stack declared twice is one clash of its name, not of everything it claims" do
    files = stack_files("shelflife", compose({ "web" => service(container_name: "shelflife", ports: [ "3000:3000" ], volumes: [ "data:/data" ]) },
      volumes: { "data" => { "name" => "shelflife-data" } }))
    git_source(files)
    git_source(files, "shelflife-infra")

    assert_equal [ "name" ], clashes.map(&:kind)
  end
end
