# The deployments page (dkam/pedant#16): what git says each host should run
# (Deployments::Desired) beside what it runs (Deployments::Running). A
# deployments tool over MCP reads the same thing (step 4).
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
    delegate :name, :source, :working_dir, :notes, to: :declared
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
  Service = Data.define(:name, :image, :resolved, :containers, :status)

  delegate :reads, :problems, to: :@desired

  def initialize(desired: Deployments::Desired.new, running: Deployments::Running.new)
    @desired, @running = desired, running
  end

  def hosts
    @hosts ||= begin
      declared = @desired.hosts.index_by(&:name)
      declared.keys.union(@running.hosts.map(&:name)).sort.map { |name| host(name, declared[name], @running.host(name)) }
    end
  end

  # Whether any host reports, so the page can say how to make one.
  def reporters? = @running.hosts.any?

  private
    def host(name, declared, running)
      stacks = declared&.stacks.to_a
      containers = running&.current? ? running.containers : []
      projects = stacks.map(&:name)
      Host.new(
        name: name, declared: declared.present?, running: running,
        stacks: stacks.map { |stack| stack(stack, running, containers.select { |container| container.project == stack.name }) },
        undeclared: containers.reject { |container| projects.include?(container.project) }
          .sort_by(&:name).group_by(&:project).sort_by { |project, _containers| [ project ? 0 : 1, project.to_s ] }.to_h
      )
    end

    def stack(declared, running, containers)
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
