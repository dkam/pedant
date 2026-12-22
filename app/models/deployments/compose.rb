# A stack's compose files, read as compose reads them: YAML 1.2
# (Compose::Yaml), merged in order, a later file overriding an earlier one,
# with the services its enabled profiles leave. From them come each service's
# image, and what the stack claims on its host (ADR 0044).
#
# Only what Pedant uses is read. What it doesn't follow, include and extends,
# is noted rather than guessed at. doco-cd's side, which files, which profiles
# and where variables come from, is Deployments::Desired's.
class Deployments::Compose
  # image is nil for a service that's built rather than pulled. resolved is
  # false if a variable in it couldn't be filled in, so it's as written.
  Service = Data.define(:name, :image, :resolved)
  # Something a stack takes on its host that no other stack can also have
  # (ADR 0044): a container_name, a published port (a Binding), or a volume or
  # network it names and creates. service is nil for a volume or a network.
  Claim = Data.define(:kind, :value, :service)
  # A published host port, or a range of them. ip is nil for every address.
  Binding = Data.define(:protocol, :ip, :from, :to) do
    # Whether the two can't both be bound: the same protocol, a port in common,
    # and the same address, or one on an address that covers the other's.
    def clashes?(other)
      protocol == other.protocol && from <= other.to && other.from <= to &&
        (ip == other.ip || covers?(other) || other.covers?(self))
    end

    # No address is every one. 0.0.0.0 is every IPv4 one and :: every IPv6
    # one, which Docker binds apart: 8080:80 binds both.
    def covers?(other) = ip.nil? || (ip == "0.0.0.0" && !other.ipv6?) || (ip == "::" && other.ipv6?)

    def ipv6? = ip.to_s.include?(":")

    # "8080/tcp", or "5000-5010/udp"
    def to_s = "#{from}#{"-#{to}" if to != from}/#{protocol}"

    # With its address: "127.0.0.1:8080/tcp", "[::1]:8080/tcp", or "8080/tcp"
    # on every one.
    def published = ip ? "#{ipv6? ? "[#{ip}]" : ip}:#{self}" : to_s

    # The ports a group of bindings that clash spans, on the address among
    # theirs that covers the rest, so two groups never share one.
    def self.spanning(bindings)
      widest = bindings.find { |binding| bindings.all? { |other| other.ip == binding.ip || binding.covers?(other) } }
      new(protocol: bindings.first.protocol, ip: widest&.ip, from: bindings.map(&:from).min, to: bindings.map(&:to).max)
    end
  end

  # What Pedant reads of a service. A later file's ports, volumes and networks
  # are added to the earlier ones', as compose merges them, unless it marks
  # them !override. Anything else it sets replaces the earlier setting, and
  # !reset removes one.
  SETTINGS = %w[ image profiles container_name network_mode ].freeze
  ADDED = %w[ ports volumes networks ].freeze

  # services are those it deploys, by name. notes say what Pedant doesn't
  # follow, and problems what would stop compose reading the files.
  attr_reader :services, :claims, :notes, :problems

  # paths are the compose files from the top of the repo, in order. variables
  # is called the first time a value has a variable in it, for the
  # Deployments::Variables to fill it in from.
  def initialize(checkout, commit, paths, profiles: [], variables: -> { Deployments::Variables.new })
    @checkout, @commit, @paths, @profiles, @variables_source = checkout, commit, paths, profiles.map(&:to_s), variables
    read
  end

  private
    def read
      @notes, @problems = [], []
      services, volumes, networks = merged
      services = services.reject { |_name, service| (wanted = Array(service["profiles"]).map(&:to_s)).any? && (wanted & @profiles).none? }

      @services = services.sort.map do |name, service|
        image, resolved = service["image"]&.to_s, true
        image, resolved = fill(image) if image
        Service.new(name: name, image: image, resolved: resolved)
      end
      @claims = claims_in(services, volumes, networks)
    end

    # Each service's settings, and the volumes and networks declared at the
    # top, each file merged into the ones before it.
    def merged
      services, volumes, networks = {}, {}, {}
      @paths.each do |path|
        compose = Deployments::Compose::Yaml.load(@checkout.read(@commit, path).to_s, filename: path)
        next @problems << "#{path} isn't a compose file" unless compose.is_a?(Hash)

        @notes << "#{path} includes other files, which Pedant doesn't read" if compose.key?("include")
        (compose["services"].is_a?(Hash) ? compose["services"] : {}).each do |name, service|
          next unless service.is_a?(Hash)

          @notes << "#{name} extends another service, which Pedant doesn't follow" if service.key?("extends")
          services[name.to_s] = merge_service(services.fetch(name.to_s, {}), service)
        end
        [ [ volumes, compose["volumes"] ], [ networks, compose["networks"] ] ].each do |declared, top|
          top.each { |key, settings| merge_declared(declared, key.to_s, settings) } if top.is_a?(Hash)
        end
      rescue Psych::Exception => error
        @problems << error.message
      end
      [ services, volumes, networks ]
    end

    # A service's settings, with a later file's merged in (SETTINGS, ADDED).
    def merge_service(earlier, later)
      settings = earlier.merge(later.slice(*SETTINGS, *ADDED))
      ADDED.each do |key|
        next unless later.key?(key)

        replaced = later[key].is_a?(Yaml::Override) || later[key].is_a?(Yaml::Reset)
        settings[key] = (replaced ? [] : entries(earlier[key])) + entries(later[key])
      end
      settings.reject { |_key, value| value.is_a?(Yaml::Reset) }
    end

    # A volume or network declared at the top: a later file's settings for it
    # are merged into the earlier ones', unless it marks them !override or
    # !reset.
    def merge_declared(declared, key, settings)
      case settings
      when Yaml::Reset then declared.delete(key)
      when Yaml::Override then declared[key] = settings
      else declared[key] = declared.fetch(key, {}).merge(settings.is_a?(Hash) ? settings : {})
      end
    end

    # A list's entries, or a map's keys, since a service's networks can be
    # either.
    def entries(value)
      case value
      when Hash then value.keys.map(&:to_s)
      when Array then value
      else []
      end
    end

    # What the stack takes on its host that no other stack can also have. A
    # value with a variable Pedant can't fill in is left out, since it can't
    # be compared.
    def claims_in(services, volumes, networks)
      claims = services.sort.flat_map do |name, service|
        container = filled(service["container_name"])
        bindings = service.fetch("ports", []).filter_map { |port| binding_for(port) }.uniq
        ports = bindings.map { |binding| Claim.new(kind: "port", value: binding, service: name) }
        container ? [ Claim.new(kind: "container_name", value: container, service: name), *ports ] : ports
      end
      claims + created(volumes.slice(*mounted(services)), "volume") + created(networks.slice(*joined(services)), "network")
    end

    # The top-level volumes the services mount, by key: the source of a short
    # mapping (data:/var/lib/data), or of a long one of type volume. Compose
    # doesn't create one that no service it starts mounts.
    def mounted(services)
      services.values.flat_map { |service| service.fetch("volumes", []) }.filter_map do |mount|
        if mount.is_a?(Hash)
          filled(mount["source"]) if mount["type"] == "volume"
        elsif (text = filled(mount))&.include?(":")
          source = text.split(":").first
          source unless source.start_with?("/", ".", "~")
        end
      end.uniq
    end

    # The top-level networks the services join, by key: those each names, or
    # the default one for a service that names none. A service with a
    # network_mode joins none.
    def joined(services)
      services.values.flat_map do |service|
        next [] if service["network_mode"]

        service.fetch("networks", []).presence || [ "default" ]
      end.map(&:to_s).uniq
    end

    # Of the volumes or networks the services use, those the stack names and
    # creates. One without a name is its own, prefixed with the project's
    # name, and an external one is someone else's.
    def created(declared, kind)
      declared.filter_map do |_key, settings|
        next if settings["external"]

        name = filled(settings["name"])
        Claim.new(kind: kind, value: name, service: nil) if name
      end.uniq
    end

    # A published port as a Binding, from compose's short syntax
    # ([IP:]HOST:CONTAINER[/PROTOCOL]) or its long one. nil for a port that
    # isn't published (a container port alone, or no host port), or that
    # Pedant can't read.
    def binding_for(port)
      if port.is_a?(Hash)
        ip, host, protocol = filled(port["host_ip"]), filled(port["published"]), port["protocol"]
      else
        text = filled(port) or return
        text, protocol = text.split("/", 2)
        ip, host = short_host(text)
      end
      range = host.to_s.match(/\A(\d+)(?:-(\d+))?\z/) or return
      from, to = range[1].to_i, (range[2] || range[1]).to_i
      return unless from.between?(1, 65_535) && to.between?(from, 65_535)

      Binding.new(protocol: protocol.to_s.downcase.presence || "tcp", ip: ip.to_s.delete("[]").presence, from: from, to: to)
    end

    # The address and host port of a short mapping: 8080:80, 127.0.0.1:8080:80,
    # [::1]:8080:80 or ::1:8080:80. A container port alone has neither.
    def short_host(text)
      if (bracketed = text.match(/\A\[(?<ip>[^\]]*)\]:(?<ports>.*)\z/))
        ports = bracketed[:ports].split(":", -1)
        [ bracketed[:ip], (ports.first if ports.size == 2) ]
      else
        parts = text.split(":", -1)
        case parts.size
        when 1 then [ nil, nil ]
        when 2 then [ nil, parts.first ]
        else [ parts[0..-3].join(":"), parts[-2] ]
        end
      end
    end

    # The value with its variables filled in. nil if there's none, or if a
    # variable in it can't be filled in, since then it can't be compared.
    def filled(value)
      return unless value.is_a?(String) || value.is_a?(Integer)

      text, resolved = fill(value.to_s)
      text.presence if resolved
    end

    # The variables are read only once a value uses one.
    def fill(text)
      return [ text, true ] unless text.include?("$")

      (@variables ||= @variables_source.call).fill(text)
    end
end
