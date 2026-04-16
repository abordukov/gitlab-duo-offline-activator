# GitLab Duo Offline Activation — Step-by-Step Guide

Full activation path for GitLab Duo on a self-managed GitLab using an offline
license from this generator plus a self-hosted AI Gateway in Docker.
Verified against GitLab **18.10.3**.

All commands below run from the **repository root** (where `make.sh` lives).
On Windows, `$(pwd -W)` returns the correct path for `docker -v`; on Linux and
macOS use `$(pwd)`. Lines prefixed with `MSYS_NO_PATHCONV=1` are only needed in
Git Bash on Windows and can be dropped on Linux/macOS.

---

## 1. Stand architecture

```
┌────────────────┐            ┌──────────────────┐
│  gitlab-test   │◄───JWT/───►│    ai-gateway    │
│  (gitlab-ee)   │            │  (model-gateway  │
│  :8929 → :80   │            │   self-hosted)   │
│                │            │  :5052           │
└────────────────┘            └──────────────────┘
        │                               │
        └───── docker network ──────────┘
                gitlab-net

Volumes (GitLab state):
  gitlab-test-config → /etc/gitlab
  gitlab-test-data   → /var/opt/gitlab
  gitlab-test-logs   → /var/log/gitlab
```

The AI Gateway also needs a provider — cloud (Anthropic/OpenAI API key) or a
local LLM (Ollama, vLLM). This guide assumes Ollama on the same host; adjust
§2.8 for any other provider.

---

## 2. Full activation from scratch

### 2.1 Build the generator and produce the license with the Duo add-on

```bash
docker build . -t gitlab-duo-offline-activator:main
mkdir -p out keys
MSYS_NO_PATHCONV=1 docker run --rm \
  -v "$(pwd -W)/out:/license-generator/build" \
  -v "$(pwd -W)/keys:/license-generator/keys" \
  -e LICENSE_ACTIVE_USER_COUNT=5000 \
  -e LICENSE_DUO_SEATS=5000 \
  -e LICENSE_DUO_STARTED_ON=2026-01-01 \
  -e LICENSE_DUO_EXPIRES_ON=2030-01-01 \
  -e LICENSE_DUO_PURCHASE_XID=A-S00000001 \
  -e LICENSE_ENABLE_CLOUD_LICENSING=true \
  -e LICENSE_ENABLE_OFFLINE_CLOUD_LICENSING=true \
  gitlab-duo-offline-activator:main
```

`out/` will contain `result.gitlab-license`, `license.json`, `public.key`,
`private.key`. `keys/` keeps the keypair for later runs — delete it to force
`make.sh` to generate a fresh pair.

> On NTFS `license` and `LICENSE` collide with the project's own LICENSE file,
> which is why the output folder is `out/` rather than `license/` as in the
> upstream README.

### 2.2 Run GitLab EE (skip if already running)

```bash
docker run -d \
  --name gitlab-test \
  --hostname gitlab.local \
  --shm-size 256m \
  -p 127.0.0.1:8929:80 \
  -p 127.0.0.1:2424:22 \
  -v gitlab-test-config:/etc/gitlab \
  -v gitlab-test-data:/var/opt/gitlab \
  -v gitlab-test-logs:/var/log/gitlab \
  -e GITLAB_OMNIBUS_CONFIG="external_url 'http://localhost:8929'; prometheus_monitoring['enable']=false; alertmanager['enable']=false; gitlab_kas['enable']=false; registry['enable']=false; gitlab_pages['enable']=false; puma['worker_processes']=2; sidekiq['max_concurrency']=10; postgresql['shared_buffers']='256MB'; nginx['worker_processes']=2; nginx['listen_port']=80" \
  gitlab/gitlab-ee:latest
```

Wait for a healthy state: 3–7 minutes. Check with
`docker exec gitlab-test gitlab-ctl status`.

### 2.3 Swap the public key

```bash
# back up the original key (do this once!)
MSYS_NO_PATHCONV=1 docker exec gitlab-test cp \
  /opt/gitlab/embedded/service/gitlab-rails/.license_encryption_key.pub \
  /opt/gitlab/embedded/service/gitlab-rails/.license_encryption_key.pub.orig

# install our key
MSYS_NO_PATHCONV=1 docker cp \
  ./out/public.key \
  gitlab-test:/opt/gitlab/embedded/service/gitlab-rails/.license_encryption_key.pub

# restart — gitlab-ctl does not accept two args, run twice
MSYS_NO_PATHCONV=1 docker exec gitlab-test gitlab-ctl restart puma
MSYS_NO_PATHCONV=1 docker exec gitlab-test gitlab-ctl restart sidekiq
```

For the first ~90 seconds puma returns HTTP 502 while Rails preloads. Wait for
`Listening on http` in `/var/log/gitlab/puma/current`.

### 2.4 Upload the license

In the web UI: `http://localhost:8929/admin/license/new` → pick
`out/result.gitlab-license` → tick **Terms of Service** → click **Add License**.

Default admin credentials on a fresh container: `root` /
`$(docker exec gitlab-test cat /etc/gitlab/initial_root_password | head -1)`.

Verify from the console:

```bash
MSYS_NO_PATHCONV=1 docker exec gitlab-test gitlab-rails runner \
  'puts License.current.plan; puts License.current.restrictions.inspect'
# expected:
# ultimate
# {:plan=>"ultimate", :active_user_count=>5000, :add_on_products=>{...}}
```

### 2.5 Create the AddOnPurchase via the activator script

**Why this is needed:** an offline license does not sync through Cloud
Connector, so `restrictions.add_on_products` only lives inside
`License#restrictions`. GitLab checks add-on availability against the
`subscription_add_on_purchases` table — which stays empty, so the admin UI
reports "Not operational". `src/activate.addon.rb` reads `license.json` and
inserts the purchase rows.

```bash
MSYS_NO_PATHCONV=1 docker cp \
  ./src/activate.addon.rb gitlab-test:/tmp/activate.addon.rb
MSYS_NO_PATHCONV=1 docker cp \
  ./out/license.json gitlab-test:/tmp/license.json

MSYS_NO_PATHCONV=1 docker exec gitlab-test \
  gitlab-rails runner /tmp/activate.addon.rb /tmp/license.json
```

Expected output:

```
[i] known addons in this GitLab: ["duo_amazon_q", "duo_enterprise", "code_suggestions"]
[i] organization: id=1 name=Default
[*] duo_enterprise: saved id=1 qty=5000 expires=2030-01-01
[*] current AddOnPurchases:
    duo_enterprise: qty=5000 expires=2030-01-01 xid="A-S00000001"
[*] done
```

The script is idempotent — re-running it updates existing rows rather than
duplicating them.

Name mapping `license.json` → `GitlabSubscriptions::AddOn`:

| in license.json | in GitLab catalog |
|---|---|
| `duo_pro` | `code_suggestions` |
| `duo_enterprise` | `duo_enterprise` |
| `duo_amazon_q` | `duo_amazon_q` |
| `duo_agent_platform` | not present — skipped |

### 2.5.1 Seed the Cloud Connector key (JWT signing)

**Why this is needed:** GitLab Rails signs every call to the AI Gateway with a
JWT, using an RSA private key from the `cloud_connector_keys` table. On a
normal install the production fixture
`ee/db/fixtures/production/042_cloud_connector_keys.rb` creates it during
`gitlab-ctl reconfigure`, but on a fresh container that table can stay empty.
Then `Llm::CompletionWorker` raises
`RuntimeError: Cloud Connector: no key found` inside
`ee/lib/cloud_connector/caching_key_loader.rb:19`. The user sees
`Error code: A9999` and the request never reaches the gateway.

The key is self-signed and has no relation to GitLab.com: the gateway validates
the JWT against a JWKS that GitLab itself publishes, which is why
`AIGW_GITLAB_URL` points at `gitlab-test` (see §2.6).

```bash
MSYS_NO_PATHCONV=1 docker exec gitlab-test gitlab-rails runner '
if CloudConnector::Keys.count.zero?
  CloudConnector::Keys.create_new_key!
  puts "created kid=#{CloudConnector::Keys.current.to_jwk.kid}"
else
  puts "already present kid=#{CloudConnector::Keys.current.to_jwk.kid}"
end
'
```

The key is memoised in-process via `@jwk ||= load_key`, but the memoisation
never stuck because of the `raise`, so no restart is required after inserting
the row.

### 2.6 Start the self-hosted AI Gateway

```bash
docker network create gitlab-net 2>/dev/null || true
docker network connect gitlab-net gitlab-test 2>/dev/null || true

docker pull registry.gitlab.com/gitlab-org/modelops/applied-ml/code-suggestions/ai-assist/model-gateway:self-hosted-v18.10.0-ee

docker run -d \
  --name ai-gateway \
  --network gitlab-net \
  -p 127.0.0.1:5052:5052 \
  -e AIGW_GITLAB_URL=http://gitlab-test \
  -e AIGW_GITLAB_API_URL=http://gitlab-test/api/v4/ \
  -e AIGW_AUTH__BYPASS_EXTERNAL=true \
  -e AIGW_CUSTOM_MODELS__ENABLED=true \
  registry.gitlab.com/gitlab-org/modelops/applied-ml/code-suggestions/ai-assist/model-gateway:self-hosted-v18.10.0-ee
```

Key environment variables:

| Variable | Purpose |
|---|---|
| `AIGW_GITLAB_URL` | Where the gateway fetches the JWKS to validate GitLab's JWT |
| `AIGW_GITLAB_API_URL` | GitLab API for callbacks |
| `AIGW_AUTH__BYPASS_EXTERNAL=true` | Dev-only. Disables Cloud Connector JWT validation against GitLab.com. Required for an offline license |
| `AIGW_CUSTOM_MODELS__ENABLED=true` | Allow self-hosted models instead of cloud-only |

Health checks:

```bash
curl http://127.0.0.1:5052/monitoring/healthz                              # {}
docker exec gitlab-test curl -sf http://ai-gateway:5052/monitoring/healthz # reachable from within the network
```

Pick the image tag to match your GitLab: `self-hosted-v<MAJOR>.<MINOR>.0-ee`.
Available tags can be listed via `docker manifest inspect`.

### 2.7 Point GitLab at the gateway

```bash
MSYS_NO_PATHCONV=1 docker exec gitlab-test gitlab-rails runner '
s = Ai::Setting.instance
s.ai_gateway_url = "http://ai-gateway:5052"
s.save!
puts "ai_gateway_url=#{s.ai_gateway_url}"
'
```

> On GitLab 18.x `ai_gateway_url` moved out of `ApplicationSetting` into a
> dedicated `Ai::Setting` singleton (`.instance`).

### 2.7.1 Allow local-network requests (SSRF filter)

In `/admin/ai/self_hosted_models` the health probe hits
`http://ai-gateway:5052` via a plain `Gitlab::HTTP` with strict SSRF protection.
`ai-gateway` resolves into Docker's private range (172.19.x.x), so the UI
shows:

```
ai-gateway connection failed: URL is blocked:
Requests to the local network are not allowed.
```

Duo Chat itself goes through sidekiq and bypasses this check
(`internal = true`), so the GraphQL smoke-test works even without this flag.
But to keep the UI probe honest:

```bash
MSYS_NO_PATHCONV=1 docker exec gitlab-test gitlab-rails runner '
ApplicationSetting.current.update!(
  allow_local_requests_from_web_hooks_and_services: true,
  allow_local_requests_from_system_hooks: true
)
'
```

For production prefer the UI allowlist over a global flag:
**Admin → Settings → Network → Outbound requests → "Local IP addresses and
domain names that hooks and services may access"** → add `ai-gateway:5052`.

### 2.8 Wire an LLM model in the admin UI

1. `http://localhost:8929/admin/ai/self_hosted_models` → **Add self-hosted
   model**.
2. Endpoint: `http://ai-gateway:5052/v1` (or a specific provider via the
   gateway).
3. For an Ollama provider use `model: "general"` and `identifier: "<ollama-tag>"`
   (for example `qwen2.5:0.5b`). Cloud providers pick a proper enum value.
4. `/admin/ai/feature_settings` → map:
   - **Code Completion** → the chosen model
   - **Code Generation** → the chosen model
   - **Duo Chat** → the chosen model
5. The gateway must have access to the provider: either the API key as an
   environment variable on `ai-gateway`, or network access to a local
   Ollama/vLLM container.

### 2.9 Assign a seat to a user

```bash
MSYS_NO_PATHCONV=1 docker exec gitlab-test gitlab-rails runner '
user = User.find(1)  # root
ap = GitlabSubscriptions::AddOnPurchase.for_duo_enterprise.first
GitlabSubscriptions::UserAddOnAssignment.find_or_create_by!(user: user, add_on_purchase: ap)
puts "assigned user=#{user.username} addon=#{ap.add_on.name}"
'
```

---

## 3. Known limitations of the offline flow

- **The cloud AI Gateway is unreachable.** It requires a JWT signed by
  GitLab Inc.'s private key. We run a swapped key, so only a self-hosted
  gateway with `AIGW_AUTH__BYPASS_EXTERNAL=true` works.
- **`duo_agent_platform` is silently ignored.** The
  `GitlabSubscriptions::AddOn` catalog does not list it on 18.10.3. It may
  appear in 18.11+, in which case extend `NAME_MAP` inside
  `src/activate.addon.rb`.
- **A GitLab package upgrade overwrites `.license_encryption_key.pub`.**
  Re-copy the key and restart puma and sidekiq.
- **Seat sync does not run on offline self-managed.** The
  `GitlabSubscriptions::AddOnPurchases::Ingest...` worker requires the cloud.
  Create assignments manually through `UserAddOnAssignment.create!`.

---

## 4. Rollback

### Restore the original public key

```bash
MSYS_NO_PATHCONV=1 docker exec gitlab-test cp \
  /opt/gitlab/embedded/service/gitlab-rails/.license_encryption_key.pub.orig \
  /opt/gitlab/embedded/service/gitlab-rails/.license_encryption_key.pub
MSYS_NO_PATHCONV=1 docker exec gitlab-test gitlab-ctl restart puma
MSYS_NO_PATHCONV=1 docker exec gitlab-test gitlab-ctl restart sidekiq
```

### Drop AddOnPurchase rows and the license

```bash
MSYS_NO_PATHCONV=1 docker exec gitlab-test gitlab-rails runner '
GitlabSubscriptions::UserAddOnAssignment.destroy_all
GitlabSubscriptions::AddOnPurchase.destroy_all
License.current&.destroy
puts "cleaned"
'
```

### Tear down the AI Gateway

```bash
docker rm -f ai-gateway
docker network disconnect gitlab-net gitlab-test 2>/dev/null || true
docker network rm gitlab-net
```

### EE → CE

Possible as long as no EE-specific features have been used:

```bash
docker stop gitlab-test && docker rm gitlab-test
# restart with gitlab/gitlab-ce:latest, same volumes
```

---

## 5. Smoke test: end-to-end "Duo replies"

Exercises the full chain `GitLab Rails → AI Gateway → Ollama / other LLM` via
GraphQL. Create a PAT with scope `ai_features` and run:

```bash
TOKEN="glpat-..."  # scope: ai_features

# 1) send the request
RESP=$(curl -sS -X POST http://127.0.0.1:8929/api/graphql \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer $TOKEN" \
  -d '{"query":"mutation { aiAction(input: { chat: {content: \"say OK\"}}) { requestId errors } }"}')
REQID=$(echo "$RESP" | grep -oE 'requestId":"[^"]+' | sed 's/requestId":"//')

# 2) wait for inference (the first call includes Ollama model warm-up)
sleep 30

# 3) fetch the reply
curl -sS -X POST http://127.0.0.1:8929/api/graphql \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer $TOKEN" \
  -d "{\"query\":\"{ aiMessages(requestIds: [\\\"$REQID\\\"]) { nodes { role content errors } } }\"}"
```

**Expected:** the response `nodes` contains two messages, `USER` and
`ASSISTANT`, with a non-empty `content` and empty `errors` on the latter.

If `errors` contains `A9999`, typically `CloudConnector::Keys` is not seeded
(see §2.5.1) or `feature_settings` are not configured. Diagnostic logs:

- `/var/log/gitlab/gitlab-rails/llm.log` — high-level Duo trace
- `/var/log/gitlab/gitlab-rails/exceptions_json.log` — full stack traces
- `docker logs ai-gateway` — request passing through the gateway
  (prompt resolved, LiteLLM call)
- `docker logs ollama | grep POST` — `POST "/v1/chat/completions" 200`
  confirms the gateway reached the LLM
