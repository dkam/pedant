module PedantMcp
  class ListStacks < MCP::Tool
    tool_name "list_stacks"
    description "What git says each host should run, beside what it runs: the stacks page, by host (ADR 0049). " \
      "Git's side is each source's .doco-cd.<host>.yml, read at the commit it last synced (sources, with each " \
      "one's undeployed folders: ones with a compose file that no deploy file deploys). problems is what's wrong in " \
      "those files, and what two stacks on a host both claim: a name, container name, port, volume or network. What runs is each host's fleet reporter, every minute: reporting is false when it has gone quiet " \
      "or never reported (reported_at null), and has_reporter is false when nothing reports on the host. Each stack's " \
      "services have a status: running (the image git names), differs (another image), missing (no container), " \
      "stopped (a container that isn't running), uncertain (can't compare: git names no image, because it's built on " \
      "the host, or names one with a variable it couldn't fill in, git_image_as_written), undeclared (runs in the " \
      "stack's project, but its compose file doesn't name it), unknown (the reporter has gone quiet) or unreported " \
      "(nothing reports on the host). started_by_hand is a stack that runs, with none of its containers started by " \
      "doco-cd. undeclared lists what a host runs that no deploy file declares, by Compose project (null for what " \
      "Compose didn't start), which isn't a fault. Each container gives its image, the digests it was pulled by, " \
      "Docker's state and status, its image's version label, and the deployment and commit doco-cd deployed it at, " \
      "to set beside the source's commit_sha. Whether each image is current is in list_updates."
    annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)
    input_schema(
      properties: {
        host: { type: "string", description: "Just this host, as its .doco-cd.<host>.yml or its reporter names it." }
      }
    )

    def self.call(host: nil, server_context: nil)
      PedantMcp.ok(Readout::Deployments.new.to_h(host: host.presence))
    rescue Readout::NotFound => error
      PedantMcp.error(error.message)
    end
  end
end
