module PedantMcp
  class ListUpdates < MCP::Tool
    tool_name "list_updates"
    description "Which running images are out of date, as each registry last said: Pedant asks about each tag " \
      "once a day (ADR 0051), and the stacks page says it beside each version (ADR 0053). One entry for each image " \
      "(repository and tag), since one pull request updates it everywhere it runs: image, as it runs; version, its " \
      "image's version label; release, the tag of the newest release in the same major version, when that's newer " \
      "than what runs; major, the tag of the newest release in a later major version, often a migration rather than " \
      "an update; unknown, why Pedant can't tell, such as an image built on its host, one run by its digest, a tag " \
      "that doesn't say which releases are newer (a commit), a registry that refused, or not checked yet; " \
      "checked_at, when the registry last answered about its tag; and runs, each place it runs: host, stack (for " \
      "what no deploy file declares, its Compose project, or null if Compose didn't start it), service, and source " \
      "and working_dir, the repo and folder of the compose file that names it (null when no deploy file declares " \
      "the stack). A place is rebuilt when the tag now points to another image than that host pulled, so pulling " \
      "it again updates it; hosts pull at different times, so it's each place's. It's false when a newer release " \
      "is out. Images come in the order of counts: a newer release, rebuilt somewhere, only a later major version, " \
      "then can't tell. A current image is left out, and counted: counts covers every image that runs, each under " \
      "the first of release, rebuilt, major, unknown and current that applies. Can't tell is never left out. " \
      "not_reporting names the hosts whose fleet reporter has gone quiet or that have none, so what they run is in " \
      "neither."
    annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)
    input_schema(
      properties: {
        host: { type: "string", description: "Just this host, as its .doco-cd.<host>.yml or its reporter names it." }
      }
    )

    def self.call(host: nil, server_context: nil)
      PedantMcp.ok(Readout::Updates.new.to_h(host: host.presence))
    rescue Readout::NotFound => error
      PedantMcp.error(error.message)
    end
  end
end
