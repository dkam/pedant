# 0049: A list_stacks tool says what each host runs, beside what git says

**Date:** 2026-12-12
**Status:** Accepted
**Issue:** dkam/pedant#16 (step 4)
**Builds on:** ADR 0025 (the MCP server), ADR 0046 (each host reports what it
runs), ADR 0048 (the stacks page)

## Context

On 2026-12-12 every host got a fleet reporter (Booko/booko-services#171). The
stacks page then showed what each host runs beside what git says, but only in
a browser, signed in. An agent asking "is the stack on hetz01 running the
image git names?" or "what runs on wss01 that nothing declares?" had no way
to ask Pedant. It had to run Pedant's readout in its container on grab01,
over SSH. ADR 0046 left the MCP tool for later.

## Decision

A seventh MCP tool, `list_stacks`, reads `Readout::Deployments`, which the
stacks page also reads, grouped by host. `host` narrows it to one host. A host
that isn't there is a tool error naming the hosts that are.

- **`sources`:** for each source, the commit its deploy files were read at,
  any note on the reading, and the folders with a compose file that no deploy
  file deploys (`undeployed`).
- **`problems`:** what's wrong in the deploy files, as the page shows it.
- **`hosts`:** each host says whether it has a deploy file and a reporter,
  and whether it's reporting now, when it last did, and its architecture.
  - **`stacks`:** each stack names its source, deploy file and folder, and
    whether doco-cd started none of it (`started_by_hand`). Each of its
    services gives the image git names and the status the page shows, as a
    word (`running`, `differs`, `missing`, `stopped`, `uncertain`,
    `undeclared`, `unknown` or `unreported`), plus its containers.
  - **`undeclared`:** what the host runs that no deploy file declares, by
    Compose project.
- **Each container** gives what its reporter picked out (ADR 0046) and
  nothing more: its name and image, the digests it was pulled by, Docker's
  state and status, when it was made, its image's version and revision
  labels, and doco-cd's deployment, commit and repo.

**Every tool's answer is now compact JSON, not indented.** On 2026-12-12 the
whole fleet came to 81 KB indented and 48 KB compact, near where an MCP
client starts cutting answers short. The other tools' answers are small, and
a client reads JSON either way.

The readout names each field in its `to_h`, as the others do. The endpoint
test calls `list_stacks` among the tools whose answers must hold no secret,
with a host report in place.

## Rejected

- **Group by source or by image too, as the page does.** Every container
  and stack is already in the host grouping, and an agent can regroup them.
  An image's versions across the fleet are worth a tool of their own when
  Pedant asks registries about newer versions, and they'd carry that answer.
- **Fold it into `list_sources`.** That answers "is Pedant reading this
  repo?". This one answers "what runs where", and on a host with no deploy
  file it has nothing to do with a source.
- **Leave out a container's empty fields, or digests its image already
  names.** Together they saved under a tenth, and a field that's sometimes
  missing is harder to read than one that's null.
- **Leave out the containers no deploy file declares.** On wss01 and wss02,
  that's everything. "What runs there" is the question.

## Consequences

- "What runs where, at which version, and does git agree?" takes one tool
  call. Before, it took SSH to grab01 and Pedant's readout run by hand.
- The answer for every host is long: hetz01 alone runs over forty
  containers, and the fleet came to 48 KB. Ask for one host when one will
  do. If the fleet outgrows a single answer, the hosts can be paged.
- When Pedant compares the commit doco-cd deployed with the source's (#16's
  "behind" and "deploying"), each container's `deployed_sha` is already here
  to set beside the source's `commit_sha`.
