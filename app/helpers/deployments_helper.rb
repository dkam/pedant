module DeploymentsHelper
  # A service's status (Readout::Deployments::Service): its words, and the
  # colour they're in. A service nothing reports on says nothing.
  SERVICE_STATUSES = {
    running: [ "running", "text-good" ],
    differs: [ "image differs", "text-warn" ],
    missing: [ "not running", "text-bad" ],
    stopped: [ "stopped", "text-bad" ],
    undeclared: [ "not in git", "text-warn" ],
    uncertain: [ "can't compare", "text-faint" ],
    unknown: [ "unknown", "text-faint" ]
  }.freeze

  # An image reference with its digest cut short. The tag says which version,
  # and the whole reference is in the title.
  def image_reference(service)
    return tag.span("built here, not pulled", class: "text-faint") unless service.image

    reference = short_reference(service.image)
    service.resolved ? reference : safe_join([ reference, tag.span("as written", class: "ml-1 text-xs text-warn") ], " ")
  end

  def short_reference(image)
    name, digest = image.split("@", 2)
    tag.code(digest ? "#{name}@#{digest.first(19)}…" : name, class: "font-mono text-xs", title: image)
  end

  def running_image(container) = container.reference || "an unnamed image"

  # "stopped: Exited (1) 3 minutes ago", "running for 17 days". How long is
  # Docker's word for it: a container that restarts, as they all do with their
  # host, keeps the time it was created.
  def service_status(service)
    words, colour = SERVICE_STATUSES.fetch(service.status) { return }
    stopped = service.containers.reject(&:running?)
    words = "#{words}: #{stopped.map { |container| container.status || container.state }.uniq.to_sentence}" if service.status == :stopped
    up = service.containers.filter_map { |container| time_up(container) }.uniq if service.status == :running
    words = "#{words} for #{up.to_sentence}" if up.present?
    created = service.containers.filter_map(&:created_at).max
    tag.span(words, class: "#{colour} text-xs", title: ("Created #{created.utc.iso8601}" if created))
  end

  # "Up About a minute (healthy)" as "about a minute". Nil if Docker doesn't say.
  def time_up(container) = container.status.to_s[/\AUp (.+?)(?: \([^)]*\))?\z/, 1]&.sub(/\A[A-Z]/, &:downcase)

  # In Docker's words, for a container no deploy file declares.
  def container_status(container)
    tag.span(container.status || container.state, class: "#{container.running? ? "text-soft" : "text-warn"} text-xs")
  end

  # What's newer than what these containers run (Readout::Updates, ADR 0051).
  # Blue for a newer release and grey for a newer major version, which is often
  # one to stay off. Never orange or red: those say that something is wrong.
  # Nothing for an image that's current.
  def image_update(containers) = update_notes(image_updates.for(containers))

  # The same, of the image Pedant itself runs, beside its version in the
  # footer (ADR 0054).
  def pedant_update = update_notes(image_updates.pedant.update)

  def update_notes(update)
    return unless update

    note = ->(words, colour, title) { tag.span(words, class: "#{colour} whitespace-nowrap", title: title) }
    notes = [
      (note.("#{update.release} is out", "text-info", update.release.tag) if update.release),
      (note.(update.release ? "#{update.major} too" : "#{update.major} is out", "text-faint", "#{update.major.tag}, a later major version") if update.major),
      (note.("rebuilt since", "text-info", "#{update.rebuilt} now points to another image") if update.rebuilt),
      (note.("can't tell if it's current", "text-faint", update.unknown) if update.unknown)
    ].compact
    tag.span(safe_join(notes, " · "), data: { update: true }, class: "text-xs") if notes.any?
  end

  # A use's status in the list of images, where what nothing reports on is there
  # because git says so.
  def use_status(use)
    case use.service.status
    when :unreported then tag.span("in git", class: "text-faint text-xs")
    when :unlisted then container_status(use.service.containers.first)
    else service_status(use.service)
    end
  end

  # What an image's own label says its version is, unless its tag says so too.
  def labelled_version(use)
    versions = use.labelled.reject { |version| use.version.to_s.include?(version.delete_prefix("v")) }
    tag.span("labelled #{versions.to_sentence}", class: "text-xs text-faint", title: "Its org.opencontainers.image.version label") if versions.any?
  end

  # ghcr.io/tuberq/tuber, or just redis: what comes before it goes without saying.
  def repository_in_short(repository) = repository.delete_prefix("docker.io/library/").delete_prefix("docker.io/")

  # What Pedant is named for.
  def well_actually(host, service)
    running = service.containers.map { |container| running_image(container) }.uniq
    named = running.map { |image| image_in_short(image) }.uniq
    wanted = image_in_short(service.image)
    if named == [ wanted ]
      "Well, actually, #{host} is running a different build of #{wanted} from the one git says."
    else
      "Well, actually, #{host} is running #{named.to_sentence}, and git says #{wanted}."
    end
  end

  # Where a stack is on the stacks page, for a link to it. An id can hold
  # anything but spaces.
  def stack_anchor(stack) = "#{stack.host}-#{stack.name}".tr(" ", "-")

  # The commits doco-cd deployed a stack's containers from: usually one.
  def deployed_commits(stack)
    stack.services.flat_map(&:containers).filter_map(&:deployed_sha).uniq
  end

  # Read once for a page.
  def image_updates = @image_updates ||= Readout::Updates.new

  def folder(working_dir) = working_dir == "." ? "the top of the repo" : "#{working_dir}/"
end
