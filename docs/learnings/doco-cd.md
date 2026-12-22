# doco-cd

Facts about doco-cd (github.com/kimdre/doco-cd), the agent that applies compose
stacks from booko-services (ADR 0001). **Read from its docs and examples, not
from running it.** Source: `main` as of 2026-10-04; latest release v0.123.0
(2026-09-29). Destroy, SOPS and the API were rechecked on 2026-11-22 against
v0.136.0 (2026-11-21), whose docs matched `main` that day. Doc paths below are
under `wiki/docs/` in that repo. Once the misc01 trial runs, confirm each fact
against a real instance and note it here.

## Permissions

**It runs as a container that mounts `/var/run/docker.sock`.** Every example
compose file does (`examples/*/server/compose.yaml`). Docker socket access is
root on the host: anything that can use the socket can start a privileged
container with `/` mounted. So:

- **Write access to the deployments repo's watched branch is root on every
  host running doco-cd.** A commit is a deploy, and a compose file can request
  `privileged: true` or bind-mount `/`.
- **The doco-cd image is root on every host.** Pin it by tag and digest; never
  track `:latest`.

**The image is distroless and has no shell.** Scripts run as init containers,
sidecars, compose lifecycle hooks, or scheduled jobs inside deployed containers
(`Advanced/Pre-Post-Deployment-Scripts.md`), never in doco-cd itself.

**One instance can deploy to many hosts through Docker contexts**
(`Advanced/Docker-Contexts.md`), over TCP, TCP+TLS or SSH. Over SSH, the key
must be **passphrase-free** (Docker's SSH transport runs non-interactively),
and Docker doesn't try every key, so each host needs its key named. We don't use
this (see ADR 0001): a central instance would hold root-equivalent SSH access
to every host, and every host's age key.

## Destroy and volumes: the defaults differ

From `Deploy-Settings.md` and `Endpoints/REST-API.md`:

| Path | Removes volumes by default? |
|---|---|
| `destroy: true` (shorthand) | **Yes**: `remove_volumes` and `remove_images` default to `true` |
| `destroy: {enabled: true}` (object) | **Yes**, unless it says `remove_volumes: false`. A key left out takes the same default as the shorthand, so always write it out |
| `auto_discovery.delete: true` (stack dir removed from git) | No: `auto_discovery.remove_volumes` defaults to `false` |
| `DELETE /v1/api/project/{name}` | **Yes**: `volumes` defaults to `true`; pass `?volumes=false` |
| MCP tool `destroy_project` | Takes a `volumes` argument; default not stated |
| Docker Swarm mode | `remove_volumes` is always `true` |

- **`remove_dir` is gone.** v0.123.0's docs listed it under `destroy`;
  v0.136.0's don't.
- **doco-cd destroys only a stack it deployed from the same source** (the same
  repo, URL and source type). Missing, conflicting or ambiguous ownership skips
  the destroy and is reported as a conflict. That answers ADR 0001's question
  about a mistyped `name:`, on paper; test it in the misc01 trial.
- **`auto_discovery.delete` only removes stacks that auto-discovery found,** and
  only after a clean scan ("Failed scans do not authorize removal"). It keeps a
  stack it can't prove it owns, one running a newer commit, or one a sync window
  blocks.
- **Still undocumented in v0.136.0:** what happens when an explicit entry is
  simply removed from `.doco-cd.<host>.yml`.

## SOPS: where the plaintext ends up

From `Advanced/Encryption.md` and `Reference/Artifact-Storage.md`.

- **There is no ordinary checkout on the host.** Since v0.120.0, doco-cd keeps a
  bare mirror of each repo in its data directory (`DATA_MOUNT_PATH`, a host
  directory) and exports each revision to `<source>/artifacts/<revision>/`.
  Deployments run from that export.
- **It decrypts every SOPS file in that export before deploying,** so plaintext
  sits on the host's disk under `artifacts/<revision>/`, one copy per revision
  kept. Artifact GC keeps:
  - revisions still deployed,
  - the `ARTIFACT_GC_RETENTION_RECORDS` most recent,
  - anything younger than `ARTIFACT_GC_RETENTION_TTL`.
- **Compose refers to the file by its repo name** (`env_file: secrets.env`) and
  reads the decrypted copy. The values then sit in the container's environment,
  which `docker inspect` shows in plaintext (`docker.md`, ADR 0007).
- **Detection is by content** (`sops` and `ENC[`), **the format by
  extension:** a dotenv file must end in `.env`, or decryption fails.
- **A file this host has no key for is left encrypted,** logged at `debug`
  only, so one repo can hold every host's secrets. A deployment that uses such a
  file fails, naming it. A failed MAC check is logged as a warning.
- **The key:** `SOPS_AGE_KEY_FILE` pointing at a Docker secret is what the docs
  recommend (`SOPS_AGE_KEY` also works).
- **Taking a host's key away doesn't stop it deploying unchanged files.** It
  reuses the plaintext of an earlier revision from artifact storage. Run
  `sops updatekeys` or `sops rotate` so the file's content changes and needs a
  key again.

## API

- **Keys have roles** (by v0.136.0). They're listed in `API_KEYS` or
  `API_KEYS_FILE`, which can be SOPS-encrypted as binary, and sent in an
  `x-api-key` header.
  - Each key has a role (`read`, `inspect`, `write`, `full`, each including the
    last) or an explicit `permissions` list.
  - Only `full` (or `projects:delete`) can `DELETE` a project.
  - Keys load only at startup.
  - `API_SECRET` is gone, and doco-cd refuses to start while it's set.
  - ADR 0001's "its key is all-or-nothing, so consider Caddy in front" was
    written for `API_SECRET`. Roles now do most of what Caddy was for.
- **Pedant's key needs only `projects:inspect` and `runs:read`,** plus
  `poll:trigger` once it commits deploys (ADR 0001).
  - The docs warn that inspect "exposes raw Docker configuration, including
    container commands, labels, mounts, and Swarm service environment
    variables". They don't say whether a Compose project's inspect includes
    its environment.
  - Check that before Pedant reads it (ADR 0007).
- **Run history is in memory:** 50 runs per trigger and a seven-day TTL, not
  persisted. A restart loses it, which is why Pedant keeps its own history.
- A poll run triggered through the API counts as a manual deployment for sync
  windows.
- Restart and recreate exist per project, and per service for recreate.
- `OPENAPI_ENABLED=true` exposes the OpenAPI spec. Use it to find out whether
  `/v1/api/project/{name}` returns image labels (an open question in ADR 0001).

## Built-in MCP server

doco-cd has its own MCP endpoint at `/mcp` (`Endpoints/MCP-Server.md`).

- **Off by default** (`MCP_ENABLED: false`).
- Uses the same API keys, and their roles limit its tools.
- Its tools include deploy, stop, restart, scale and `destroy_project` (needs
  `projects:delete`), and the docs themselves warn that they're destructive.
- **Keep it off on our hosts.** Agents go through Pedant, which enforces "changes
  go through git" (ADR 0001) and never removes volumes. A doco-cd MCP endpoint
  would bypass both.

## Other features worth knowing about

- **Sync windows:** timezone-aware windows controlling when deploys may happen.
- **Cron-scheduled polling.**
- **Notifications need a separate Apprise API server,** one more container
  beside doco-cd (`caronc/apprise` in the example; no published port needed).
  doco-cd POSTs to `APPRISE_API_URL` when a deploy starts, finishes or fails,
  and on reconciliation, above `APPRISE_NOTIFY_LEVEL`. An unchanged failure is
  repeated only once per `APPRISE_NOTIFY_REPEAT_INTERVAL`. Title and body can
  be Go templates, the destinations can come from a file
  (`APPRISE_NOTIFY_URLS_FILE`), and Apprise gives up after 30s so it can't hold
  up a deploy. Apprise can send to ntfy, or POST JSON to Pedant.
  (`Advanced/Notifications.md`, v0.136.0, read 2026-11-24.) None are set up on
  misc01.
- **Prometheus metrics,** including MCP request metrics.
- **OCI artifacts** as a deploy source, as well as git.
- **Reconciliation:** event-driven, and it can restore workloads changed outside
  doco-cd.

## Check

```sh
gh api repos/kimdre/doco-cd/contents/wiki/docs/Deploy-Settings.md --jq .content | base64 -d | grep -n -A16 '### Destroy settings'
gh api repos/kimdre/doco-cd/contents/wiki/docs/Deploy-Settings.md --jq .content | base64 -d | grep -n -A6 '| `remove_volumes`'
gh api repos/kimdre/doco-cd/contents/wiki/docs/Advanced/Encryption.md --jq .content | base64 -d | grep -n "own copy\|artifact storage\|left encrypted"
gh api repos/kimdre/doco-cd/contents/wiki/docs/Endpoints/REST-API.md --jq .content | base64 -d | grep -n 'DELETE\|in memory\|API_KEYS\|`full`'
gh api repos/kimdre/doco-cd/contents/wiki/docs/Endpoints/MCP-Server.md --jq .content | base64 -d | grep -n 'MCP_ENABLED\|destroy'
gh api repos/kimdre/doco-cd/contents/examples/deployments-repo/server/compose.yaml --jq .content | base64 -d | grep docker.sock
```
