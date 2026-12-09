# What two stacks on one host both claim (ADR 0044), from
# Deployments::Desired: a stack name declared more than once, a
# container_name, a published port, or a volume or network that both name and
# create. Only stacks a deploy file declares are seen: one run by hand, such as
# hetz01's Gitea, isn't.
class Deployments::Clashes
  SUBJECTS = { "name" => "%s", "container_name" => "container name %s", "port" => "port %s", "volume" => "volume %s",
               "network" => "network %s" }.freeze
  VERBS = { "name" => "declared", "container_name" => "used", "port" => "published", "volume" => "created",
            "network" => "created" }.freeze

  # claimants has each place that claims it: "<source> <file>" for a name,
  # "<source> <working_dir> (<service>)" for the rest.
  Clash = Data.define(:host, :kind, :value, :claimants) do
    # "hetz01: port 8080/tcp is published twice"
    def title = "#{host}: #{subject} is #{VERBS.fetch(kind)} #{times(claimants.size)}"

    def resolved_title = "#{host}: #{subject} is no longer #{VERBS.fetch(kind)} more than once"

    def message
      case kind
      when "name"
        "Declared in #{places}. Each one that deploys recreates the running #{value} project to its own compose files, " \
          "so the last to deploy wins."
      when "container_name"
        "Used by #{places}. A container name is unique on a host, so the second to deploy fails with a name conflict."
      when "port"
        "Published by #{places}. The second to start fails, because the port is already allocated."
      when "volume"
        "Created by #{places}, which then share its data. If one means to use the other's, mark it external: true."
      when "network"
        "Created by #{places}. If one means to join the other's, mark it external: true."
      end
    end

    # For the deployments page: the title, and who claims it.
    def problem = "#{title}: #{claimants.join(", ")}"

    private
      def subject = format(SUBJECTS.fetch(kind), value)

      def places = claimants.tally.map { |place, count| count > 1 ? "#{place} (#{times(count)})" : place }.to_sentence(locale: false)

      def times(count) = count == 2 ? "twice" : "#{count} times"
  end

  def initialize(desired)
    @desired = desired
  end

  def to_a
    @clashes ||= names + @desired.hosts.flat_map { |host| claimed_on(host) }
  end

  private
    def names
      @desired.duplicates.map { |duplicate| Clash.new(host: duplicate.host, kind: "name", value: duplicate.name, claimants: duplicate.declared_in) }
    end

    # A stack declared twice is one compose project, and the clash of its name
    # says so, so each claim counts once per stack name.
    def claimed_on(host)
      claims = host.stacks.flat_map { |stack| stack.claims.map { |claim| [ stack, claim ] } }.uniq { |stack, claim| [ stack.name, claim ] }
      ports, others = claims.partition { |_stack, claim| claim.kind == "port" }
      same_value(host.name, others) + overlapping(host.name, ports)
    end

    def same_value(host, claims)
      claims.group_by { |_stack, claim| [ claim.kind, claim.value ] }.filter_map do |(kind, value), group|
        Clash.new(host: host, kind: kind, value: value, claimants: group.map { |stack, claim| claimant(stack, claim) }) if group.many?
      end
    end

    # Ports that can't all be bound, gathered into groups: 0.0.0.0:8080 and
    # 127.0.0.1:8080 clash, 127.0.0.1:8080 and 10.0.0.1:8080 don't. A group is
    # named by the ports it spans, on the widest address in it, so two groups
    # never share a name: 8080/tcp, 0.0.0.0:8080/tcp or 127.0.0.1:8080/tcp.
    def overlapping(host, claims)
      groups = []
      claims.each do |entry|
        touching, apart = groups.partition { |group| group.any? { |other| other.last.value.clashes?(entry.last.value) } }
        groups = apart << touching.flatten(1).push(entry)
      end
      groups.select(&:many?).map do |group|
        bindings = group.map { |_stack, claim| claim.value }
        span = Deployments::Compose::Binding.new(protocol: bindings.first.protocol, ip: widest(bindings),
          from: bindings.map(&:from).min, to: bindings.map(&:to).max)
        Clash.new(host: host, kind: "port", value: published(span), claimants: group.map { |stack, claim| claimant(stack, claim) })
      end
    end

    # Every address, then every IPv4 or IPv6 one, then one address: a group
    # that isn't on one address is joined by one of the first three.
    def widest(bindings)
      bindings.map(&:ip).min_by { |ip| [ nil, "0.0.0.0", "::" ].index(ip) || 3 }
    end

    # "shelflife-infra hetz01/shelflife (web)", and for a port, which one:
    # "(web, 127.0.0.1:8080/tcp)".
    def claimant(stack, claim)
      place = [ stack.source.name, (stack.working_dir unless stack.working_dir == ".") ].compact.join(" ")
      return place unless claim.service

      detail = claim.kind == "port" ? "#{claim.service}, #{published(claim.value)}" : claim.service
      "#{place} (#{detail})"
    end

    def published(binding)
      return binding.to_s unless binding.ip

      "#{binding.ip.include?(":") ? "[#{binding.ip}]" : binding.ip}:#{binding}"
    end
end
