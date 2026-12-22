# The stacks page (dkam/pedant#16, ADR 0048): what git says each host should
# run (Deployments::Desired) beside what it runs (Deployments::Running), by
# host, by source or by image. list_stacks over MCP reads the same thing (#16,
# step 4; ADR 0049). The front page's list of stacks and their monitors is
# Readout::Stacks.
class Readout::Deployments
  # running is nil if nothing reports on the host. declared is false if no
  # source's deploy file names it. undeclared is what it runs that no stack in
  # git accounts for: { project (or nil, for what Compose didn't start) =>
  # containers }.
  Host = Data.define(:name, :declared, :running, :stacks, :undeclared) do
    def reporting? = running&.current? || false
  end

  # by_hand is whether it runs and doco-cd started none of it.
  Stack = Data.define(:declared, :services, :by_hand) do
    delegate :name, :host, :source, :working_dir, :notes, to: :declared
  end

  # One service of a stack. image is what git says, and resolved is false if
  # it's as written. status is one of:
  #
  # - unreported: nothing reports on this host
  # - unknown: its reporter has gone quiet, or never reported
  # - running: it runs the image git names
  # - differs: it runs another image
  # - missing: it has no container
  # - stopped: it has one that isn't running
  # - uncertain: it runs, and Pedant can't tell which image git means
  # - undeclared: it runs in the stack's project, and git doesn't name it
  # - unlisted: no deploy file declares its stack at all, which isn't a fault
  Service = Data.define(:name, :image, :resolved, :containers, :status)

  # An image, as a repository with no tag, and what uses it: { version => uses },
  # with older versions first. repository is nil for what has no image to name,
  # such as one built on its host.
  Image = Data.define(:repository, :versions) do
    def uses = versions.values.flatten
  end

  # A stack's service using an image. It's the image that runs, or if none does,
  # the one git names. service has only the containers that run it. stack is the
  # Compose project's name for what no deploy file declares, or nil for what
  # Compose didn't start.
  Use = Data.define(:host, :stack, :service, :reference) do
    def repository = parsed&.repository

    # Its tag, or the start of its digest if it has no tag.
    def version = parsed && (parsed.tag || parsed.digest.first(19))

    # The versions its image's own label gives, which say more than a tag such
    # as latest.
    def labelled = service.containers.filter_map { |container| container.version.presence }.uniq

    private
      # A ${VAR} in the name itself leaves nothing to group by.
      def parsed = Deployments::Image.parse(reference)&.then { |image| image unless image.repository.include?("$") }
  end

  delegate :reads, :undeployed, to: :@desired

  def initialize(desired: Deployments::Desired.new, running: Deployments::Running.new)
    @desired, @running = desired, running
  end

  # The deploy files' problems, then what two stacks on a host both claim
  # (ADR 0044).
  def problems
    @problems ||= @desired.problems + Deployments::Clashes.new(@desired).to_a.map(&:problem)
  end

  def hosts
    @hosts ||= begin
      declared = @desired.hosts.index_by(&:name)
      declared.keys.union(@running.hosts.map(&:name)).sort.map { |name| host(name, declared[name], @running.host(name)) }
    end
  end

  # [[read, stacks], …]: each source, as it was read, with its stacks.
  def sources
    stacks = hosts.flat_map(&:stacks).group_by(&:source)
    reads.map { |read| [ read, stacks.fetch(read.source, []).sort_by { |stack| [ stack.name, stack.host ] } ] }
  end

  # Every image in use, by its last name: ghcr.io/tuberq/tuber is under tuber.
  def images
    @images ||= uses.group_by(&:repository).map { |repository, uses| Image.new(repository: repository, versions: by_version(uses)) }
      .sort_by { |image| image.repository ? [ 0, File.basename(image.repository), image.repository ] : [ 1, "", "" ] }
  end

  # What one stack uses, without reading the rest from git. declared is what
  # git says of it: a host, name, services and notes, which a monitor's page has
  # from Readout::Stacks (ADR 0050).
  def uses_in(declared)
    running = @running.host(declared.host)
    uses_of(stack(declared, running), running)
  end

  # Whether any host reports, so the page can say how to make one.
  def reporters? = @running.hosts.any?

  # One host by its name, for a tool asked about it. One that isn't there is
  # refused, naming the hosts that are.
  def find_host(name) = hosts.find { |host| host.name == name } || raise(Readout::NotFound, no_host(name))

  # list_stacks over MCP (ADR 0049): the page by host, every field named. A
  # container carries what its reporter picked out (ADR 0046), and no more.
  def to_h(host: nil)
    shown = host ? [ find_host(host) ] : hosts
    {
      sources: reads.map do |read|
        { name: read.source.name, commit_sha: read.commit_sha, synced_at: Readout.iso(read.source.synced_at),
          dirty: read.source.dirty, note: read.note, undeployed: undeployed(read.source) }
      end,
      problems: problems,
      hosts: shown.map { |shown_host| host_to_h(shown_host) }
    }
  end

  private
    def no_host(name)
      "No source declares a stack on #{name.inspect}, and nothing reports on it. Hosts: #{hosts.map(&:name).join(", ").presence || "none"}."
    end

    def host_to_h(host)
      {
        name: host.name,
        has_deploy_file: host.declared,
        has_reporter: !host.running.nil?,
        reporting: host.reporting?,
        reported_at: Readout.iso(host.running&.reported_at),
        architecture: host.running&.architecture,
        stacks: host.stacks.map do |stack|
          { name: stack.name, source: stack.source.name, deploy_file: stack.declared.file, working_dir: stack.working_dir,
            started_by_hand: stack.by_hand, notes: stack.notes, services: stack.services.map { |service| service_to_h(service) } }
        end,
        undeclared: host.undeclared.map do |project, containers|
          { project: project, containers: containers.map { |container| container_to_h(container) } }
        end
      }
    end

    def service_to_h(service)
      { name: service.name, status: service.status.to_s, git_image: service.image,
        git_image_as_written: service.image ? !service.resolved : nil,
        containers: service.containers.map { |container| container_to_h(container) } }
    end

    def container_to_h(container)
      {
        name: container.name, image: container.reference, digests: container.digests,
        state: container.state, status: container.status, created_at: Readout.iso(container.created_at),
        version: container.version, revision: container.revision,
        deployment: container.deployment, deployed_sha: container.deployed_sha, deployed_from: container.deployed_from
      }
    end

    def host(name, declared, running)
      stacks = declared&.stacks.to_a
      projects = stacks.map(&:name)
      Host.new(
        name: name, declared: declared.present?, running: running,
        stacks: stacks.map { |stack| stack(stack, running) },
        undeclared: containers_on(running).reject { |container| projects.include?(container.project) }
          .sort_by(&:name).group_by(&:project).sort_by { |project, _containers| [ project ? 0 : 1, project.to_s ] }.to_h
      )
    end

    # None from a host that has gone quiet: it doesn't say what runs now.
    def containers_on(running) = running&.current? ? running.containers : []

    def stack(declared, running)
      containers = containers_on(running).select { |container| container.project == declared.name }
      by_service = containers.group_by(&:service)
      services = declared.services.map do |service|
        found = by_service.delete(service.name).to_a
        Service.new(name: service.name, image: service.image, resolved: service.resolved, containers: found, status: status(service, running, found))
      end
      # What's left runs under this stack's name. If a note says there's part
      # of the stack that Pedant doesn't read, it may well be in that.
      extra = by_service.map do |name, found|
        Service.new(name: name || found.first.name, image: nil, resolved: true, containers: found, status: declared.notes.any? ? :uncertain : :undeclared)
      end
      Stack.new(declared: declared, services: services + extra.sort_by(&:name), by_hand: containers.any? && containers.none?(&:deployment))
    end

    def uses
      hosts.flat_map do |host|
        declared = host.stacks.flat_map { |stack| uses_of(stack, host.running) }
        undeclared = host.undeclared.values.flatten.map do |container|
          service = Service.new(name: container.service || container.name, image: nil, resolved: true, containers: [ container ], status: :unlisted)
          Use.new(host: host.name, stack: container.project, service: service, reference: container.reference)
        end
        declared + undeclared
      end
    end

    def uses_of(stack, running) = stack.services.flat_map { |service| uses_by(service, stack, running) }

    # Usually one. More if its containers don't all run the same image, and
    # then each has its own status.
    def uses_by(service, stack, running)
      return [ Use.new(host: stack.host, stack: stack.name, service: service, reference: service.image) ] if service.containers.empty?

      service.containers.group_by(&:reference).map do |reference, containers|
        status = service.status == :differs ? status(service, running, containers) : service.status
        Use.new(host: stack.host, stack: stack.name, service: service.with(containers: containers, status: status), reference: reference)
      end
    end

    def by_version(uses)
      uses.sort_by { |use| [ use.stack.to_s, use.host, use.service.name ] }.group_by(&:version)
        .sort_by { |version, _uses| version.to_s.gsub(/\d+/) { |number| number.rjust(12, "0") } }.to_h
    end

    def status(service, running, containers)
      if running.nil? then :unreported
      elsif !running.current? then :unknown
      elsif containers.empty? then :missing
      elsif !containers.all?(&:running?) then :stopped
      elsif service.image.nil? || !service.resolved then :uncertain
      elsif containers.all? { |container| container.runs?(service.image) } then :running
      else :differs
      end
    end
end
