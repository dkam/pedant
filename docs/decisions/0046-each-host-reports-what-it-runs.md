# 0046: Each host reports what it runs

**Date:** 2026-12-11
**Status:** Accepted
**Closes:** dkam/pedant#7 (the SSH inventory, ADR 0004)
**Builds on:** ADR 0007 (Pedant never stores a secret), ADR 0012 (push
monitors), ADR 0014 (an outbound-only agent), ADR 0032 (what a host should run)

## Context

The deployments page shows what git says each host should run (ADR 0032). It
needs the other half: what runs. Dan chose a reporter on each host that pushes
to Pedant (dkam/pedant#16, 2026-11-24), over SSH from grab01, which needs a key
to every host, and over doco-cd's API, which needs a port and an API key on
every host.

Seeing newer versions and matching CVEs (#15) need it too: many images are
`:latest`, or run from stacks doco-cd doesn't deploy, so git can't say which
version runs.

## Decision

**A fleet reporter (`reporter/`) on each host pushes its list of containers to
Pedant every minute, as the body of an ordinary push.** A push monitor in
monitors.yml says which host it reports:

```yaml
misc01-fleet:
  push: sha256:…
  interval: 1m
  grace: 5m
  reports: misc01
```

- **It's a push monitor, so most of it already worked:** the token and its
  digest, pushes only from the tailnet (ADR 0027), and an alert when it goes
  quiet. It needs nothing new in grab01's Caddy, which passes only
  `/api/push/*` from the tailnet.
- **One monitor per host.** A second one naming the same host, in any source,
  is an error at sync.
- **A push to it with no usable report is down,** saying why. The reporter
  pushes `status=down` itself when Docker doesn't answer.

### What leaves the host

Each container's name, image, image digests, state, when it was made, Compose
project and service, the image's version and revision labels, and doco-cd's
deployment, commit and repo labels; and the host's architecture. Pedant picks
the same fields out again when it stores them, so a reporter that sent more
would still not get an environment into the database.

### Docker's socket, and no `inspect`

Whatever can use Docker's socket is root on the host, so the stack is two
containers. One holds the socket and has no network: a socket proxy that
answers three paths, `/version`, `/containers/json` and `/images/json`. The
other has the network and only the proxy's socket, and runs as nobody.

**The proxy doesn't allow `inspect`,** which the plan did. Docker's lists carry
no environment and `inspect` does, so leaving it out means that the reporter
can't read a secret even if it's taken over. The lists give everything the
page needs. What it costs:

- **No restart count or start time,** which #11 (crash loops) wants. Docker's
  `/events` list would give it those without an environment, as one more path.
- **A container whose tag has moved shows as a digest.** Docker's list gives
  its image's id instead of the tag it was started from.

Allowing `containers/.*`, as socket proxies usually suggest, would be worse
than `inspect`: it includes `archive` and `export`, which read any file in any
container (`learnings/docker.md`).

### What the page says

`Deployments::Running` is the running side, and `Readout::Deployments` compares
it with git's, service by service: running, image differs, not running,
stopped, not in git, or can't compare.

- **By digest if git gives one,** since a tag can move, and otherwise by name
  and tag.
- **A host that has gone quiet is unknown, never drifted.** So is one that has
  never reported.
- **A container no deploy file declares isn't a fault.** It's listed, folded
  away, because most of each host is like that until its stacks move to doco-cd.

Only the latest report is kept (`host_reports`). Wiping it loses nothing that
the next minute doesn't bring back.

## Alternatives considered

- **An endpoint of its own for reports.** Rejected: it would repeat the push
  monitor's token, address check and silence alarm, and need a change to
  grab01's Caddy.
- **`docker:cli` and a shell script,** as the plan had. Rejected: `docker ps`
  can't print a container's image id, so finding its digests would need
  `inspect`. Ruby's plain image reads the lists directly.
- **Publish the reporter as an image.** Not now: it's one file. Copying it into
  the stacks repo keeps it in git, as host-reporter is (ADR 0023).
- **Ship it in Pedant's own image.** Rejected: every host would carry Pedant's
  gems, and every host's CVE list (#15) would be Pedant's.

## Consequences

- Pedant must be released before any stacks repo uses `reports:`. An older
  Pedant rejects the entry as an unknown field.
- `reporter/` is copied into a stacks repo, so a change to it here reaches the
  hosts only when it's copied again.
- A merge shows as "image differs" for a minute or two, until doco-cd deploys
  it and the host reports. Nothing alerts on it.
- Not built yet: comparing the commit doco-cd deployed with the one git is at
  (#16's "behind", "deploying" and "not on main"), history, and the MCP tool.
