# What two stacks on one host both claim (ADR 0044), from
# Deployments::Desired: a stack name declared more than once, a
# container_name, a published port, or a volume or network that both name and
# create. Only stacks a deploy file declares are seen: one run by hand, such as
# hetz01's Gitea, isn't.
class Deployments::Clashes
  # For each kind: what's claimed, the verb for claiming it, and why two
  # claiming it matters.
  KINDS = {
    "name" => { subject: "%s", verb: "declared",
                why: "Declared in %{places}. Each one that deploys recreates the running %{value} project to its own compose " \
                     "files, so the last to deploy wins." },
    "container_name" => { subject: "container name %s", verb: "used",
                          why: "Used by %{places}. A container name is unique on a host, so the second to deploy fails with a " \
                               "name conflict." },
    "port" => { subject: "port %s", verb: "published",
                why: "Published by %{places}. The second to start fails, because the port is already allocated." },
    "volume" => { subject: "volume %s", verb: "created",
                  why: "Created by %{places}, which then share its data. If one means to use the other's, mark it external: true." },
    "network" => { subject: "network %s", verb: "created",
                   why: "Created by %{places}. If one means to join the other's, mark it external: true." }
  }.freeze

  # claimants has each place that claims it: "<source> <file>" for a name,
  # "<source> <working_dir> (<service>)" for the rest.
  Clash = Data.define(:host, :kind, :value, :claimants) do
    # "hetz01: port 8080/tcp is published twice"
    def title = "#{host}: #{subject} is #{verb} #{times(claimants.size)}"

    def resolved_title = "#{host}: #{subject} is no longer #{verb} more than once"

    def message = format(KINDS.fetch(kind)[:why], places: places, value: value)

    def identity = [ host, kind, value ]

    # For the deployments page: the title, and who claims it.
    def problem = "#{title}: #{claimants.join(", ")}"

    private
      def subject = format(KINDS.fetch(kind)[:subject], value)

      def verb = KINDS.fetch(kind)[:verb]

      def places = claimants.tally.map { |place, count| count > 1 ? "#{place} (#{times(count)})" : place }.to_sentence(locale: false)

      def times(count) = count == 2 ? "twice" : "#{count} times"
  end

  # A claim, and the place that claims it as a Clash names it.
  Entry = Data.define(:claim, :claimant)
  private_constant :Entry

  def initialize(desired)
    @desired = desired
  end

  def to_a = @desired.hosts.flat_map { |host| names_on(host) + claimed_on(host) }

  private
    def names_on(host)
      host.stacks.group_by(&:name).filter_map do |name, stacks|
        next unless stacks.many?

        Clash.new(host: host.name, kind: "name", value: name, claimants: stacks.map { |stack| "#{stack.source.name} #{stack.file}" }.sort)
      end
    end

    # A stack declared twice is one compose project, and the clash of its name
    # says so, so each claim counts once per stack name.
    def claimed_on(host)
      entries = host.stacks.flat_map { |stack| stack.claims.map { |claim| [ stack, claim ] } }.uniq { |stack, claim| [ stack.name, claim ] }
        .map { |stack, claim| Entry.new(claim: claim, claimant: claimant(stack, claim)) }
      ports, others = entries.partition { |entry| entry.claim.kind == "port" }
      same_value(host.name, others) + overlapping(host.name, ports)
    end

    def same_value(host, entries)
      entries.group_by { |entry| [ entry.claim.kind, entry.claim.value ] }.filter_map do |(kind, value), group|
        Clash.new(host: host, kind: kind, value: value, claimants: group.map(&:claimant)) if group.many?
      end
    end

    # Ports that can't all be bound, gathered into groups: 0.0.0.0:8080 and
    # 127.0.0.1:8080 clash, 127.0.0.1:8080 and 10.0.0.1:8080 don't. A group is
    # named by the ports it spans (Binding.spanning).
    def overlapping(host, entries)
      groups = []
      entries.each do |entry|
        touching, apart = groups.partition { |group| group.any? { |other| other.claim.value.clashes?(entry.claim.value) } }
        groups = apart << touching.flatten.push(entry)
      end
      groups.select(&:many?).map do |group|
        span = Deployments::Compose::Binding.spanning(group.map { |entry| entry.claim.value })
        Clash.new(host: host, kind: "port", value: span.published, claimants: group.map(&:claimant))
      end
    end

    # "shelflife-infra hetz01/shelflife (web)", and for a port, which one:
    # "(web, 127.0.0.1:8080/tcp)".
    def claimant(stack, claim)
      place = [ stack.source.name, (stack.working_dir unless stack.working_dir == ".") ].compact.join(" ")
      return place unless claim.service

      detail = claim.kind == "port" ? "#{claim.service}, #{claim.value.published}" : claim.service
      "#{place} (#{detail})"
    end
end
