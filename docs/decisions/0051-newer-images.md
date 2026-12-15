# 0051: Pedant asks the registries what's newer than what runs

**Date:** 2026-12-15
**Status:** Accepted
**Issue:** dkam/pedant#26 on Gitea
**Builds on:** ADR 0046 (each host reports what it runs, with its digests), ADR
0048 (the stacks page), ADR 0050 (a monitor's page shows its stack)

## Context

Pedant says whether each host runs the image git names. It didn't say whether
that image is out of date, which git can't say either. Two things can be true of
an image that runs: a newer release is out, or its tag has been moved to a newer
build, as `2-alpine` is and as a fixed version is when its base image gets a fix.

A trial against the registries on 2026-12-15 asked about every tag that ran. It
took 41 seconds for 35 tags, with no account, and 29 were answered.

## Decision

**`ImageTag` keeps what a registry last said about each tag that runs:** the
digest it points to now, the newest release in the same major version, and the
newest in a later one. One row for each repository and tag, with only the latest
answer. It's observed, and asking again rebuilds it, so it's in SQLite and nothing
goes in git.

**Whether a container is behind is worked out when a page is read**
(`Readout::Updates`), from the row and the host's report. A deploy shows
straight away.

**Each tag is asked about once a day,** and three hours after a failure. The job
runs every ten minutes, because a version that was just deployed has no answer
yet. A failed check keeps the last answer for three days. Nothing is asked while
Pedant itself is offline.

**A release is compared only with tags written the same way:** the same `v` or
none, as many numbers, and the same suffix. `6.44.1-alpine` is compared with
`6.84.0-alpine`, and not with `6-alpine` or `6.84.0`. If a repository has no
other tag like it, Pedant can't tell.

**It's shown beside the version, on the stacks page and a monitor's page.**

| | |
|---|---|
| A newer release in the same major version | "6.84.0 is out", in blue |
| A later major version | "6.0.0 too", in grey |
| The tag points to another image, and no newer release is out | "rebuilt since", in blue |
| Pedant can't say | "can't tell if it's current", in grey, with why in its title |
| None of these | Nothing |

Blue is a new colour role, `info`, for news that isn't a fault.

**"Can't tell" is never left out,** since silence means current. It covers an
image built on its host, one run by digest alone, a registry that refused, and a
tag that doesn't say what's newer, such as a commit.

**The registry is asked for headers and tag lists, never for an image,** which
Docker Hub doesn't count against its pull limit. What it answers is read up to a
limit, and the token it hands out goes only to that registry, over HTTPS. An
image built on its host is never asked about, so its name isn't sent anywhere.

## Alternatives considered

- **Orange for a newer release and red for a major one.** Rejected: on these
  pages orange and red say that something is wrong, such as a stopped container.
  A later major version is also often one to stay off for months, and an orange
  that's always there stops being noticed. They're kept for known holes (#15).
- **Alerts.** Not yet: over half of what was answered was behind on the first
  day.
- **Renovate, or another bot that opens pull requests.** It would know what git
  names and not what runs, and it needs to be set up in each repo. Pull requests
  that bump a version can come later, from what this finds.
- **Keep every tag, or a history.** Rejected: one repository had over four
  thousand, and nothing here needs more than the newest.
- **Work out "behind" in the job and store it.** Rejected: it would be wrong
  from each deploy until the next check.

## Consequences

- Private images say "can't tell" until Pedant can be given a registry's
  read-only token.
- "The same major version" is a rule of thumb. For some software the step from
  8.0 to 8.4 is a migration, and for other software 6.44 to 6.84 is routine.
- `list_stacks` doesn't say any of this yet. Its answer is already long (ADR
  0049), so it may suit a tool of its own.
