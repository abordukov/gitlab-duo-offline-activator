<div align="center">

# GitLab License Generator — Duo Activation Fork

</div>

> **Fork notice.** This is a fork of
> [Lakr233/GitLab-License-Generator](https://github.com/Lakr233/GitLab-License-Generator)
> (WTFPL, © 2023 Tim Cook). Upstream is preserved; this fork adds what is
> needed to activate **GitLab Duo Enterprise** on an **offline, self-managed
> GitLab 18.x** instance.
>
> Verified against: `gitlab-ee 18.10.3` + self-hosted
> `ai-gateway v18.10.0-ee` + Ollama.
>
> **For development, lab and PoC purposes only.**
>
> `lang/README_FR.md` and `lang/README_RU.md` are upstream translations and
> have not been updated for this fork.

## What this fork adds

- **Duo add-on block in the license.** `src/generator.license.rb` can embed
  `restrictions.add_on_products.duo_enterprise` (seats, dates, purchase_xid),
  `restrictions.active_user_count`, and the `cloud_licensing_enabled` /
  `offline_cloud_licensing_enabled` flags. All values are driven by CLI
  options and environment variables (see [`.env.example`](./.env.example)).
- **`src/activate.addon.rb`** — a `gitlab-rails runner` script that syncs
  `restrictions.add_on_products` from `license.json` into
  `GitlabSubscriptions::AddOnPurchase`. Offline licenses do not reach the
  Cloud Connector, so this row has to be seeded manually or the admin UI
  shows "Not operational".
- **[`ACTIVATION.md`](./ACTIVATION.md)** — end-to-end activation walkthrough
  for an offline lab stand: public-key swap, license generation,
  `CloudConnector::Keys` seeding, AddOn sync, SSRF allowlist, self-hosted
  model wiring and a smoke-test via GraphQL `aiAction { chat }`.

---

## Quick start

Prerequisites: Docker (or Docker Desktop on Windows). Everything else runs
inside the container.

### 1. Clone and build

```bash
git clone https://github.com/abordukov/gitlab-duo-offline-activator.git
cd gitlab-duo-offline-activator
docker build . -t gitlab-duo-offline-activator:main
```

### 2. Generate the license

```bash
mkdir -p out keys

# On Linux/macOS drop MSYS_NO_PATHCONV and use $(pwd) instead of $(pwd -W).
MSYS_NO_PATHCONV=1 docker run --rm \
  -v "$(pwd -W)/out:/license-generator/build" \
  -v "$(pwd -W)/keys:/license-generator/keys" \
  -e LICENSE_NAME="Your Name" \
  -e LICENSE_COMPANY="Your Company" \
  -e LICENSE_EMAIL="you@example.com" \
  -e LICENSE_PLAN="ultimate" \
  -e LICENSE_USER_COUNT="5000" \
  -e LICENSE_EXPIRE_YEAR="2030" \
  -e LICENSE_ACTIVE_USER_COUNT="5000" \
  -e LICENSE_DUO_SEATS="5000" \
  -e LICENSE_DUO_STARTED_ON="2026-01-01" \
  -e LICENSE_DUO_EXPIRES_ON="2030-01-01" \
  -e LICENSE_DUO_PURCHASE_XID="A-S00000001" \
  -e LICENSE_ENABLE_CLOUD_LICENSING="true" \
  -e LICENSE_ENABLE_OFFLINE_CLOUD_LICENSING="true" \
  gitlab-duo-offline-activator:main
```

Outputs (in `./out/`):

| File | Purpose |
|---|---|
| `result.gitlab-license` | Upload this in `Admin → License → Add License` |
| `license.json` | Decoded license, consumed by `src/activate.addon.rb` |
| `public.key` | Install on GitLab as `.license_encryption_key.pub` |
| `private.key` | Private half of the pair — keep local |
| `features.json` | Feature flags extracted from GitLab source |

The `./keys/` folder keeps the RSA pair between runs; delete it to force a
new pair on the next run.

> Setting `LICENSE_DUO_SEATS=0` (the default) omits the Duo add-on block and
> reproduces an upstream-style license. Everything else is upstream-compatible.

### 3. Activate Duo on GitLab

Follow [`ACTIVATION.md`](./ACTIVATION.md) — this is **not optional**. An
uploaded offline license alone does not make Duo functional.
Short map of the steps:

1. **Swap the public key** on the GitLab instance and restart puma + sidekiq.
2. **Upload `result.gitlab-license`** via `/admin/license/new`.
3. **Seed `CloudConnector::Keys`.** Rails signs every AI-gateway call with a
   JWT; if the table is empty, Duo fails with `A9999`. Run
   `CloudConnector::Keys.create_new_key!`.
4. **Seed `GitlabSubscriptions::AddOnPurchase`.** Offline licenses never reach
   Cloud Connector; run `src/activate.addon.rb` against `license.json`.
5. **Run a self-hosted AI Gateway**
   (`model-gateway:self-hosted-v<MAJOR>.<MINOR>.0-ee`) with
   `AIGW_AUTH__BYPASS_EXTERNAL=true` and `AIGW_CUSTOM_MODELS__ENABLED=true`.
6. **Point GitLab at the gateway** via `Ai::Setting.instance.ai_gateway_url`
   (this moved out of `ApplicationSetting` in 18.x). Enable
   `allow_local_requests_from_web_hooks_and_services` so the admin health
   probe can reach private Docker IPs.
7. **Wire a self-hosted model** in `/admin/ai/self_hosted_models` and map
   Code Completion / Code Generation / Duo Chat in
   `/admin/ai/feature_settings`. Assign a Duo seat to each user via
   `GitlabSubscriptions::UserAddOnAssignment`.

Smoke-test the full chain with a GraphQL `aiAction { chat }` mutation — see
[`ACTIVATION.md §5`](./ACTIVATION.md).

---

## Environment variables

Full reference — also documented in [`.env.example`](./.env.example).

| Variable | Default | Purpose |
|---|---|---|
| `LICENSE_NAME` | `Tim Cook` | Licensee name |
| `LICENSE_COMPANY` | `Apple Computer, Inc.` | Licensee company |
| `LICENSE_EMAIL` | `tcook@apple.com` | Licensee email |
| `LICENSE_PLAN` | `ultimate` | `starter`, `premium`, `ultimate` |
| `LICENSE_USER_COUNT` | `2147483647` | Licensed user cap |
| `LICENSE_EXPIRE_YEAR` | `2500` | License expiry year |
| `LICENSE_ACTIVE_USER_COUNT` | *(unset)* | `restrictions.active_user_count` — set to match your org size |
| `LICENSE_DUO_SEATS` | `0` | Number of Duo Enterprise seats. `0` disables the add-on block entirely |
| `LICENSE_DUO_STARTED_ON` | `2026-01-01` | Add-on start date (`YYYY-MM-DD`) |
| `LICENSE_DUO_EXPIRES_ON` | `2030-01-01` | Add-on expiry date |
| `LICENSE_DUO_PURCHASE_XID` | `A-S00000001` | Purchase identifier (arbitrary for offline) |
| `LICENSE_ENABLE_CLOUD_LICENSING` | `false` | Sets `cloud_licensing_enabled` |
| `LICENSE_ENABLE_OFFLINE_CLOUD_LICENSING` | `false` | Sets `offline_cloud_licensing_enabled` |

---

## Troubleshooting

- **HTTP 502 right after the public-key swap.** Puma is preloading Rails.
  Normal for about 90 seconds. Watch `/var/log/gitlab/puma/current` for
  `Listening on http`.
- **Duo Chat returns `Error code: A9999` and nothing lands in
  `docker logs ai-gateway`.** `cloud_connector_keys` is empty. Run
  `CloudConnector::Keys.create_new_key!` via `gitlab-rails runner`
  ([`ACTIVATION.md §2.5.1`](./ACTIVATION.md)).
- **Admin UI: `ai-gateway connection failed: URL is blocked: Requests to the
  local network are not allowed`.** The SSRF filter is rejecting private
  Docker IPs. Enable `allow_local_requests_from_web_hooks_and_services` or
  allowlist `ai-gateway:5052` under **Admin → Settings → Network**
  ([`ACTIVATION.md §2.7.1`](./ACTIVATION.md)). Duo Chat via sidekiq bypasses
  this check, so chat works even while the UI probe fails.
- **Duo admin page shows "Not operational" despite a valid license.**
  `GitlabSubscriptions::AddOnPurchase` is empty. Run `src/activate.addon.rb`
  via `gitlab-rails runner` ([`ACTIVATION.md §2.5`](./ACTIVATION.md)).
- **`Ai::Setting` not found / `ApplicationSetting#ai_gateway_url=`
  `NoMethodError` on GitLab 18.x.** The attribute moved to
  `Ai::Setting.instance.ai_gateway_url`.
- **Duo stops working after a GitLab package upgrade.** The upgrade overwrote
  `.license_encryption_key.pub`. Re-copy the fork's `public.key` and restart
  puma + sidekiq.

---

## Manual setup (no Docker)

Use this when you cannot run Docker on the machine that runs the generator.

### Prerequisites

Install Ruby and the `gem` tool.

- Ubuntu/Debian: `sudo apt update && sudo apt install ruby-full`
- macOS: `brew install ruby`

`make.sh` downloads the `gitlab-license` gem tarball directly, but you can
also install it on the host for IDE support: `gem install gitlab-license`.

### Run the build

```bash
git clone https://github.com/abordukov/gitlab-duo-offline-activator.git
cd gitlab-duo-offline-activator
export LICENSE_DUO_SEATS=5000
export LICENSE_ACTIVE_USER_COUNT=5000
./make.sh
```

`make.sh` will:

1. Download and extract the `gitlab-license` gem.
2. Patch the `require` paths so the gem works outside its usual load path.
3. Fetch the GitLab features file from `gitlab-org/gitlab`.
4. Generate an RSA 2048 keypair in `./keys/` (or reuse an existing one).
5. Generate `build/result.gitlab-license` and `build/license.json`.

After that, continue with [`ACTIVATION.md`](./ACTIVATION.md).

---

## How it works

### `src/generator.keys.rb`

GitLab encrypts its license with a public/private RSA keypair. The public key
ships in the GitLab distribution; the private key is Lakr's. This script
produces a fresh pair. To make GitLab accept a license signed by this
private key, you replace the shipped public key — see
[`ACTIVATION.md §2.3`](./ACTIVATION.md).

### `src/generator.license.rb`

The `lib/` folder is extracted from the `gitlab-license` gem at build time.
This script loads that library, builds a license hash (plan, user count,
expiry, optional Duo add-on block), signs it with the private key, and writes
both the signed blob (`result.gitlab-license`) and the plaintext
(`license.json`).

### `src/scan.features.rb`

Produces an empty features JSON. The original upstream implementation
extracted feature flags from the GitLab source; it was removed after a DMCA
takedown request. The empty output is accepted by the generator because
every plan-level feature is already covered by `LICENSE_PLAN`.

### `src/activate.addon.rb`

`gitlab-rails runner` script used during activation. Reads `license.json` and
inserts matching rows into `GitlabSubscriptions::AddOnPurchase`. Idempotent:
re-running updates existing rows rather than creating duplicates.

---

## License

This project is licensed under the **WTFPL License**, matching upstream.

Copyright (c) 2023, Tim Cook, All Rights Not Reserved.
