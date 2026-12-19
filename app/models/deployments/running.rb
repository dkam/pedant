# What each host runs: the running side of the stacks page
# (dkam/pedant#16), and the one place it's read from. Where it comes from is
# this class's business: today each host's fleet reporter (ADR 0046,
# HostReport), and doco-cd's API could be another reader beside it.
class Deployments::Running
  # A host that should report. reported_at is nil if it never has. current is
  # whether what's here says anything about now: a reporter that has gone
  # quiet makes its host unknown, never drifted.
  Host = Data.define(:name, :reported_at, :current, :architecture, :containers) do
    alias_method :current?, :current
  end

  # One container. project and service are Compose's, nil if it wasn't started
  # by Compose. version and revision are its image's labels, and deployed_* are
  # doco-cd's: nil on a container something else started. digests are the ones
  # its image was pulled by, as repository@sha256:…
  Container = Data.define(:name, :project, :service, :image, :image_id, :digests, :state, :status,
    :created_at, :version, :revision, :deployment, :deployed_sha, :deployed_from) do
    def running? = state == "running"

    # What it runs, as something to read. Docker gives only an id once the tag
    # it was started from names another image, and then what the image was
    # pulled as says more.
    def reference
      named = image unless image&.start_with?("sha256:")
      named || digests.first || image || image_id
    end

    # Whether it runs the image git names. By digest if git gives one, since a
    # tag can be moved, and otherwise by name and tag.
    def runs?(reference)
      wanted = Deployments::Image.parse(reference) or return false
      if wanted.digest
        [ image, *digests ].filter_map { |name| Deployments::Image.parse(name) }
          .any? { |running| running.repository == wanted.repository && running.digest == wanted.digest }
      else
        running = Deployments::Image.parse(image)
        running.present? && running.repository == wanted.repository && running.tag == wanted.tag
      end
    end
  end

  def initialize(reporters = Uptime::Monitor.reporters.includes(:host_report), now: Time.current)
    @reporters, @now = reporters, now
  end

  def hosts = hosts_by_name.values

  # The host, or nil if nothing reports on it.
  def host(name) = hosts_by_name[name]

  # Pedant's own containers (ADR 0054): the running ones whose revision label
  # is the commit this process was built from, on the first host that reports
  # now. [host's name, containers], or nil if no host does, as in development.
  def pedant(revision = Rails.application.config.x.revision)
    return if revision.blank? || revision == "unknown"

    hosts.select(&:current?).each do |host|
      containers = host.containers.select { |container| container.running? && container.revision == revision }
      return [ host.name, containers ] if containers.any?
    end
    nil
  end

  private
    def hosts_by_name
      @hosts_by_name ||= @reporters.to_h { |monitor| [ monitor.reports, host_from(monitor) ] }.sort.to_h
    end

    def host_from(monitor)
      report = monitor.host_report
      return Host.new(name: monitor.reports, reported_at: nil, current: false, architecture: nil, containers: []) unless report

      Host.new(name: monitor.reports, reported_at: report.reported_at, current: report.current?(@now),
        architecture: report.architecture, containers: report.containers.map { |fields| container_from(fields) })
    end

    def container_from(fields)
      values = Container.members.index_with { |member| fields[member.to_s] }
      Container.new(**values, digests: fields.fetch("digests", []), created_at: (Time.zone.at(fields["created_at"]) if fields["created_at"]))
    end
end
