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
    # and the same address, or either on every address.
    def clashes?(other)
      protocol == other.protocol && from <= other.to && other.from <= to &&
        (every_address? || other.every_address? || ip == other.ip)
    end

    def every_address? = ip.nil? || ip == "0.0.0.0" || ip == "::"

    # "8080/tcp", or "5000-5010/udp"
    def to_s = "#{from}#{"-#{to}" if to != from}/#{protocol}"
  end

  # paths are the compose files from the top of the repo, in order. variables
  # is called the first time a value has a variable in it, for the
  # Deployments::Variables to fill it in from.
  def initialize(checkout, commit, paths, profiles: [], variables: -> { Deployments::Variables.new })
    @checkout, @commit, @paths, @profiles, @variables_source = checkout, commit, paths, profiles.map(&:to_s), variables
  end

  # The services it deploys, by name.
  def services
    read
    @services
  end

  def claims
    read
    @claims
  end

  # What Pedant doesn't follow.
  def notes
    read
    @notes
  end

  # What would stop compose reading the files.
  def problems
    read
    @problems
  end

  private
    def read
      return if @services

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
    # top. A later file's ports are added to the earlier one's, as compose
    # merges them; anything else it sets overrides.
    def merged
      services, volumes, networks = {}, {}, {}
      @paths.each do |path|
        compose = Deployments::Compose::Yaml.load(@checkout.read(@commit, path).to_s, filename: path)
        next @problems << "#{path} isn't a compose file" unless compose.is_a?(Hash)

        @notes << "#{path} includes other files, which Pedant doesn't read" if compose.key?("include")
        (compose["services"].is_a?(Hash) ? compose["services"] : {}).each do |name, service|
          next unless service.is_a?(Hash)

          @notes << "#{name} extends another service, which Pedant doesn't follow" if service.key?("extends")
          settings = services.fetch(name.to_s, {}).merge(service.slice("image", "build", "profiles", "container_name"))
          settings["ports"] = Array(settings["ports"]) + Array(service["ports"]) if service.key?("ports")
          services[name.to_s] = settings
        end
        [ [ volumes, compose["volumes"] ], [ networks, compose["networks"] ] ].each do |declared, top|
          next unless top.is_a?(Hash)

          top.each { |key, settings| declared[key.to_s] = declared.fetch(key.to_s, {}).merge(settings.is_a?(Hash) ? settings : {}) }
        end
      rescue Psych::Exception => error
        @problems << error.message
      end
      [ services, volumes, networks ]
    end

    # What the stack takes on its host that no other stack can also have. A
    # value with a variable Pedant can't fill in is left out, since it can't
    # be compared.
    def claims_in(services, volumes, networks)
      claims = services.sort.flat_map do |name, service|
        container = filled(service["container_name"])
        bindings = Array(service["ports"]).filter_map { |port| binding_for(port) }.uniq
        [ (Claim.new(kind: "container_name", value: container, service: name) if container),
          *bindings.map { |binding| Claim.new(kind: "port", value: binding, service: name) } ].compact
      end
      claims + created(volumes, "volume") + created(networks, "network")
    end

    # The volumes or networks a stack names and creates. One without a name is
    # its own, prefixed with the project's name, and an external one is
    # someone else's.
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
