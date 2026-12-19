# 0053: A list_updates tool says which running images are out of date

**Date:** 2026-12-19
**Status:** Proposed
**Issue:** dkam/pedant#27 on Gitea
**Builds on:** ADR 0025 (the MCP server), ADR 0049 (`list_stacks`), ADR 0051
(Pedant asks the registries what's newer)

## Context

Since 0.20.0 Pedant asks each registry once a day what's newer than each image
that runs (ADR 0051). The stacks page and a monitor's page say so beside the
version. Over MCP, nothing did. ADR 0051 left `list_stacks` alone, because its
answer was already about 52 KB for the fleet, and suggested a tool of its own.

On 2026-12-19, an agent asked "can you see the out-of-date packages via MCP?"
looked through `list_stacks`' fields, found nothing, and learned that Pedant
knows only by reading ADR 0051 in Pedant's source.

## Decision

**An eighth tool, `list_updates`,** reads through `Readout::Updates`, and asks
it about each service's containers just as the pages do. It holds no logic of
its own. `host` narrows it to one host, and a host that isn't there is a tool
error naming the hosts that are, as in `list_stacks`.

**One entry for each image (repository and tag), with where it runs.** An update
is a fact about a tag, and one pull request acts on it in every stack that runs
it: booko-services#216, "Every tuber on 0.35.0", changed seven stacks. Each
image gives:

- `image`, as it runs, and its `version` label
- `release`: the tag of the newest release in the same major version, when
  that's newer than what runs. It's the whole tag, `6.84.0-alpine`, as a compose
  file names it, where the pages say `6.84.0`.
- `major`: the tag of the newest release in a later major version
- `unknown`: why Pedant can't tell, in the words the pages put in a title
- `checked_at`: when the registry last answered about its tag. That's when what
  the entry says was true, which a failed check since doesn't change.
- `runs`: each place it runs, with its `host`, `stack` (the Compose project,
  for what no deploy file declares), `service`, and `source` and `working_dir`:
  the repo and folder of the compose file that a pull request would change.
  `rebuilt` is each place's: true when the tag now points to another image than
  that host pulled. Hosts pull at different times, and in #26's trial three
  hosts ran three builds of `caddy:2-alpine`. As on the pages, it's false while
  a newer release is out.

**Images come in order:** a newer release, then rebuilt somewhere, then only a
later major version, then can't tell. **`counts` covers every image that runs,**
each under the first of `release`, `rebuilt`, `major`, `unknown` and `current`
that applies, so they add up to the images that run. A current image is left
out of the list and counted. "Can't tell" is never left out, so an empty list
can't be read as "nothing was checked".

**`not_reporting` names the hosts whose reporter has gone quiet or that have
none.** Pedant knows nothing of what runs there, and without it, `host:
"wss01"` on a quiet host would answer an empty list that reads as "current".

**Agents find it from the places they already look.** The server's instructions
say "list_updates says which running images are out of date, and why when
Pedant can't tell." `list_stacks`' description, where an agent looks for
versions, ends "Whether each image is current is in list_updates."

Like every tool, it only reads. Once private registries have tokens (#26), a
token and anything else about a registry's login stays out of the answer.

## Alternatives considered

- **Put it in `list_stacks`,** as #26 planned. Rejected: that answer is already
  the longest, with every container's fields, and an agent asking "what's out
  of date?" would have to read all of it to find the few that are.
- **One entry for each service,** as the first draft of #27 had it, and as the
  readout worked. Rejected: `tuber:0.35.0` would say the same thing seven times,
  and an agent opening one pull request would have to group them again.
- **`rebuilt` on the image.** Rejected: it's true of a host's pull, not of the
  tag.
- **Count an image under every kind that applies,** such as `release` and
  `major` both. Rejected: the counts would no longer add up to the images that
  run. The entry still gives `major`.
- **List current images too.** Rejected: `counts` says how many, and
  `list_stacks` says what they are.

## Consequences

- "Which stacks are out of date, and where's the compose file?" is one call.
- An image Pedant can't ask about, one built on its host or run by its digest,
  is grouped by its reference as it runs.
- Private images say "can't tell" until Pedant can be given a registry's
  read-only token (#26).
- The list starts long. In #26's trial, 17 of the 29 tags that were answered
  had a newer release, and the ones that weren't are listed too. It's said once
  for each image, without a container's fields, so it's shorter than
  `list_stacks`.
