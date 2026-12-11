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

  # The image a container runs. Docker gives only an id once the tag it was
  # started from names another image, and then what it was pulled as says more.
  def running_image(container)
    image = container.image
    image = container.digests.first || image if image.nil? || image.start_with?("sha256:")
    image || container.image_id || "an unnamed image"
  end

  # "stopped: Exited (1) 3 minutes ago", "running for 17 days".
  def service_status(service)
    words, colour = SERVICE_STATUSES.fetch(service.status) { return }
    stopped = service.containers.reject(&:running?)
    words = "#{words}: #{stopped.map { |container| container.status || container.state }.uniq.to_sentence}" if service.status == :stopped
    since = service.containers.filter_map(&:created_at).max
    words = "#{words} for #{time_ago_in_words(since)}" if service.status == :running && since
    tag.span(words, class: "#{colour} text-xs", title: ("Started #{since.utc.iso8601}" if since))
  end

  # What Pedant is named for.
  def well_actually(host, service)
    running = service.containers.map { |container| running_image(container) }.uniq
    named = running.map { |image| image_in_short(image) }.uniq
    wanted = image_in_short(service.image)
    if named == [ wanted ]
      "Well, actually, #{host.name} is running a different build of #{wanted} from the one git says."
    else
      "Well, actually, #{host.name} is running #{named.to_sentence}, and git says #{wanted}."
    end
  end

  # The commits doco-cd deployed a stack's containers from: usually one.
  def deployed_commits(stack)
    stack.services.flat_map(&:containers).filter_map(&:deployed_sha).uniq
  end

  def folder(working_dir) = working_dir == "." ? "the top of the repo" : "#{working_dir}/"
end
