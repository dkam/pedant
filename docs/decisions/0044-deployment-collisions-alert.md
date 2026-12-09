# 0044: Two stacks claiming the same thing on a host is alerted

**Date:** 2026-12-09
**Status:** Proposed
**Builds on:** ADR 0020 (alerts as built), ADR 0030 (a source is a repo), ADR
0032 (deployments read from git at the synced commit)

## Context

ADR 0030 makes the same stack name declared for the same host in two sources
an error, and `Deployments::Desired` shows it on the deployments page. Nobody
is told, though, and a name collision isn't a deploy that fails. doco-cd takes
over a running compose project with the same name and recreates it to its own
compose (misc01, 2026-11-24: a hand-started `redis-booko` on :6380 was
replaced by #32's on :6381 within seconds of the merge). Whichever deploys
last wins, silently, and nothing on the page is seen until someone looks.

A name isn't the only thing two stacks can both claim on a host. A container
name and a published port can be held by one container at a time, so the
second to deploy fails. A volume or network with an explicit `name:` isn't
prefixed with its project's, so two stacks that both create one share it.

This matters more now that a host can take deploys from more than one repo
(ADR 0042: shelflife-infra on hetz01, beside booko-services), and could run
more than one doco-cd. Every repo that deploys to a host is root on it, so
there's no isolation to rely on. A clash has to be noticed.

## Decision

**A collision is alerted once when it appears, and once when it's gone,**
through the same channels as a monitor's outage. It's one of these, on one
host, across every source's `.doco-cd.<host>.yml` (`Deployments::Clashes`):

| Kind | Clashes when |
|---|---|
| `name` | Two declarations of a stack have the same name, in two files or one |
| `container_name` | Two services have the same `container_name` |
| `port` | Two services publish a host port in common, with the same protocol, on the same address or with one on an address that covers the other's |
| `volume` | Two stacks create a volume with the same `name:`: each declares it, a service it starts mounts it, and neither marks it `external` |
| `network` | The same, for a network a service joins |

- **A stack declared twice is one clash of its name,** not also one for each
  port and volume in it: each claim counts once per stack name.
- **External means "someone else's, on purpose".** One stack creating a
  network and the others joining it as `external` is how Caddy reaches the
  apps, so it isn't a collision. Two creating it is.
- **An address covers another as Docker binds them.** No address is every
  one. `0.0.0.0` is every IPv4 one and `::` every IPv6 one, which Docker binds
  apart: `8080:80` binds both. So `127.0.0.1:8080` and `0.0.0.0:8080` clash,
  `127.0.0.1:8080` and `10.0.0.1:8080` don't, and nor do `0.0.0.0:80` and
  `[::]:80`.
- **Ports that clash are one collision,** named by the ports they span, on
  the widest address among them: `8080/tcp`, `0.0.0.0:8080/tcp`, or
  `127.0.0.1:8080/tcp` for two stacks on that address alone. Two groups on
  one port at different addresses are two collisions.
- **A port that isn't published claims nothing:** a container port alone, or
  `127.0.0.1::80`, which takes any free one.
- **A value is compared as compose fills it in.** A `${VAR}` comes from
  plaintext env files, as an image's does (ADR 0032). One Pedant can't fill
  in is left out, since it can't be compared.
- **Compose files are read as YAML 1.2,** as compose reads them. Psych reads
  an unquoted `22:22` as a base-60 number (`learnings/yaml.md`), which would
  lose the port (`Deployments::Compose::Yaml`).
- **Compose's rules are Pedant's own, in one place:** `Deployments::Compose`
  merges a stack's files, applies its profiles and reads its claims, with
  `Compose::Yaml` beneath it and `Deployments::Variables` filling in `${VAR}`.
  `Deployments::Desired` keeps doco-cd's side: which files, which profiles,
  and where the variables come from. Only what Pedant uses is read, and what
  it doesn't follow (`include`, `extends`) is noted.
- **Files merge as compose merges them.** A later file's ports, volumes and
  networks are added to the earlier ones', unless it marks them `!override`,
  and `!reset` removes a setting. Other settings override.
- **Only what compose would create is claimed.** Compose leaves out a volume
  or network that no service it starts uses, so one used only by a service in
  a profile that isn't enabled claims nothing. A service with no `networks:`
  joins `default`, and one with a `network_mode` joins none.
- The alert names the host, what's claimed, and every stack and service that
  claims it. It links to the deployments page, which lists the same clashes
  with its problems.
- The check runs every minute (`Deployments::CheckCollisionsJob`), reading
  each source at the commit its last sync recorded, as the page does.

**An open collision is kept in SQLite** (`deployment_collisions`), so it's
alerted once rather than every minute. It's worked out from git, so a wiped
database loses only history: the next check opens each collision again, and
alerts it again.

**A collision isn't resolved while what its host's deploy files declare isn't
all known** (`Desired#settled_on?`). Its stacks would be missing for that
minute only, and the collision would be resolved and then raised again. That's
so while:

- any source's deploy files can't be read: it hasn't synced yet, it synced at
  a commit that's gone from the checkout, or git couldn't read a remote's
  checkout. A path source that isn't a git checkout has no deploy files, so it
  doesn't hold anything back.
- one of the host's deploy files, or the compose or env files they name, has
  a problem, such as YAML that doesn't parse. doco-cd doesn't deploy a stack
  it can't read, so what runs is as it was, clash and all. A problem on one
  host doesn't hold back another's.

Two checks that overlap both see a collision gone, so it's resolved only if
it's still open, and only the check that resolves it alerts.

**No reminders.** A collision doesn't get worse while it stays, and it stays
on the deployments page until it's fixed.

**Only stacks a deploy file declares are seen.** A compose project run by
hand, such as booko-services' `hetz01/gitea/` or its Caddy, isn't, though
those hold hetz01's ports 80 and 443 and its shared networks. Seeing them
needs either the repo's layout (every `<host>/<stack>/compose.*` taken as
running there), or the running state from the hosts, which the SSH inventory
(undecided, ADR 0004) or doco-cd's API would give. That's left for when one
of those is chosen.

## Alternatives considered

- **Alert on every problem the deployments page shows,** such as a file that
  doesn't parse or a stack with no compose file. Rejected for now: those stop
  doco-cd deploying, so nothing running changes, and drift will show it. A
  collision changes what runs, or stops it.
- **A shared network is always a collision.** Rejected: joining another
  stack's network as `external` is the usual way to reach it, so every proxy
  setup would alert.
- **Count every port in a range as its own collision.** Rejected: two clashing
  ranges would raise one alert per port. A group of ports that clash is one
  collision, named by the ports it spans (`5000-5010/tcp`).
- **Claim every volume and network a file declares.** Rejected: one that only
  a disabled profile's service uses is never created, so it would raise a
  collision that isn't on the host.
- **Check open pull requests too,** before the merge deploys. That's where a
  check prevents a collision rather than reports one, and it should come. It's
  left to the PR previews milestone (ADR 0002): telling an open PR from a
  merged or closed one needs the forge's API, and saying so on the PR would be
  Pedant's first write to the forge. The check reads one commit per source, so
  it can run on a PR's head as well.
- **A gem for compose files.** None on rubygems.org reads the compose spec
  (checked 2026-12-09): `docker-compose` wraps the CLI for Rake,
  `docker-compose-api` reads the old v1 format and is unmaintained, and
  `dependabot-docker_compose` reads image tags only.
- **`docker compose config --format json`,** compose's own reading through
  compose-go, with every merge, `include` and `extends` followed. Rejected:
  - It reads files from disk, and Pedant reads each source at its synced
    commit through git (ADR 0032), so every check would write the tree out
    first.
  - It fills in `${VAR}` from the process's environment, which is Pedant's,
    with `SECRET_KEY_BASE` in it. A compose file naming one would put it on
    the deployments page, unless every call ran with an empty environment.
  - Pedant's image would need the Docker CLI and the compose plugin, to read
    a handful of fields.
- **Remember open collisions in the alerts table,** with a key column.
  Rejected: "is this still open" would be a query over history every minute.
- **Reminders, as for an outage.** Rejected, as above. `remind_every` belongs
  to a monitor, and a collision has no monitors.yml entry to set it in.

## Consequences

- `Alert` gets two kinds: `collision` and `collision_resolved`. ntfy sends the
  first at high priority. Both channels and the alerts page link to the
  deployments page, and `recent_alerts` names the host, what's claimed and
  who claims it.
- The first check after this is deployed alerts every collision that already
  exists, once.
- A collision that changes shape is resolved and opened again: a port range
  that grows is named by its new span.
- Fixing a collision across two repos is two PRs (ADR 0030), and the alert
  says which stacks to change.
