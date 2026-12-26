# The front page (ADR 0045): the monitors that need attention, then host by
# host, the monitors about the host itself and every stack with its monitors.
#
# A monitor is about a host when it says so (Uptime::Monitor#host, ADR 0056),
# as one for its disk does. It's the host's then, and no stack's.
#
# A stack is a folder in a source. Its monitors are the ones a monitors.yml in
# that folder defines, and its host and images come from the .doco-cd.<host>.yml
# entry that deploys the folder (Deployments::Desired). A folder doco-cd
# doesn't deploy yet is still a stack if it has monitors. A folder doco-cd
# deploys is one even if it has none, so what nobody watches shows.
class Readout::Stacks
  # States that need attention, in Readout::Monitors::ORDER. Pending isn't
  # one: it has no result yet.
  ATTENTION = %w[ down unknown warn hidden ].freeze

  # host is nil for a stack that isn't on just one host. images are what git
  # says it should run, not what's running. states are its monitors', worst
  # first: { "warn" => 1, "up" => 14 }, with "hidden" counted apart from down.
  Stack = Data.define(:source, :folder, :host, :name, :images, :monitors, :states) do
    # The worst state of its monitors, or nil if it has none.
    def state = states.keys.first
    def top? = folder == "."
  end

  # A host's stacks, and the monitors about the host itself, with their states
  # as a stack's are. name is nil for the stacks that aren't on just one host.
  Host = Data.define(:name, :monitors, :states, :stacks) do
    def state = states.keys.first
  end

  # A stack as a source's deploy files declare it, with its services as
  # Deployments::Desired read them. Plain values, so it can be cached.
  Deployed = Data.define(:source_id, :folder, :host, :name, :services, :notes) do
    def images = services.filter_map(&:image).uniq
  end

  delegate :counts, :hidden, :flaps, :shown_state, to: :@readout

  def initialize(readout: Readout::Monitors.new)
    @readout = readout
  end

  def monitors = @readout.monitors

  # Worst first, whichever stacks they're in.
  def attention
    @attention ||= monitors.select { |monitor| ATTENTION.include?(shown_state(monitor)) }
  end

  # By host and then by name, so a stack stays put when its state changes.
  # Stacks that aren't on one host come last, and the files at the top of a
  # repo after them. A host with no stacks shows if a monitor is about it.
  def hosts
    @hosts ||= begin
      placed = stacks.group_by(&:host)
      about = monitors.select(&:host).group_by(&:host)
      placed.keys.union(about.keys).sort_by { |name| [ name ? 0 : 1, name.to_s ] }.map do |name|
        own = about.fetch(name, [])
        Host.new(name: name, monitors: own, states: states(own), stacks: placed.fetch(name, []))
      end
    end
  end

  # The stack a monitor is in, or nil for one about a host.
  def stack_of(monitor) = (stacks_by_key.fetch(key_of(monitor)) unless monitor.host)

  # The deploy entries for the folder a monitor is in: one for each host it's
  # deployed to. None if doco-cd doesn't deploy it, or it's about a host.
  def deployed_with(monitor) = monitor.host ? [] : deployed_at.fetch(key_of(monitor), [])

  private
    def stacks
      stacks_by_key.values.sort_by { |stack| [ stack.top? ? 1 : 0, stack.name.downcase, stack.source.name, stack.folder ] }
    end

    def stacks_by_key
      @stacks_by_key ||= begin
        watched = monitors.reject(&:host).group_by { |monitor| key_of(monitor) }
        deployed_at.keys.union(watched.keys).index_with { |key| stack(key, deployed_at.fetch(key, []), watched.fetch(key, [])) }
      end
    end

    def stack((source_id, folder), deployed, monitors)
      source = sources.fetch(source_id)
      Stack.new(
        source: source, folder: folder, monitors: monitors,
        host: host(folder, deployed), name: name(source, folder, deployed),
        images: deployed.flat_map(&:images).uniq,
        states: states(monitors)
      )
    end

    # How many of these monitors are in each state, worst first.
    def states(monitors)
      monitors.map { |monitor| shown_state(monitor) }.tally.sort_by { |state, _count| Readout::Monitors::ORDER.index(state) }.to_h
    end

    # The host whose deploy file names it. Until one does, its folder says:
    # stacks are <host>/<stack>/ (ADR 0001).
    def host(folder, deployed)
      hosts = deployed.map(&:host).uniq
      return (hosts.first if hosts.one?) if hosts.any?

      folder.split("/").first if folder.include?("/")
    end

    def name(source, folder, deployed)
      names = deployed.map(&:name).uniq
      if names.one? then names.first
      elsif folder == "." then source.name
      else File.basename(folder)
      end
    end

    # The deployed folder the monitor's file is in or under, or its own folder.
    def key_of(monitor)
      folder = File.dirname(monitor.defined_in)
      within = Pathname(folder).ascend.map(&:to_s).find { |path| deployed_at.key?([ monitor.source_id, path ]) }
      [ monitor.source_id, within || folder ]
    end

    def deployed_at
      @deployed_at ||= deployed.group_by { |stack| [ stack.source_id, stack.folder ] }
    end

    # Every stack's deploy entry and compose files are read through git, a
    # process for each file, and this page reloads whenever a check comes in,
    # so it's kept until a source is at another commit. Not while a source
    # couldn't be read at its commit, which a later look may do.
    #
    # An error here is reported, and the page shows its monitors without it:
    # whether things are up matters more than what git says they run.
    def deployed
      key = [ "readout/stacks", Pedant::VERSION, sources.values.map { |source| [ source.id, source.commit_sha ] }.sort ]
      Rails.error.handle(fallback: -> { [] }) do
        Rails.cache.read(key) || read_deployed.then do |stacks, complete|
          Rails.cache.write(key, stacks) if complete
          stacks
        end
      end
    end

    def read_deployed
      desired = Deployments::Desired.new(sources.values.sort_by(&:name))
      stacks = desired.hosts.flat_map(&:stacks).map do |stack|
        Deployed.new(source_id: stack.source.id, folder: stack.working_dir, host: stack.host, name: stack.name,
          services: stack.services, notes: stack.notes)
      end
      [ stacks, desired.reads.none? { |read| read.commit_sha && read.note } ]
    end

    def sources
      @sources ||= Source.all.index_by(&:id)
    end
end
