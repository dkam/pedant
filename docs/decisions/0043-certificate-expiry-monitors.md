# 0043: A certificate's expiry is a monitor of its own

**Date:** 2026-12-09
**Status:** Accepted
**Extends:** ADR 0016 (monitors defined in git), ADR 0021 (tcp monitors)

## Context

Rubberneck watches booko.com.au's certificate expiry, and rubberneck is being
retired (Booko/booko-services#69, dkam/pedant#25). Pedant's http check
verifies the certificate, so an expired one makes the monitor down, but only
once it has expired, with no warning before.

Caddy renews a certificate by itself once a third of its life is left: 30
days for Let's Encrypt's 90-day certificates. It keeps retrying if renewal
fails. So the failure worth catching is a renewal that has been failing for
weeks. An alert in the last days before expiry is too late.

## Decision

**A `tls: host` entry (or `host:port`, port 443 if none) makes a TLS
handshake and reads when the certificate expires.**

```yaml
monitors:
  booko-cert:
    name: booko.com.au certificate
    tls: booko.com.au
    warn_within: 14d      # the default
    down_within: 7d       # the default
```

- **The handshake is verified as a browser would:** against the system's CAs,
  and for the host name, which is also sent as SNI. A certificate that doesn't
  verify (expired, for another name, or from an unknown CA) is down, saying
  why.
- **What each state means:**
  - **up** while the certificate has more than `warn_within` left;
  - **warn** within `warn_within`, which doesn't alert (ADR 0019);
  - **down** within `down_within`, which alerts and reminds as any down does.
  - The message says when: "Certificate expires in 12 days, on 2026-12-21".
    That's how the expiry date reaches the monitor page and the MCP readout
    without a new column.
- **The defaults** are an hourly check, a 10s timeout and one retry. The rest
  are as for tcp (`remind_every`). A certificate changes slowly.
- **A host that can't be reached is down,** as for tcp. During an outage, that
  can mean a second alert beside the site's http monitor. With hourly checks
  and one retry, that only happens once an outage has lasted at least an hour.
- **It watches the certificate, not the service.** The site's http monitor is
  what says the site is down.

## Alternatives considered

- **Read the expiry in every HTTPS http check.** That needs no new entries.
  Rejected, because down on an http monitor is an outage. It would show on
  public status pages (ADR 0040), and in uptime, while the site works. And
  warn alone never alerts.
- **A separate alert kind ("expiring") on http monitors, leaving their state
  alone.** Rejected: it adds a second way to alert, with its own deduplication
  and reminders, for one signal.
- **Unknown, not down, when the host can't be reached,** to avoid the second
  alert in an outage. Rejected: unknown means Pedant couldn't tell because of
  its own connection (ADR 0008), and the heartbeat reports a monitor stuck in
  unknown as Pedant's own fault (ADR 0039).
- **Limits as a fraction of the certificate's lifetime,** since Let's
  Encrypt's lifetimes are shrinking. Not now: fixed limits work from 45 to 90
  days. A short-lived certificate (6 days) needs its own limits set.
