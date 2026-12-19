# 0054: Pedant says when a newer Pedant is out

**Date:** 2026-12-19
**Status:** Proposed
**Builds on:** ADR 0034 (the versions footer), ADR 0051 (Pedant asks the
registries what's newer), ADR 0053 (`list_updates`)

## Context

Pedant is deployed by hand: a release publishes `ghcr.io/dkam/pedant:vX.Y.Z`,
and grab01 runs it once someone moves the pin in booko-services. Between the
two, nothing said that the Pedant running was behind. `about` and the footer gave
its version, and compared it with nothing.

Pedant already knew. grab01's fleet reporter lists Pedant's own container, with
its image's revision label, and Pedant asks ghcr.io about that tag once a day,
as it does every image that runs (ADR 0051). From 0.22.0, `list_updates` would
have said "v0.22.0 is out" of it, as one line among grab01's images, with
nothing to say that the line was Pedant itself. It would also have said it up to
a day after the release.

## Decision

**Pedant finds itself among what the hosts report by its revision label,** the
commit it was built from, which is also its own revision
(`config/initializers/revision.rb`). It's the first running container with
that label, on a host whose reporter is current. Nothing new is asked of a host
or a registry. With no revision of its own, as in development and tests, or with
no host that reports running it, Pedant can't tell, and says so.

**What's newer is worked out as for any other image,** by `Readout::Updates`,
and said in four places:

- **`about`** gives `host` and `image`, where it runs and as which image, and
  `update`, with `list_updates`' fields (`release`, `major`, `rebuilt`,
  `unknown` and `checked_at`). `update` is null when it's current.
- **The MCP server's instructions start with a sentence while a newer Pedant
  is out:** "This Pedant is out of date: it runs as
  ghcr.io/dkam/pedant:v0.21.0 on grab01, and v0.22.0 is out." Every agent reads
  the instructions when it connects, so it learns this without asking. There's
  no sentence when Pedant is current or can't tell. `about` says which.
- **The footer** says it beside Pedant's version, in the stacks page's words and
  colours (ADR 0051): "v0.22.0 is out" in blue, and "can't tell if it's current"
  in grey, with why in its title.
- **Pedant's own tag is asked about every hour,** not every day, so a release
  shows within the hour. Every other tag is still asked about once a day.

The server is built for each request, so the lookup runs for each one. It reads
only the hosts' reports and the image tags, not git. A failure in it is
reported, and the instructions go out without the sentence, so it never stands
in the way of an answer.

## Alternatives considered

- **Ask GitHub, or ghcr.io, for the newest release directly.** Rejected: the
  registry is already asked, in the same way as for every image. A second path
  would be one more thing to keep working.
- **Find itself by its version, or by its image's name.** Rejected: a version
  label says less than a commit, and the image's name doesn't tell this
  Pedant from another one built from the same repository.
- **Put "can't tell" in the instructions too.** Rejected: every development
  Pedant would start with it, and an agent would learn to skip the first
  sentence. The instructions speak only when there's something to do. `about`
  always answers, and the footer shows "can't tell", as the pages do.
- **An alert.** Rejected: the owner makes the releases, so a new one isn't news
  to them, and ADR 0051 keeps updates out of alerts.

## Consequences

- An agent that connects to an out-of-date Pedant is told so before it calls
  anything, along with which host to update and from which image.
- Pedant can say this only while a reporter on its own host sees it. The footer
  of a development Pedant says "can't tell if it's current".
- Pedant asks ghcr.io about its own tag 24 times a day, rather than once.
