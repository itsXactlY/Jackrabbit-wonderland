# mazemaker-gateway (Jackrabbit-wonderland)

Phone-pairing provisioning for the Mazemaker stack: the bearer token, the TLS
cert, the mDNS advertisement, and the unit that runs the **ariadne device
gateway** on :8443 — the "Pair Mazemaker" screen the Mazemaker app scans.

> **The C++ ariadne gateway is the only generation.** This repo used to ship a
> Python gateway (`lan_gateway.py` — the old "Mazemaker Gateway" dashboard at
> `/`, no `/pair`, predates W13). Customers kept seeing that old dashboard
> after updates because the provisioning fell back to it whenever the machine's
> ariadne lacked `--gateway-adopt`. As of 2026-12-17 the Python generation is
> **deleted** (see git history before this commit): a machine without a
> gateway-capable ariadne now **aborts with build instructions** instead of
> silently serving the old page.

## What is in this repo

| File | Role |
|------|------|
| `install-apk-gateway.sh` | The orchestrator: provisions token + cert, installs `ariadne-gateway.service` + the retirement drop-in for any leftover Python unit, installs the mDNS unit, starts everything, verifies `/health agent=ariadne` and the advertisement. Idempotent; `--dry-run` prints every action. |
| `provision-apk.sh` | Mints `~/.mazemaker-gateway/gateway.token` + a self-signed cert and prints the pairing code/QR. Generation-agnostic: `ariadne --gateway-adopt` consumes exactly these files, so paired phones and the advertised fingerprint carry over. |
| `mdns-advertise.sh` + `systemd/user/mazemaker-apk-gateway-mdns.service` | Foreground supervisor publishing `_mazemaker-gw._tcp` with the cert fingerprint (republishes on address change). The gateway itself has no mDNS code — without this the app cannot pair on a fresh install. |
| `relay.py` | The Route-C relay **server** (blind AES pipe, `MM_RELAY_BIND=0.0.0.0:9443`). Ariadne's built-in relay client (`src/gateway/relay.cpp`) speaks this protocol — it is the only server implementation, do not delete. |
| `AGENTS.md`, `CLAUDE.md` | Agent guidance for this repo. |

## Usage

```bash
# preview (prints every action, changes nothing)
bash install-apk-gateway.sh --dry-run

# provision (requires a gateway-capable ariadne at $ARIADNE_HOME/ariadne)
bash install-apk-gateway.sh

# rotate token + cert
bash install-apk-gateway.sh --force
```

The Mazemaker backend installer (`mazemaker-stack/backend/installer/linux/install-core.sh`,
`WANT_PHONE=1` block) calls this script — it clones this repo to
`~/.mazemaker/gateway` when no checkout exists.

## Migration notes

- **Old machines:** the retirement drop-in (`mazemaker-apk-gateway.service.d/
  retired-by-ariadne.conf`) *skips* a leftover Python unit while
  `ariadne-gateway.service` exists, and the script `disable --now`s it before
  the C++ gateway binds :8443. The pre-TLS `/opt` build
  (`mazemaker-gateway@`) is retired the same way when present.
- **Paired phones survive:** identity (token + cert) is adopted from
  `~/.mazemaker-gateway`, never regenerated, and the mDNS fingerprint never
  changes — the app reconnects without re-pairing.
- **Repair for a customer still on the old dashboard:** build/install current
  ariadne, then `git pull` this checkout and re-run
  `bash ~/.mazemaker/gateway/install-apk-gateway.sh`.

## The pairing flow, end to end

1. `provision-apk.sh` mints token + cert in `~/.mazemaker-gateway`.
2. `ariadne --gateway-adopt` copies that identity into the gateway home.
3. `ariadne-gateway.service` binds `0.0.0.0:8443` with TLS, token auth and
   AES envelopes; `/pair` serves the QR page (loopback-only by design — the
   page carries the bearer token).
4. `mazemaker-apk-gateway-mdns.service` advertises
   `_mazemaker-gw._tcp` with the cert fingerprint; the app discovers the
   gateway, scans the QR, and is paired.
