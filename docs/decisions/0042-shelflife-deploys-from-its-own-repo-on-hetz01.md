# 0042: ShelfLife deploys from its own repo, through doco-cd on hetz01

**Date:** 2026-12-08
**Status:** Accepted. Nothing is deployed yet: the host steps are Dan's.
**Amends:** ADR 0001 (one doco-cd per host, all polling booko-services)
**Builds on:** ADR 0030 (a source is a repo), ADR 0032 (deployments read from git)

## Context

- ShelfLife becomes one hosted, multitenant service at getshelflife.app, served
  from hetz01 behind Bunny's CDN (getshelflife/shelflife,
  `docs/infrastructure.md`). It replaces one deployment per account, such as
  dkam.getshelflife.app, which runs by hand from `~/shelflife-stacks` on
  hetz01.
- shelflife's docs had planned Booko-style deploy scripts, with kamal-proxy
  for a zero-downtime swap. Dan asked for ShelfLife to deploy through Pedant
  instead.
- doco-cd runs only on misc01 so far (dkam/pedant#8). hetz01 has none, and
  it runs Gitea.

## Decision

**ShelfLife's desired state lives in `shelflife/shelflife-infra` on Gitea.**
- It's renamed from shelflife-stacks, which held the old per-account stacks.
- It's laid out as booko-services is: `.doco-cd.hetz01.yml`, `hetz01/shelflife/`,
  SOPS files encrypted to hetz01's key and Dan's, and a `monitors.yml`.

**hetz01 gets doco-cd, polling that repo with `target: hetz01`.**
- It runs from booko-services' `hetz01/doco-cd/`, because it's hetz01's and
  shared with the other services there. The same goes for hetz01's Caddy.
- booko-services joins its `poll.yaml` when hetz01's first stack there moves
  to doco-cd.
- ADR 0001's "all polling booko-services" now reads: each host's doco-cd polls
  the repos whose stacks run on it.

**Pedant reads shelflife-infra as one more source.** That gives it
ShelfLife's monitors, and its `.doco-cd.hetz01.yml` beside booko-services' on
the deployments page. No code changes.

**Images are built by CI, and a deploy is a commit.**
- getshelflife/shelflife's GitHub Actions pushes every commit on main to
  `ghcr.io/getshelflife/shelflife:<commit SHA>`.
- A deploy is a shelflife-infra commit that pins one of those tags.
- doco-cd pulls with a `read:packages` token, mounted as its Docker config.

**A deploy restarts the container, and Caddy holds requests meanwhile.**
- hetz01's Caddy proxies to Puma with `lb_try_duration 30s`, and not through
  Thruster. Puma opens its port only once Rails has loaded (Puma 8.1,
  `Runner#load_and_bind`), so a dial during a deploy is refused and Caddy
  retries it. Thruster listens at once and answers 502 until Puma is up.
- The web container runs `db:prepare`, then Puma. The image's entrypoint would
  seed the database on every start.
- **Tested locally on 2026-12-08** with Docker 29 (hetz01 runs 29.10):
  - Caddy sat in its own bridge network and dialled the host's tailnet
    address, as hetz01's does.
  - Over two recreates under load (about 240 GETs and 240 POSTs each), none
    failed. The slowest request took 2.8 s.
  - The same test through `127.0.0.1` gave 30 POSTs a 502. There, Docker's
    userland proxy accepts the connection and then drops it, and Caddy won't
    retry a POST it may already have sent.

## Alternatives considered

- **ShelfLife in booko-services, as `hetz01/shelflife/`.** One repo and one
  poll. Rejected: like Silo's silodrive-infra, ShelfLife is a separate
  service, with its own history, secrets and access.
- **The repo on GitHub, beside the code** (`getshelflife/shelflife-infra`).
  Rejected:
  - Write access to it is root on hetz01, so it belongs on the forge that
    already holds booko-services, under the same protection.
  - Pedant's forge adapter is Gitea-first (ADR 0002).
- **kamal-proxy and deploy scripts,** shelflife's earlier plan. It gives a true
  zero-downtime swap. Rejected: the deploy happens outside git, where Pedant
  can neither see nor make it. Caddy's retry costs a stall of about three
  seconds instead.
- **Images in git.booko.info's registry,** where `bin/build` pushed them.
  Dan chose ghcr.io: CI then needs no Gitea token, and hetz01 needs a ghcr read
  token instead.

## Consequences

- **Write access to shelflife-infra's `main` is root on hetz01,** next to Gitea
  and its registry. `main` is protected: pull requests only, merged by Dan.
- ADR 0001's open question matters more now: does doco-cd refuse to destroy a
  project it didn't deploy? It's still unanswered on misc01 (#8). Meanwhile,
  a `name:` in shelflife-infra that matches a running project, such as
  `gitea`, would take it over. The protection is review.
- A revert rolls back the image, not a migration.
- Once there are satellites, migrations move to a one-shot service that runs
  before web, because a satellite never migrates.
- Deploying from Pedant's own UI, by committing a new tag, isn't part of this.
  When it's built, shelflife-infra's image tag is a natural first target.
