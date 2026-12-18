# opencode-dock

Deploy an OpenCode server on your own VPS. Uses Coolify for hosting and Cloudflare for DNS and optional auth. This setup gives you a remote agent workspace you can connect to from the OpenCode desktop client or browser, without leaving your infrastructure.

## Prerequisites (Coolify path)

- A VPS with [Coolify](https://coolify.io/) installed and running
- A domain managed by Cloudflare (DNS proxied through Cloudflare -- orange cloud enabled)
- Basic familiarity with Coolify deployments (adding resources, setting domains, configuring env vars)

(Deploying with plain Docker instead? Skip these — see [Deploying with plain Docker](#deploying-with-plain-docker-no-coolify): any Docker host, a DNS record or LAN access, and TLS from your own reverse proxy.)

## Architecture

```
Your Device (Browser or OpenCode Desktop)
  |
  | HTTPS
  v
Cloudflare (DNS proxy + optional Access auth)
  |
  | HTTPS
  v
Coolify Proxy (Caddy/Traefik + Let's Encrypt SSL)
  |
  | HTTP (internal)
  v
OpenCode Server (port 4096, inside Docker)
  |
  | Entrypoint: /usr/local/bin/docker-entrypoint.sh
  |  • Adopts OPENCODE_PASSWORD (or OPENCODE_PASSWORD_FILE; fails fast when unset or shorter than 32 chars)
  |  • Injects SSH key from SSH_PRIVATE_KEY env var
  |  • Writes provider keys to auth.json (OPENCODE_GO_API_KEY / ZEN_API_KEY)
  |  • Writes native v2 permissions (allow-all for headless) + experimental.todo
  |  • Configures git identity (GIT_USER_NAME / GIT_USER_EMAIL)
  |  • Sets up WakaTime config (WAKATIME_API_KEY)
  |  • Formats single-line SSH keys into proper multi-line format
```

Traffic flows from your device through Cloudflare's proxy (which hides your VPS IP), then to Coolify's reverse proxy (which handles SSL termination), then to the OpenCode container.

The container runs with a 4GB memory / 3 CPU limit and explicit DNS (1.1.1.1, 8.8.8.8).
Adjust in Coolify's UI if needed.

## Deploying in Coolify

1. Fork or clone this repo to your GitHub account.
2. In Coolify, go to "New Resource" and pick "Docker Compose".
3. Connect the git repository you forked/cloned.
4. Set the domain (e.g., `opencode.yourdomain.com`) and point it to port `4096`.
5. Add the environment variables listed in `.env.example` (at minimum `OPENCODE_PASSWORD` and `OPENCODE_GO_API_KEY`).
6. Deploy.

Coolify will pull the repo, pull the pinned OpenCode base image (2.6.1 by default) plus the toolchain layers, and start the container. The first build may take a few minutes.

## Deploying with plain Docker (no Coolify)

The same compose file runs on any host with Docker Engine and the Compose plugin — nothing in it is Coolify-specific (Coolify just provides the TLS proxy, DNS, and env UI around it).

1. Clone this repo onto your Docker host.
2. Copy the env template and fill in at minimum `OPENCODE_PASSWORD` and `OPENCODE_GO_API_KEY`:
   ```bash
   cp .env.example .env
   # edit .env
   ```
3. Build and start:
   ```bash
   docker compose up -d --build
   ```
   The first build takes a few minutes. Named volumes (`opencode-home`, `opencode-workspace`) are created automatically.
4. Port 4096 binds to `127.0.0.1` by default. Use a reverse proxy for HTTPS or an SSH tunnel (`ssh -L 4096:localhost:4096 <host>`); set `OPENCODE_BIND=0.0.0.0` for LAN access. With Caddy, for example:
   ```
   opencode.yourdomain.com {
       header Strict-Transport-Security "max-age=31536000"
       reverse_proxy localhost:4096
   }
   ```
   (requires a DNS A record pointing at the host; Caddy provisions the certificate automatically).

To update: `git pull`, then `docker compose up -d --build`. Password, provider keys, and tool versions are all env-driven — see `.env.example`.

## Included Tools

The Docker image ships with these tools pre-installed:

- **Runtime:** Node.js 24.24.0 (maintenance LTS; pinned Alpine apk package because CodeGraph blocks Node ≥ 25, including current 26 LTS — see Dockerfile), npm
- **Package managers:** pnpm 12.29.0, yarn 4.19.0 (via Corepack)
- **Version control:** git, openssh-client, gh CLI
- **Code intelligence:** CodeGraph (`codegraph`, latest), Rust Token Killer (`rtk` v1.4.0)
- **Agent CLIs:** Claude Code (`claude`, latest, musl-compatible) — needs `CLAUDE_CODE_OAUTH_TOKEN` to connect your Claude plan
- **AI coding tools:** Tokscale (`tokscale`, latest), WakaTime plugin (`opencode-wakatime`, latest)

codegraph, claude, tokscale, and wakatime track `latest` by default,
so every rebuild pulls their newest release. OpenCode tracks the v2 line
(currently `2.6.1`). Pin or bump any of them with a
`<TOOL>_VERSION` environment variable (see `.env.example`) and redeploy — no
Dockerfile edit needed. pnpm, yarn, and rtk default to known-good pins.
- **System tools:** procps, xdg-utils

## Persistent Volumes

Runtime data persists across restarts through two named volumes:

| Volume | Mount | Covers |
|--------|-------|-------|
| `opencode-home` | `/home/opencode` | Everything: config, data, cache, agents, auth tokens |
| `opencode-workspace` | `/home/opencode/workspace` | Projects (survives home volume wipes) |

Node.js, the entrypoint, and the full agent toolchain live in the image (`/usr`,
`/usr/local/bin`, `/opt`) — outside the home volume so they never get
shadowed. Tool *configuration* (opencode config, MCP wiring, plugin state,
auth tokens, caches) lives in `opencode-home` and is (re)created by the
entrypoint on every start, so existing volumes pick up wiring automatically.

Tool binaries refresh automatically on every rebuild — no volume wipe needed.
The workspace volume is unaffected regardless.

## Environment Variables

See `.env.example` for the full list with descriptions. The ones you need to care about:

| Variable | Required | Purpose |
| --- | --- | --- |
| `OPENCODE_PASSWORD` | Yes (unless `OPENCODE_PASSWORD_FILE` is set) | Password for the web UI and API (v2 canonical name; basic-auth username is always `opencode`). Must be at least 32 characters — generate with `openssl rand -base64 48`. |
| `OPENCODE_PASSWORD_FILE` | No | Path to a mounted file holding the password (Docker secret style); takes precedence over `OPENCODE_PASSWORD`. |
| `OPENCODE_GO_API_KEY` | Yes | API key for the OpenCode Go provider. |
| `OPENCODE_ZEN_API_KEY` | No | Falls back to `OPENCODE_GO_API_KEY` if not set. Same key works for both. |
| `SSH_PRIVATE_KEY` | No | Private key for agents to push/pull code. Supports single-line and multi-line formats. |
| `GIT_USER_NAME` | No | Git author name for agent commits. |
| `GIT_USER_EMAIL` | No | Git author email for agent commits. |
| `GITHUB_TOKEN` | No | GitHub personal access token for `gh` CLI auth. |
| `WAKATIME_API_KEY` | No | WakaTime API key for coding activity tracking. |
| `CLAUDE_CODE_OAUTH_TOKEN` | No | Long-lived token from `claude setup-token`; enables Connect Claude Agent with your Claude plan. |
| `OPENCODE_VERSION` | No | OpenCode base-image tag (designed for v2, default `2.6.1`). `CODEGRAPH_VERSION`, `TOKSCALE_VERSION`, `CLAUDE_CODE_VERSION` track npm `latest` by default. |

## Updating OpenCode

Rebuilds keep the pinned OpenCode base (bump `OPENCODE_VERSION` to update)
while codegraph, tokscale, and claude track their newest `latest` automatically — just redeploy (`git pull`, then rebuild). To freeze
a version instead, set `OPENCODE_VERSION` (in your `.env` / Coolify env vars)
to that tag and rebuild; Coolify picks up the change on the next deployment.

### Upgrading from v1 (very old volumes only)

A v1 `opencode-home` volume may contain `~/.opencode/bin/opencode`, which
cannot execute on the v2 (Alpine) base. The server itself is unaffected (it
starts by absolute image path); only bare `opencode` invocations in a session
would hit it. Remove that one file from the host if needed:

```bash
docker run --rm -v <opencode-home-volume>:/home/opencode alpine \
  rm -f /home/opencode/.opencode/bin/opencode
```

To check the current installed version, run `opencode --version` in a session.

## Cloudflare Access (Optional Auth Layer)

If you want SSO log in before anyone reaches your OpenCode server, add Cloudflare Access:

1. Open Cloudflare Zero Trust and go to Access > Applications.
2. Add a self-hosted application.
3. Set the domain to the same one you configured in Coolify (e.g., `opencode.yourdomain.com`).
4. Choose a policy. For example: "Allow everyone with your Google Workspace domain" or "Allow your GitHub account".
5. Save.

This puts an authentication gate in front of your server. No one reaches the OpenCode login screen without passing Cloudflare Access first.

## Usage Patterns

OpenCode v2 has two distinct usage modes with different session lifecycle behaviors.

### Web UI (Interactive)

Open `https://opencode.yourdomain.com` in your browser. Agent execution streams in real-time. **Keep the tab open** — closing it while an agent is running cancels the in-progress execution.

```
Best for: quick tasks, interactive debugging, reviewing results
Limitation: session is cancelled if tab closes mid-execution
```

### CLI Background Tasks (Fire-and-Forget)

Use `opencode run --server` to run tasks headlessly against the running server. The task completes even if you close your terminal.

```bash
# From your local machine:
opencode run "Refactor the auth module" \
  --server https://opencode.yourdomain.com \
  --auto \
  -p "$OPENCODE_PASSWORD"

# Continue the last session:
opencode run --continue \
  --server https://opencode.yourdomain.com \
  --auto -p "$OPENCODE_PASSWORD"

# From inside the container (via SSH):
docker exec -it $(docker ps --filter name=opencode -q) \
  opencode run "Add input validation" \
  --server http://localhost:4096 --auto
```

After completion, open the web UI to review the session in the session list.

```
Best for: long-running tasks, batch operations, scheduled jobs
Result: session persists in DB, reviewable in web UI later
```

See [ADR-0010](docs/adr/0010-session-lifecycle-and-background-tasks.md) for the full technical rationale.

### Remote Agent Executor

This deployment is designed to act as a **remote execution backend** for AI agents. Instead of the primary AI (Hermes, Claude Code, Codex, etc.) running tools directly on a resource-constrained instance, it delegates code tasks to OpenCode:

```bash
# Invoked by the primary AI:
opencode run "Implement the user profile page" \
  --server http://opencode:4096 \
  --auto \
  -p "$OPENCODE_PASSWORD"
```

**Benefits:**
- **Resource isolation** — OpenCode has dedicated 4GB/3-core limits, doesn't compete with the primary AI
- **Persistent workspace** — SSH keys, git config, and tools are pre-configured in the OpenCode container
- **Audit trail** — Every delegated task creates a session in the SQLite DB, reviewable in the web UI
- **Same network** — If the primary AI runs on the same Coolify host, `opencode:4096` resolves via Docker DNS

## Connecting OpenCode Desktop

From your local machine:

```bash
opencode --server https://opencode.yourdomain.com
```

You will be prompted for the `OPENCODE_PASSWORD`. Enter it and you are connected.

## Connect Claude Agent (Optional)

The OpenCode UI offers a **Connect Claude Agent** button, which uses your Claude plan (or another Claude Code login) via the pre-installed `claude` CLI. Browser login doesn't work on a headless server, so generate a long-lived token instead:

1. On your local machine (with a browser), install Claude Code and run:
   ```bash
   claude setup-token
   ```
   Complete the login in the browser; the command prints a token.
2. Add the token as the `CLAUDE_CODE_OAUTH_TOKEN` environment variable in Coolify and redeploy.
3. In the OpenCode UI, use **Connect Claude Agent** — it now has credentials to connect with.

Do not set `ANTHROPIC_API_KEY` on this deployment: an API key takes precedence over the plan login and would bill API usage instead.

## SSH Key Setup (Optional)

If you want agents to push code to or pull code from GitHub or GitLab, they need an SSH deploy key.

1. Generate a deploy key on your local machine:
   ```bash
   ssh-keygen -t ed25519 -C "opencode@server" -f ~/.ssh/opencode_deploy_key
   ```
2. Add the **public key** to your GitHub account:
   ```bash
   cat ~/.ssh/opencode_deploy_key.pub
   # Copy the output, then go to GitHub → Settings → SSH and GPG keys → New SSH key
   ```
3. Add the **private key** as an environment variable in Coolify. You can paste the key
   either as a single line or multi-line — the entrypoint handles both formats:
   ```bash
   cat ~/.ssh/opencode_deploy_key
   # Copy the entire output into Coolify's SSH_PRIVATE_KEY field
   ```
4. Set `GIT_USER_NAME` and `GIT_USER_EMAIL` so agent commits are attributed to someone identifiable.

The entrypoint handles both multi-line and `\n`-escaped formats, so paste it as-is.

## GitHub CLI Token (Optional)

If you want agents to use the `gh` CLI (create PRs, manage issues, trigger workflows), add a GitHub personal access token:

1. Go to GitHub → Settings → Developer settings → Personal access tokens → Fine-grained tokens
2. Generate a token with the permissions your agents need (repo, issues, pull requests)
3. Add it as the `GITHUB_TOKEN` environment variable in Coolify

The `gh` CLI autodetects this variable and authenticates automatically.

## Post-Deployment Tools

CodeGraph, Tokscale, the WakaTime plugin, and RTK are pre-installed in the image. Maestria is the only on-demand install — since the config volume persists across restarts, you only need to do it once.

| Tool | Purpose | Activate / install |
|------|---------|-------------------|
| [Maestria](https://maestria.sznm.dev/) | Agent workflow patterns (8 specialists, pipeline orchestration) | `opencode plugin add @maestria/opencode@latest` |
| [opencode-wakatime](https://github.com/angristan/opencode-wakatime) (pre-installed, supports v1+v2) | Track AI coding activity in your WakaTime dashboard | Add `"plugins": ["opencode-wakatime"]` to `~/.config/opencode/opencode.json` and create `~/.wakatime.cfg` with your API key |
| [Tokscale](https://github.com/junhoyeo/tokscale) (pre-installed) | Token usage and cost dashboard for AI coding tools | Just run `tokscale` |
| RTK (pre-installed, v2-compatible) | Shell-output compression for fewer tokens | Active via its OpenCode plugin; check savings with `rtk gain` |

## Security Notes

- The container runs as a non-root user with dropped Linux capabilities (`no-new-privileges`, `cap_drop: ALL`).
- Cloudflare's DNS proxy hides your VPS IP address from direct attacks.
- Cloudflare Access adds an SSO auth layer before traffic reaches your server (recommended).
- No container ports are exposed beyond what your reverse proxy handles (Coolify's proxy on the Coolify path; your own proxy or LAN firewall on the plain-Docker path — never expose 4096 directly to the internet). Port 4096 binds to `127.0.0.1` by default (`OPENCODE_BIND`).
- SSH keys are injected at runtime via environment variables, never baked into the Docker image.
- Persistent volumes store user config and data; the system toolchain (Node.js,
  entrypoint, pnpm/yarn shims, codegraph/tokscale/wakatime in `/opt`, rtk in
  `/usr/local/bin`) comes fresh from the image on every build and cannot be
  shadowed by `opencode-home`. Ad-hoc `npm install -g` by agents lands in the
  image layer and is ephemeral by design — use project-local installs (persisted
  via the workspace volume) for anything that must survive a redeploy.

## Credits

- [OpenCode](https://opencode.ai/) -- the agentic coding tool this whole thing runs
- [ort](https://github.com/grikomsn/ort) by grikomsn -- community OpenCode deployment project that inspired the dev tools setup
- [Coolify](https://coolify.io/) -- the self-hosted PaaS that makes deployment straightforward
- [Cloudflare](https://cloudflare.com/) -- DNS, DDoS protection, and access auth
