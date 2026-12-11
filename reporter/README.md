# Fleet reporter

Tells Pedant what a host runs, every minute. With one on each host, Pedant's
deployments page shows what runs beside what git says should (ADR 0046).

It sends each container's name, image, image digests, state, when it was made,
its Compose project and service, its image's version labels, and doco-cd's
deploy labels. It sends nothing else: no environment, command line, mounts or
other labels.

It's two containers:

- **`docker`** has the Docker socket and no network. It's
  [wollomatic/socket-proxy](https://github.com/wollomatic/socket-proxy),
  answering three read-only lists and nothing else.
- **`reporter`** runs `report.rb` on the plain Ruby image. It has the network,
  and only the other container's filtered socket.

## Adding a host

The host should name its stacks in a `.doco-cd.<host>.yml`, and that `<host>`
is the name to use below. One without a deploy file shows too, with everything
it runs as undeclared.

1. **Copy this folder into your stacks repo.** One copy does for every host.
2. **Make a token,** on the host, so it never leaves it:

   ```sh
   token=$(openssl rand -base64 24 | tr '+/' '-_'); umask 077
   printf 'PEDANT_URL=http://pedant\nPEDANT_TOKEN=%s\n' "$token" > .env
   printf 'sha256:%s\n' "$(printf %s "$token" | openssl dgst -sha256 -r | cut -d' ' -f1)"
   ```

   Set `PEDANT_URL` to where Pedant takes pushes. Don't commit `.env`.
3. **Add the host's monitor** to a `monitors.yml` in the stacks repo, with the
   digest the last command printed:

   ```yaml
   monitors:
     misc01-fleet:
       name: misc01 fleet report
       push: sha256:…
       interval: 1m
       grace: 5m
       reports: misc01
   ```
4. **Start it,** with `docker compose up -d`, once Pedant has read the monitor.
   A push that Pedant doesn't know yet is refused, and tried again a minute
   later.

If the reports stop, the monitor goes down and alerts, and the deployments
page shows the host as unknown.
