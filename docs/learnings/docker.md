# Docker

Facts about reading container state, as Pedant's SSH inventory does. Verified
with a throwaway busybox container on 2026-10-04.

## Facts

**`docker inspect` returns environment variables in plaintext, secrets
included.** `.Config.Env` holds every `-e` / `env_file` value as `NAME=value`.
Anything that stores raw `docker inspect` output stores the host's secrets.

**`docker ps --format '{{json .}}'` doesn't include the environment.** Its
fields are `Command, CreatedAt, HealthStatus, ID, Image, Labels, LocalVolumes,
Mounts, Names, Networks, Platform, Ports, RunningFor, Size, State, Status`.
`Labels` includes the labels a container inherits from its image, so the
`org.opencontainers.image.version` / `.revision` labels are available from
`docker ps` alone. (Verified 2026-10-04 against Pedant's own image, which sets
them in its Dockerfile.)

**`docker inspect --format` selects fields on the host**, so fields left out
never cross the SSH connection. Prefer
`docker inspect --format '{{json .Config.Labels}} {{.Image}}' …` to a full
`docker inspect` that gets filtered afterwards.

**Docker's two lists carry no environment, but the rest of its GETs aren't
safe.** `/containers/json` and `/images/json` have no `Env`, and the second
gives each image's `RepoDigests`. A container's entry does have its `Command`,
mounts and every label, so pick fields out of it. Allowing `GET /containers/*`
through a socket proxy also allows `/containers/{id}/json` (`inspect`),
`archive` and `export`, which read files out of any container. Allow exact
paths. (Verified 2026-12-11 on Docker 29.10.1.)

**A container's `Image` in `/containers/json` becomes an id (`sha256:…`) once
its tag names another image,** so the tag it was started from is gone from the
list. Its image's `RepoDigests` still say what it was pulled as.

## Check

```sh
docker run -d --rm --name envtest -e API_TOKEN=s3cret busybox sleep 30
docker inspect --format '{{json .Config.Env}}' envtest      # shows API_TOKEN=s3cret
docker ps --filter name=envtest --format '{{json .}}'       # no Env field
docker rm -f envtest

# inherited image labels show in docker ps (any image with LABELs)
docker run -d --rm --name labeltest --entrypoint sleep <labelled-image> 30
docker ps --filter name=labeltest --format '{{.Labels}}'
docker rm -f labeltest

# the lists carry no environment; archive, a GET, reads a file from a container
S=/var/run/docker.sock
curl -s --unix-socket $S http://d/containers/json | grep -c '"Env"'      # 0
curl -s --unix-socket $S http://d/images/json | grep -o '"RepoDigests":[^]]*]' | head -1
docker run -d --rm --name gettest busybox sleep 30
curl -s --unix-socket $S 'http://d/containers/gettest/archive?path=/etc/hostname' | tar -t
docker rm -f gettest
```
