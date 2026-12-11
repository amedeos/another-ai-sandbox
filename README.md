# AI Agent Sandbox

Rootless Podman containers to run AI coding agents (Claude Code, Claude Code via Vertex AI, Codex, Cursor Agent, opencode) in isolation. Each agent runs in a hardened, read-only container with minimal capabilities, resource limits and an isolated network stack.

## Structure

```
ai-sandbox/
├── base/
│   ├── Containerfile          # Base image (Fedora 45, Node.js, Python, Git, ripgrep, zellij, …)
│   ├── ai-sandbox-supervise   # Entrypoint shim: runs the agent inside zellij for --web
│   └── zellij.kdl             # zellij config used by --web sessions
├── bpf/
│   ├── block_commands.bpf.c   # BPF LSM program (hooks bprm_check_security)
│   ├── block_commands.h       # Shared structures (blocked_cmd_key)
│   ├── config.h               # Configuration defines (MAX_BIN_LEN, etc.)
│   ├── loader.c               # Userspace loader (libbpf skeleton)
│   ├── Makefile               # Build system for BPF program and loader
│   └── README.md              # BPF component documentation
├── claude-code/
│   ├── Containerfile          # Claude Code (native installer in a build stage, binary in /opt)
│   └── entrypoint.sh          # Links the launcher into ~/.local/bin, then hands off to the supervisor
├── codex/
│   ├── Containerfile          # OpenAI Codex CLI
│   └── entrypoint.sh          # Runs Codex without its daemon and with the container as its sandbox
├── cursor-agent/
│   ├── Containerfile          # Cursor Agent CLI (installed to /opt to survive tmpfs)
│   └── entrypoint.sh          # Prepares tmpfs home, then hands off to the supervisor
├── opencode/
│   ├── Containerfile          # opencode CLI (any OpenAI-compatible endpoint)
│   └── entrypoint.sh          # Generates opencode.json from AI_SANDBOX_OPENCODE_*
├── web/
│   ├── ai-sandbox-web         # Web dashboard (Python 3, standard library only)
│   ├── ai-sandbox-web.service # systemd user unit for the dashboard
│   ├── assets.sha256          # Pinned browser assets, fetched by install.sh
│   └── static/                # Dashboard UI and browser terminal
├── test/
│   ├── test_bpf_blocker.sh   # End-to-end tests for BPF command blocker
│   ├── test_login_relay.sh   # Codex sign-in relay against a fake podman (no images needed)
│   └── test_webui.sh         # End-to-end tests for the web UI (no root needed)
├── install.sh                 # Installer (and uninstaller) script
├── ai-sandbox                 # Wrapper to start agents
├── ai-sandbox-build           # Build script for container images
├── ai-sandbox-login-relay     # Codex sign-in: hands the browser's callback to the container (Python 3)
├── LICENSE                    # GPLv3
└── README.md
```

## Requirements

- [Podman](https://podman.io/) (rootless) — tested with v4+
- [passt/pasta](https://passt.top/) — network backend (default mode; `slirp4netns` works as fallback)
- Git
- cgroups v2 enabled (default on recent Fedora, Arch, Debian 12+, Ubuntu 24.04+)
- Python 3.9+ and a systemd user manager — only for the optional [web UI](#web-ui)

The installer checks all of these automatically. See [install.sh](#install) for details.

## Quick Start

```bash
# 1. Install (checks prerequisites, builds images, installs to ~/.local/bin)
./install.sh

# 2. Configure API keys (the env file is created automatically by install.sh)
vi ~/.config/ai-sandbox/env
# Uncomment and fill in the keys you need:
#   ANTHROPIC_API_KEY=sk-ant-...
#   OPENAI_API_KEY=sk-...
#   CURSOR_API_KEY=...
#   AI_SANDBOX_OPENCODE_API_KEY=...
#
# For Claude via Vertex AI, also set:
#   CLAUDE_CODE_USE_VERTEX=1
#   CLOUD_ML_REGION=global
#   ANTHROPIC_VERTEX_PROJECT_ID=<your-gcp-project-id>

# 3. Use it!
ai-sandbox claude ~/projects/my-repo
ai-sandbox claude-vertex ~/projects/my-repo   # via Vertex AI + GCP credentials
ai-sandbox codex  .
ai-sandbox cursor ~/projects/other -- chat "find bugs"
ai-sandbox opencode ~/projects/my-repo        # opencode, Ollama Cloud by default
ai-sandbox claude                              # uses current directory
ai-sandbox claude ~/projects/api --dir ~/projects/web   # two repos in one sandbox
```

## Install

The `install.sh` script handles the full setup:

```bash
./install.sh              # full install: prerequisites check, images, BPF (if possible)
./install.sh --no-build   # install the script only, skip container image build
./install.sh --with-web   # install the web dashboard without being asked
./install.sh --no-web     # skip the web dashboard
./install.sh --no-prusaslicer    # build the images without PrusaSlicer, without being asked
./install.sh --with-prusaslicer  # include it without being asked
./install.sh --with-host-ca      # let sessions trust the host's CAs (see below), without being asked
./install.sh --no-host-ca        # do not, and remove a copy made earlier
./install.sh --uninstall  # remove everything (binaries, images, config, PATH entry)
```

What it does:

1. **Checks host prerequisites** — verifies podman, pasta/passt, git, realpath, cgroups v2, sudo, python3 and a systemd user manager are available. Stops on missing required dependencies; warns on optional ones.
2. **Installs `ai-sandbox` and `ai-sandbox-build`** to `~/.local/bin/`.
3. **Copies Containerfiles and entrypoints** to `~/.local/share/ai-sandbox/`.
4. **Creates `~/.config/ai-sandbox/`** and a template `env` file (mode 600) if they don't exist. It then asks whether sessions should trust the host's [extra CA certificates](#extra-ca-certificates): **no** on a first install, and on a reinstall whatever was chosen before.
5. **Builds container images** via `ai-sandbox-build all` (skip with `--no-build`). It first asks whether to include [PrusaSlicer](#prusaslicer-optional): the default is **yes** on a first install, and on a reinstall whatever the current images have, so pressing Enter keeps it. Without a terminal to ask on, that default is taken. If the base image fails to build with PrusaSlicer, the installer warns and builds it without.
6. **Builds the BPF loader** if the toolchain and kernel support are detected (clang, bpftool, libbpf, BTF, BPF LSM). This is optional — ai-sandbox works without it.
7. **Installs the [web UI](#web-ui)** (optional): `ai-sandbox-web`, its browser assets — downloaded once and verified against pinned SHA256 hashes — and a systemd user unit it offers to enable. A failed or mismatched download leaves the dashboard uninstalled with a warning rather than aborting the install.
8. **Checks PATH** — if `~/.local/bin` is not in your `$PATH`, offers to add it to your shell profile.

To uninstall, `--uninstall` stops and removes the web dashboard unit, offers to remove any `--web` sessions still running (they are the only containers that can outlive the shell that started them), removes `~/.local/bin/ai-sandbox`, `ai-sandbox-build`, `ai-sandbox-loader` and `ai-sandbox-web`, `~/.local/share/ai-sandbox/` and the copy of the host's CA bundle, then interactively offers to remove container images, `~/.config/ai-sandbox/`, and the PATH entry from your shell profile.

### Extra CA certificates

An endpoint whose certificate comes from a company's internal CA fails inside the sandbox with `unable to get local issuer certificate`, even when the host reaches it: the images trust only the public CAs that Fedora ships. Opt in on such a host:

```bash
./install.sh --no-build --with-host-ca
```

This copies the host's system CA bundle (`/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem`, or `/etc/ssl/certs/ca-certificates.crt`) to `~/.config/ai-sandbox/ca-certs.pem`. Every session except codex's then gets it, read-only, as `NODE_EXTRA_CA_CERTS`, which the startup banner reports. That variable adds to the agent's own CAs rather than replacing them, which is why the whole bundle can go in, without having to pick the company's certificate out of it. No image is rebuilt.

It is read by Node and Bun, so by **opencode** (whose documentation names it for private CAs), Claude Code and Cursor Agent. Codex does not read it, so its sessions do not get the file at all; `curl`, `git` or `pip` run inside the container do not read it either. The file belongs to install.sh: re-run install.sh to refresh it after the host's CAs change, and `--no-host-ca` to remove it; sessions already running keep the file they started with. A file placed there by hand is replaced or removed the same way. ai-sandbox refuses to start a session if the file is a symlink (its mount relabels the target, which could be a system file), contains a private key (the agent can read it) or holds no certificate.

## Security Model

Every container is launched with the following hardening measures:

| Measure                       | Description                                                |
|-------------------------------|------------------------------------------------------------|
| `--userns=keep-id`            | UID mapping: files created in bind mount have your UID     |
| `--cap-drop=ALL`              | Removes all Linux capabilities                             |
| `--no-new-privileges`         | Prevents privilege escalation (setuid, etc.)               |
| `--read-only`                 | Container filesystem is read-only                          |
| `--pids-limit=512`            | Prevents fork bombs                                        |
| `--cpus` / `--memory`         | Limits CPU and RAM via cgroups v2 (default 2 CPU / 4g, see [Resource Limits](#resource-limits)) |
| `--network=pasta`             | Kernel-backed isolated network (fast, uses user namespaces)|
| `--tmpfs /tmp`                | Temporary writable area, destroyed at session end          |
| `--mount type=tmpfs,dst=/home/agent` | Agent home on tmpfs (mode 0755), destroyed at session end |
| Bind mount only `/workspace/<name>` | Agent sees ONLY the directories you passed in               |
| Extra CA certificates (opt-in) | With `install.sh --with-host-ca`, also the host's CA bundle, read-only at `/etc/ai-sandbox/ca-certs.pem` (not for codex; see [Extra CA certificates](#extra-ca-certificates)) |
| BPF LSM command blocker       | Blocks specific commands (e.g. git push) inside the container via eBPF |
| No published ports            | The web UI never publishes a container port; it reaches sessions via `podman exec` |
| Codex sign-in relay           | Only while a Codex sign-in runs, `ai-sandbox-login-relay` listens on the host's `127.0.0.1:1455` and hands the browser's OAuth callback to the sign-in container via `podman exec` |
| Web sessions are opt-in        | Only containers started with `--web` are labelled and visible to the dashboard |
| Dashboard binds `127.0.0.1`    | Loopback only, behind a 256-bit bearer token in a 0600 file |

## Usage

```
ai-sandbox - Starts an AI agent in a sandboxed container

Usage: ai-sandbox <agent> [directory] [--dir path]... [-- extra args]
       ai-sandbox --build [--with-prusaslicer|--without-prusaslicer] [target]
       ai-sandbox attach|stop <session>
       ai-sandbox list
       ai-sandbox web [options]

Available agents:
  claude        - Claude Code (Anthropic, direct API key)
  claude-vertex - Claude Code via Vertex AI (GCP auth)
  codex         - Codex CLI (OpenAI)
  cursor        - Cursor Agent CLI
  opencode      - opencode CLI on any OpenAI-compatible endpoint

Options:
      --dir [name=]<path> Mount an additional directory (repeatable), at /workspace/<name>
                          Defaults to the directory's basename; set <name>= on collisions
  -b, --block-cmd <b:a>   Block command inside container (repeatable, e.g. "git:push")
  -n, --network-off       Disable network (no API, local only)
  -d, --dns <server>      DNS server (default: 1.1.1.1, env: AI_SANDBOX_DNS)
      --cpus <n>          CPU limit (default: 2, env: AI_SANDBOX_CPUS)
      --memory <size>     RAM limit (default: 4g, env: AI_SANDBOX_MEMORY)
      --home-size <size>  Size of /home/agent tmpfs (default: 1g)
                          Units: b (bytes), k (kilobytes), m (megabytes), g (gigabytes)
      --build [target]    Build container images (all|base|claude|codex|cursor|opencode)
                          --with-prusaslicer / --without-prusaslicer add or drop
                          PrusaSlicer; without either, the current choice is kept
      --web               Run the agent inside a detachable session, visible to the
                          web dashboard (env: AI_SANDBOX_WEB=1)
      --web-name <name>   Session name for --web (default: <agent>-<dir>-<random>)
      --web-size <CxR>    Session geometry for --web when there is no terminal
                          to measure (default: 120x32)
      --non-interactive   Never prompt; fail instead (implied when stdin is not a TTY)
  -v, --verbose           Show the podman command being run
  -h, --help              Show this help

Session management (--web sessions only):
  attach <session>        Attach this terminal to a running session
  list                    List running web sessions
  stop <session>|--all    Stop a session
  web [options]           Run the web dashboard in the foreground

Options for opencode:
      --model <name>      Model to use (default: glm-5.2:cloud, env: AI_SANDBOX_OPENCODE_MODEL)
      --base-url <url>    API endpoint (default: https://ollama.com/v1, env: AI_SANDBOX_OPENCODE_BASE_URL)
      --no-api-key        Do not require AI_SANDBOX_OPENCODE_API_KEY (endpoints that ignore it)

Options for codex:
      --login             Sign in with ChatGPT in the browser, then exit. Done
                          automatically when the sandbox has no login yet
```

## Multiple Repositories

The positional directory is the one the agent starts in. Every `--dir` mounts another directory alongside it, each at its own path under `/workspace/`:

```bash
ai-sandbox claude ~/projects/api --dir ~/projects/web --dir ~/projects/shared
```

```
/workspace/api      -> ~/projects/api      (working directory)
/workspace/web      -> ~/projects/web
/workspace/shared   -> ~/projects/shared
```

The mount name defaults to the directory's basename. If two directories share the same basename, ai-sandbox refuses to start rather than stacking them at one mount point — name one of them explicitly with `<name>=<path>`:

```bash
ai-sandbox claude ~/work/api --dir legacy-api=~/archive/api
# /workspace/api and /workspace/legacy-api
```

All mounts are read-write and each one is a separate bind mount, so the agent still sees nothing outside the directories you listed. Passing the same directory twice is a no-op.

## Resource Limits

CPU and RAM can be raised per run:

```bash
ai-sandbox claude --cpus 12 --memory 24g
```

Or persistently, in `~/.config/ai-sandbox/env`:

```bash
AI_SANDBOX_CPUS=12
AI_SANDBOX_MEMORY=24g
```

Precedence is: command-line flag > `~/.config/ai-sandbox/env` (or shell environment) > built-in
default (2 CPU, 4g).

The memory limit is always enforced. The CPU limit requires CFS bandwidth control in the kernel
(`CONFIG_CFS_BANDWIDTH=y`, which provides `cpu.max`) and, for rootless podman, the `cpu` controller
delegated to your user cgroup. When either is missing, `ai-sandbox` skips `--cpus` instead of
failing to start: the startup banner then reports `CPU unlimited (no cgroup quota)`, and an
explicit `--cpus` prints a warning.

## Customization

Edit the variables at the top of the `ai-sandbox` script:

```bash
MAX_CPUS_DEFAULT="2"   # Number of CPUs (override with --cpus / AI_SANDBOX_CPUS)
MAX_MEM_DEFAULT="4g"   # RAM limit (override with --memory / AI_SANDBOX_MEMORY)
MAX_PIDS="512"         # Process limit
TMPFS_TMP_SIZE="1g"    # /tmp size
TMPFS_HOME_SIZE="1g"   # /home/agent size (units: b, k, m, g)
NETWORK_MODE="pasta"   # "pasta" (fast) or "slirp4netns" (compatible)
DNS="1.1.1.1"          # Default DNS (override with --dns or AI_SANDBOX_DNS)
```

## Agent Details

### Claude Code

Installed via the [native installer](https://claude.ai/install.sh) (npm is deprecated and no longer used). The installer runs in a build stage of its own, and only the binary is copied into the image, under `/opt/claude-local/share/claude/versions/`. That keeps `/home/agent` empty in the image, which matters because podman copies whatever is there into each session's tmpfs, that is, into its memory.

Claude Code is not updated inside a session: the image sets `DISABLE_AUTOUPDATER=1`. An update would only be downloaded into the tmpfs, using ~400 MB of the session's memory, and it would never run, because the container ends when Claude Code exits. A newer version arrives with the next rebuild (`ai-sandbox --build claude`, or `all`), which always runs the installer again. The same setting stops plugin and marketplace updates inside sessions. With `claude`, those happen when Claude Code runs on the host, under your own update settings. `claude-vertex` has a config directory of its own, which no Claude Code on the host uses, so its plugins update only by hand: `/plugin marketplace update <name>` refreshes a marketplace, and `claude plugin update <plugin>@<marketplace>` then updates an installed plugin.

Two authentication methods are supported:

- **API key**: set `ANTHROPIC_API_KEY` in your environment or in `~/.config/ai-sandbox/env`
- **OAuth (Pro/Max subscription)**: run `claude login` on the host first, then `~/.claude/` is automatically mounted into the container

### Claude Code via Vertex AI

Uses the same container image as Claude Code, but authenticates through Google Cloud (Vertex AI) instead of a direct Anthropic API key. Three variables must be set in `~/.config/ai-sandbox/env`:

```
CLAUDE_CODE_USE_VERTEX=1
CLOUD_ML_REGION=global
ANTHROPIC_VERTEX_PROJECT_ID=<your-gcp-project-id>
```

Additionally, `~/.config/gcloud/` must exist on the host with valid credentials (run `gcloud auth application-default login` beforehand). The directory is mounted read-only into the container.

Claude state is fully isolated from the personal `~/.claude/` and `~/.claude.json`:

- **`~/.config/ai-sandbox/claude-vertex/`** is mounted as `~/.claude` inside the container (settings, projects, cache)
- **`~/.config/ai-sandbox/claude-vertex.json`** is mounted as `~/.claude.json` (onboarding state)

Both are created automatically by `install.sh` (or on first run). The onboarding is done only once — subsequent runs reuse the persisted state. The host's personal `~/.claude/` and `~/.claude.json` are never touched.

Vertex variables can be defined in `~/.config/ai-sandbox/env` or exported in the shell — both work. They are passed to the container via `-e` from the current process environment.

### Codex

Installed via `npm install -g @openai/codex`. Two authentication methods are supported:

- **API key**: set `OPENAI_API_KEY` in your environment or in `~/.config/ai-sandbox/env`
- **ChatGPT login** (including Business and Enterprise workspaces), kept in the sandbox's own Codex home, described below. When the sandbox has no login yet, `ai-sandbox codex` signs you in before the session starts. It prints a link: open it in the browser and approve, and the browser lands on Codex's "signed in" page. `ai-sandbox codex --login` signs in again, for instance after Codex reports that the session has expired; `ai-sandbox codex . -- login` does the same. If the sign-in fails, you are asked whether to start the session anyway. No sign-in is attempted when `OPENAI_API_KEY` is set, or when the sandbox's `config.toml` selects another `model_provider`.

  Codex's sign-in sends the browser to `http://127.0.0.1:1455/auth/callback`, where `codex login` is listening, but inside the container, while the browser is on the host's loopback, and no container port is ever published (see [Security Model](#security-model)). So the sign-in runs in a throwaway container of its own, with only the Codex home mounted, and for as long as it lasts `ai-sandbox-login-relay` (python3, standard library only) listens on the host's `127.0.0.1:1455` and hands each callback to that container through `podman exec`. If something on the host already holds port 1455 (a `codex login` running on the host, for instance), the sign-in stops and says so.

  Codex's own sign-in screen, which it shows when a session starts without a valid login, cannot complete the browser sign-in from inside the sandbox: quit and run `ai-sandbox codex --login`. Where the workspace admin has enabled device codes, `ai-sandbox codex . -- login --device-auth` works too, with no relay.

  Copying the host's `~/.codex/auth.json` into the sandbox is not a substitute. Both copies would hold one refresh token, and whichever side refreshes second is signed out ("your refresh token was already used"). A sign-in done in the sandbox gets a token of its own.

**Codex home.** `~/.config/ai-sandbox/codex/` is mounted as `~/.codex` inside the container: login, settings (`config.toml`), sessions and history. `install.sh` creates it with mode `0700`, or the first run does. The host's own `~/.codex` is never mounted, as with [claude-vertex](#claude-code-via-vertex-ai). Codex runs here with its own sandbox off (see below), so it can write anything the container can reach. The host's `~/.codex` holds what the host's codex later executes outside any sandbox: `config.toml` (`notify`, MCP server commands), hooks and rules. It also holds the host's background-server install and socket links, which do not resolve inside the container. Earlier versions of ai-sandbox mounted the host's `~/.codex`, so the first run signs in once. Copy settings into the sandbox's home deliberately, and keep in mind that anything placed there is writable by the agent.

The image's entrypoint adds two settings, placed before any arguments you pass after `--`:

- **`--no-daemon`**: Codex 0.156 and later start a background server meant to be shared between sessions, which a container has no use for. Started inside the sandbox, it would copy a ~370 MB package into the Codex home and leave a self-updater running. Releases before 0.156 have neither the server nor the flag, so the entrypoint passes the flag only when `codex --help` lists it.
- **`sandbox_mode = "danger-full-access"`** (as a `-c` override): Codex's own sandbox (bubblewrap) cannot create its namespaces under the container's `--cap-drop=ALL` and `no-new-privileges`. The container is the boundary, which is the setup Codex's documentation recommends this mode for. An explicit `--sandbox` passed after `--` still takes precedence. Approval prompts are still configured, but with no inner sandbox to step out of, Codex rarely asks: it can write anything in the mounted repositories, including `.git/hooks`, which git on the host would run. A Business or Enterprise workspace can disallow `danger-full-access` through its managed requirements. If yours does, Codex has no working sandbox mode in this image, because its own sandbox cannot run here.

The startup banner shows both, and flags an image built before them: rebuild it with `ai-sandbox --build codex`.

### Cursor Agent

Installed via the official `cursor.com/install` script, in a build stage of its own. Only the installation is copied into the image, at `/opt/cursor-agent`, so that it survives the tmpfs mount on `/home/agent` at runtime and nothing is left under `/home/agent` to be copied into each session's memory. Both of the installer's names, `cursor-agent` and `agent`, are linked in `/usr/local/bin`. Cursor Agent's own self-update is left as it is, so whatever it downloads in a session lands in the tmpfs and is gone at exit. Authenticates through `CURSOR_API_KEY` or via `~/.config/cursor/` (bind-mounted read-write into the container). The `~/.config/cursor/` directory is created automatically by `install.sh` if it doesn't exist.

### opencode

Installed via `npm install -g opencode-ai`. The [opencode](https://opencode.ai) CLI is provider-agnostic: the entrypoint configures it with the `@ai-sdk/openai-compatible` provider, so it works against **any endpoint that speaks OpenAI-compatible `/v1/chat/completions`** — Ollama Cloud, Groq, Together, OpenRouter, vLLM, llama.cpp, LM Studio, and so on.

The default is **Ollama Cloud**, which needs no changes to the container's network stack: only outbound HTTPS, which `pasta` already provides.

Three settings control it, each configurable in `~/.config/ai-sandbox/env`, in the shell environment, or per run on the command line:

| Setting  | Env var                        | Flag           | Default                 |
| -------- | ------------------------------ | -------------- | ----------------------- |
| API key  | `AI_SANDBOX_OPENCODE_API_KEY`  | `--no-api-key` | *(required)*            |
| Model    | `AI_SANDBOX_OPENCODE_MODEL`    | `--model`      | `glm-5.2:cloud`         |
| Endpoint | `AI_SANDBOX_OPENCODE_BASE_URL` | `--base-url`   | `https://ollama.com/v1` |

These are read by ai-sandbox's own entrypoint, not by opencode, hence the `AI_SANDBOX_` prefix used elsewhere in the project. The `OPENCODE_*` namespace is deliberately avoided: it belongs to opencode itself (`OPENCODE_CONFIG`, `OPENCODE_CONFIG_DIR`, …).

Precedence is **CLI flag > env file > shell environment > built-in default**. (The env file is sourced with `set -a`, so it overrides variables already exported in the shell; the CLI flags are applied afterwards and always win.)

```bash
ai-sandbox opencode ~/projects/my-repo
ai-sandbox opencode . --model kimi-k2.6
ai-sandbox opencode . --base-url https://api.groq.com/openai/v1 --model llama-3.3-70b-versatile
```

For the default endpoint, get an API key at [ollama.com/settings/keys](https://ollama.com/settings/keys). Model names there follow the library tags (e.g. `glm-5.2:cloud`); going through a local Ollama daemon acting as a cloud proxy uses different tag conventions.

Two limits worth knowing: `@ai-sdk/openai-compatible` covers `/v1/chat/completions`, so a provider exposing only `/v1/responses` would need the `@ai-sdk/openai` package instead; and authentication is sent as a `Bearer` token, so endpoints wanting a different header (Azure OpenAI's `api-key`, for instance) are not supported as-is.

Session history and the downloaded provider package are persisted on the host under `~/.config/ai-sandbox/opencode/` (`share/`, `state/` and `cache/`), because `/home/agent` is a tmpfs and would otherwise be wiped on exit. These are bind-mounted on `/state` and symlinked into `~/.local/share`, `~/.local/state` and `~/.cache` by the entrypoint: mounting them directly under `/home/agent` would make podman create the parent directories as container root, leaving them unwritable by the `agent` user.

**Pointing at a service on the host:** `--base-url` accepts any endpoint, but `http://localhost:11434/v1` will *not* work — inside the container `localhost` is the container itself, not the host. Reaching a daemon running on the host additionally requires host gateway plumbing (and binding that daemon to something other than `127.0.0.1`, which exposes it beyond the sandbox). That is deliberately out of scope here; `--base-url` and `--no-api-key` are usable today for remote or proxied endpoints.

The [web UI](#web-ui) does not change this. It publishes no container port and adds no host gateway plumbing: the dashboard runs on the host and drives containers through `podman exec`, the same way a person at a terminal does. The container→host direction stays closed, and `test/test_webui.sh` asserts it from inside a running sandbox.

## Base Image

Built on **Fedora 45** and includes: Node.js, npm, Python 3.15 (default), Python 3.14, Python 3.13, Python 3.12 (each with devel and libs — ready for `python3.XX -m venv`), pytest, ruff, uv, yamllint, Git, curl, wget, ripgrep, fd-find, jq, yq, tree, Ansible, ansible-lint, ShellCheck, Vim, OpenShift client (`oc`), strace, poppler-utils (pdfinfo, pdftotext, pdfimages, etc.), mupdf (mutool — GUI binaries removed), pandoc, binutils (strings, objdump, nm, readelf, etc. — `as` and `ld` are removed for hardening), and standard GNU utilities (sed, gawk, grep, findutils, diffutils, patch, tar, gzip, unzip). Optionally it also includes [PrusaSlicer](#prusaslicer-optional).

It also carries **zellij** (~76 MB), the terminal multiplexer behind [`--web`](#web-ui). It is fetched from the official GitHub release as a static musl binary, pinned by version and verified against a pinned SHA256 — the `no-web` variant, since zellij's own web server is not used. Nothing else in the image depends on it, and non-`--web` sessions never execute it.

Two `uv` defaults are overridden in the image, both because `/home/agent` is a tmpfs while the project is a bind mount: `UV_LINK_MODE=copy`, since uv's cache and the `.venv` it populates sit on different filesystems and hardlinking would fall back to copying with a warning on every install; and `UV_PYTHON_PREFERENCE=system`, so the image's own Python interpreters stay the first choice over a managed one installed mid-session, which would live in the tmpfs and disappear at exit. Downloading an interpreter remains the fallback for a version that is not in the image.

The image is size-optimised: weak dependencies are skipped (`install_weak_deps=False`), documentation is excluded (`tsflags=nodocs`), mupdf's unused GUI dependencies (mesa, llvm-libs, X11) are removed after install, ELF binaries are stripped, and everything runs in a single layer. A build with PrusaSlicer brings those GUI libraries back, in a layer of its own — see below.

### PrusaSlicer (optional)

[PrusaSlicer](https://www.prusa3d.com/p/prusaslicer/) (Fedora's `prusa-slicer` package) can be included so that an agent can slice models into G-code from the command line. `install.sh` asks (see [Install](#install)); afterwards `ai-sandbox --build --with-prusaslicer` or `--without-prusaslicer` changes the choice, and a plain `ai-sandbox --build` keeps it — it is recorded on the base image as the `ai-sandbox.prusaslicer` label. Change it with `all` as the target: agent images are built on top of the base, so rebuilding a single agent leaves the others on the previous base (`ai-sandbox-build` warns when that happens). It lands in the base image and therefore in every agent image, adding several hundred MB: even headless, the binary links against GL, EGL, X11, GTK3, wxWidgets and WebKitGTK, so those come back too, along with OpenCASCADE, boost and the rest of its dependencies.

Only the command line is usable — there is no display in the container:

```bash
prusa-slicer --load printer.ini --export-gcode --output part.bgcode part.stl
```

- **Profiles**: `/home/agent` is a tmpfs, so PrusaSlicer's own configuration directory is gone at the end of each session. Keep the printer/filament/print profile (exported from the GUI on the host as an `.ini`) in the repository and pass it with `--load`, or point `--datadir` at a directory inside the project.
- **Output format**: Prusa's own printer profiles set `binary_gcode = 1`, so `--export-gcode` writes binary G-code — whatever `--output` is called, hence `.bgcode` above, which is the extension the firmware expects. With `binary_gcode = 0`, or with no profile at all, it writes text G-code: name the file `.gcode`.
- **No thumbnails**: the command line does not render the preview images that the GUI embeds in G-code.
- **Memory**: large or complex models may need more than the default `--memory 4g`.

Security notes:

- **A 3MF project is code.** A project file carries its settings, including `post_process` scripts that run when G-code is exported ([CVE-2023-47268](https://nvd.nist.gov/vuln/detail/CVE-2023-47268)). Inside the sandbox such a script runs as the `agent` user, with no more than the agent can already do, and `--block-cmd` rules still apply to it — but treat a downloaded 3MF as you would a downloaded script. The model parsers (STL, OBJ, AMF, 3MF, STEP) are a large C++ surface with a history of memory-safety bugs; the sandbox is what contains them.
- **G-code drives a physical machine.** Review temperatures and custom start/end G-code written or changed by an agent before printing.
- **Keep printing out of the sandbox.** Do not give the agent a PrusaLink/OctoPrint API key: with the default network the container can reach your LAN, and so the printer.
- **Never mount the host's X11 or Wayland socket** to get the GUI working: an X11 client can read keystrokes from, and inject input into, every other window on the display, which is a way out of the sandbox.

## Notes

- **Git**: the script passes `GIT_AUTHOR_NAME`, `GIT_COMMITTER_NAME`, `GIT_AUTHOR_EMAIL`, and `GIT_COMMITTER_EMAIL` from the host so that commits inside the container keep your identity.
- **Network**: by default uses `pasta` (faster than `slirp4netns`, uses the kernel's network stack via user namespaces). Change `NETWORK_MODE` to `slirp4netns` if `pasta` is not available. Pass `-n` to disable network entirely. To filter destinations with nftables, create rules on the host that match traffic from the container's network namespace.
- **Detaching**: only sessions started with `--web` survive their terminal closing — see [Web UI](#web-ui). Without it the agent is PID 1 in a foreground container, exactly as before.
- **Agent config persistence**: `/home/agent` is a tmpfs, so agent config (login, cache) is lost on each restart. For auth, use environment variables. If you want to persist config, add a dedicated volume:

```bash
-v "${HOME}/.cache/ai-sandbox/${AGENT}:/home/agent/.config:Z"
```

- **Claude**: if `~/.claude` exists on the host, it is bind-mounted into the container for OAuth session persistence.
- **Claude Vertex**: `~/.config/gcloud` is mounted read-only for GCP credentials. Uses dedicated `~/.config/ai-sandbox/claude-vertex/` and `claude-vertex.json` instead of the host's `~/.claude/` and `~/.claude.json`, ensuring full isolation between personal and vertex sessions.
- **Codex**: `~/.config/ai-sandbox/codex/` is mounted as `~/.codex` (login, settings, sessions), and created (mode `0700`) if it does not exist. The host's `~/.codex` is never mounted. See [Codex](#codex).
- **Cursor**: if `~/.cursor` exists on the host, it is bind-mounted into the container so `cursor-agent` has access to its project state and config. `~/.config/cursor/` is also bind-mounted read-write for auth and configuration persistence.

## Command Blocking (BPF LSM)

You can optionally block specific commands inside the sandbox using eBPF programs that intercept `execve` calls within the container's cgroup. The `--block-cmd` (`-b`) flag is repeatable.

The format is `binary:arg1` where `arg1` is optional:

```bash
# Block git push (git with any other argument is allowed)
ai-sandbox claude ~/project --block-cmd "git:push"

# Block git entirely, regardless of arguments
ai-sandbox claude ~/project --block-cmd "git:"

# Block multiple commands
ai-sandbox cursor ~/project \
  --block-cmd "git:push" \
  --block-cmd "git:push --force" \
  --block-cmd "curl:" \
  --block-cmd "wget:"

# Combine with other options
ai-sandbox codex ~/project --block-cmd "rm:" --network-off
```

How blocking works depends on the rule type:

- **Binary-only rules** (`git:`, `curl:`) — blocked via the LSM hook *before* exec completes. The command is never executed (`-EPERM`).
- **Binary+arg rules** (`git:push`, `git:push --force`) — enforced via a tracepoint *after* exec, when argv is readable. The process is killed immediately (`SIGKILL`).

### Setup

This requires a kernel with `CONFIG_BPF_LSM=y` and `bpf` in the LSM list (`cat /sys/kernel/security/lsm`).

If you ran `./install.sh`, the BPF loader was built and installed automatically (provided the toolchain and kernel support were detected). To build it manually:

```bash
make -C bpf/
```

This compiles the loader and installs it to `~/.local/bin/ai-sandbox-loader`, where `ai-sandbox` expects to find it. You can override the install location with `make -C bpf/ LOADER_DIR=/other/path` and point the script to it via `AI_SANDBOX_BPF_LOADER=/other/path/ai-sandbox-loader`.

The BPF loader runs with `sudo` (required for loading BPF programs). The `ai-sandbox` wrapper handles this automatically when `--block-cmd` is passed. Blocking is scoped to the container's cgroup v2 — host processes are never affected.

See [bpf/README.md](bpf/README.md) for full details on kernel requirements, build dependencies, and how it works.

## Web UI

An optional dashboard that lists, starts and stops sandboxes, and gives you a browser terminal attached to the **same session** as your terminal — both are live read/write clients, and either can come and go without disturbing the other or the agent.

It is entirely opt-in. A sandbox is reachable from the browser **only** if it was started with `--web`; anything else is invisible to the web layer.

### Using it

```bash
# Start a detachable session and attach this terminal to it.
# Alt-g then Ctrl-o d detaches — the agent keeps running.
ai-sandbox --web claude ~/my-project

# From another terminal, or after closing the first one:
ai-sandbox list
ai-sandbox attach claude-my-project-a1b2
ai-sandbox stop claude-my-project-a1b2      # or: ai-sandbox stop --all

# The dashboard (installed by install.sh as a systemd user service):
xdg-open "http://127.0.0.1:8765/?t=$(cat ~/.config/ai-sandbox/web-token)"
```

Opening `http://127.0.0.1:8765/` without the `?t=` gives a form to paste the token into instead; either way the token is exchanged once for an `HttpOnly` session cookie and never appears in a URL again.

The dashboard starts sessions with the same parameters as the command line: agent, the working directory and any number of extra directories (one per line, each mounted at `/workspace/<name>` like `--dir`), an optional session name, CPUs, memory, network on/off, and `--block-cmd` rules one per line. It builds no `podman run` of its own — it invokes `ai-sandbox`, so every session is hardened identically however it was started.

Without `--web` nothing changes: the agent is PID 1 in a foreground container, zellij never runs, and the container carries no labels.

| Flag | Env var | Meaning |
|------|---------|---------|
| `--web` | `AI_SANDBOX_WEB=1` | Detachable session, visible to the dashboard |
| `--web-name <name>` | `AI_SANDBOX_SESSION` | Session name (default `<agent>-<dir>-<random>`; the directory part is filed down to letters, digits, `-` and `_`, so `~/my.repo` gives `claude-my-repo-…`) |
| `--web-size <CxR>` | — | Session geometry when there is no terminal to measure |
| — | `AI_SANDBOX_WEB_ADDR` / `AI_SANDBOX_WEB_PORT` | Dashboard bind address and port |
| — | `AI_SANDBOX_WEB_ROOTS` | Colon-separated roots a dashboard-started session may mount from (default `$HOME`) |

The session name is the single identifier throughout: it is the zellij session, the container name (`sandbox-<session>`), and the dashboard's id for it.

### How it fits together

```
 host                                            container (hardening unchanged)
 ─────────────────────────────────────────      ──────────────────────────────────
 browser ─HTTP/SSE─> ai-sandbox-web                     no published port, ever
 127.0.0.1:8765     (systemd --user)                     │
                       │                          PID 1: entrypoint.sh
                       ├ podman ps --filter label=…        └ ai-sandbox-supervise
                       ├ ai-sandbox … --web                      │ zellij session
                       └ podman exec -it <ctr> ────────>         ▼
                             zellij attach <s>            claude / codex / …
                                   ▲
 terminal ─ ai-sandbox attach <s> ─┘
```

`TERM` and `COLORTERM` are set on the container, not on the attach: zellij hands its panes the environment of the zellij server, which is container PID 1, so that is the only place an agent can learn it has a terminal at all — a `TERM` given to `podman exec … zellij attach` reaches the client and never the agent, which would then render in black and white for every viewer. `--web` passes the launching terminal's own `TERM` (the image's `xterm-256color` is the default for anything else), and refuses to pass on a useless one: a systemd user service has `TERM=dumb`, and handing that to an agent claims a terminal that cannot do colour.

The agent runs inside a detached [zellij](https://zellij.dev) session, which is what makes detaching safe: the terminal and the browser are both ordinary zellij clients, and closing either one leaves the agent untouched. Container PID 1 is a small supervisor that outlives every client and exits only when the agent does, at which point `--rm` removes the container.

### Keys, and how to detach

The session starts in zellij's **locked** mode, so every keystroke goes to the agent. This is not cosmetic: zellij's stock bindings claim `Ctrl+G`, `Ctrl+Q`, `Ctrl+P`, `Ctrl+N`, `Ctrl+S`, `Ctrl+O`, `Ctrl+T`, `Ctrl+H`, `Ctrl+B` and most `Alt` keys before the pane sees them, and the agents bind several of those themselves — Claude Code alone uses `Ctrl+G` (edit the prompt in `$EDITOR`), `Ctrl+O`, `Ctrl+T`, `Ctrl+B` and `Ctrl+R`.

`Alt+g` is the single exception and the one door into zellij's own keybindings: press it for normal mode, and `Ctrl+o d` then detaches a terminal client (`Ctrl+g` locks again). A browser client just goes Back, or closes the tab. Zellij's `Quit` is unbound outright, in normal mode too and not merely unreachable while locked: it sits on `Ctrl+Q`, one fumbled key from the `Ctrl+O` of that chord, and a session quit that way takes the container with it — `--rm` then removes the tmpfs `/home/agent` and `/tmp` along with the agent's state.

The mouse gets the same treatment, because zellij's default mouse bindings are bound in every mode, locked included. Anything that could end the session, start a second shell or take the keyboard from the agent is off:

- The right-click menu. It offers *Close pane*, which ends the session as surely as `Quit` does.
- `Ctrl`+drag, which would draw a floating pane.
- Pane grouping, by `Alt`+click or `Alt`+drag. Its key-capturing selection closes the agent's pane on a plain `c`.
- `Alt`+click on a file path in the output, which would open it in a floating editor pane.
- Double-clicks on the bottom bar, which would rename the tab or open a new one.
- The bar's session indicator, which would open the session manager.
- The switch to zellij's scroll mode when the pane is scrolled back, which would hand the typing to zellij's scroll keys.

A second shell matters because it outlives the agent: the session would never end, and the container would never stop on its own.

The editor behind `Ctrl+G` is the image's Vim: `EDITOR` and `VISUAL` are set in the image, because zellij hands its panes container PID 1's environment and `/home/agent` is a tmpfs where no dotfile would survive.

### Security

The web layer adds no privileges to the sandboxes and no new paths into them.

- **No container port is published** and no host gateway plumbing is added. The dashboard reaches sessions through `podman exec`, exactly as you would from a shell. See the note under [opencode](#opencode) about host↔container networking; this keeps that promise.
- **Sessions are opt-in.** Only `--web` containers carry `ai-sandbox.*` labels. Every attach, stop and exec re-checks the label on the container itself rather than trusting a listing, so a session started without `--web` reports as *absent*, not as refused.
- **The dashboard never builds a `podman run` command.** It starts sessions by invoking `ai-sandbox`, so container hardening stays single-sourced and cannot be weakened from the browser.
- **The start API validates every field** and passes each as its own argv element — no shell is involved. Directories must resolve strictly below `AI_SANDBOX_WEB_ROOTS` (default `$HOME`), so a request cannot ask for a sandbox over `/`.
- **Hidden directories are neither offered nor accepted.** Being below `$HOME` is not enough to be safe to mount: `~/.ssh`, `~/.gnupg` and `~/.config/ai-sandbox` all are, and the last holds the dashboard's own token and the API-key file. Mounts are read-write, so a dot directory would hand a compromised agent the host. A dot component anywhere below the root is refused — from the terminal it still works, because there the person typing is the one choosing.
- **The Directory field completes as you type**, from `GET /api/dirs`, which lists the immediate children of the directory being typed in and never recurses: one `scandir` per request, whatever the size of the tree below, capped at 500 entries. It is bound by the same roots (browsing a root is allowed, mounting one is not), so it cannot be used to probe the filesystem. Matching ignores case as a typing convenience, but the paths offered are the exact names on disk — on a case-sensitive filesystem `~/Repos` and `~/repos` are two directories, and choosing between them is not the server's job.
- **Loopback only**, with a 256-bit bearer token generated on first start in `~/.config/ai-sandbox/web-token` (mode 0600, never mounted into a container, never passed as an environment variable). The bind address is refused if it is not loopback: there is no TLS here, so put a reverse proxy in front if you need remote access.
- Requests are checked for a `Host` we actually bound (a DNS-rebinding defence — note that it does *not* stop a process inside a container, which can send any `Host`; the token does), an `Origin` on the same loopback, and an `X-AI-Sandbox` header on anything state-changing. Browser assets are pinned by SHA256 and served from disk, so the page's `Content-Security-Policy` can be `default-src 'self'` with no CDN at runtime.
- The dashboard is served by Python's `http.server`, which upstream documents as not for production. That is acceptable here precisely because the socket is loopback-only, single-user and token-gated — do not widen it.
- `--block-cmd` rules can be given in the dashboard's start form, one per line, but the BPF loader needs `sudo` and a systemd user service has no terminal to prompt at. The host must therefore grant **passwordless** sudo for the loader; without it `ai-sandbox` refuses the start and the dashboard shows that error. Rules are validated against `<binary>:<argument>` before they are passed on.

### Screenshot and image paste

Press **Ctrl+V** with an image on the clipboard (`Ctrl+Shift+V` works too): it is uploaded into the session's `/tmp` and the resulting path is typed into the prompt, which is what the CLI agents accept. On Chromium the first paste asks permission to read the clipboard — see below for why it has to. PNG, JPEG, GIF and WebP up to 10 MB; the type is confirmed by inspecting the file's magic bytes, and the filename is generated server-side. Text pastes go through xterm's own `paste()` and stay bracketed.

`Ctrl+V` is handled by the browser rather than encoded as `^V`: xterm.js otherwise cancels the keystroke, and the paste gestures that remain are ones Chromium strips the image out of (its `Ctrl+Shift+V` is *paste as plain text*). The cost is that a literal `^V` cannot be typed in the browser terminal.

That handover is enough for Firefox, whose paste event carries the image — read from `items` as well as `files`, because Chromium puts a pasted bitmap only in the former. Chromium hands the page no usable image on either gesture (verified on 141 against a KDE Spectacle screenshot), so both `Ctrl+V` and `Ctrl+Shift+V` arm a second route 200 ms later: `navigator.clipboard.read()`, which asks the clipboard directly and needs no paste event. The dashboard is loopback-only, hence a secure context, which is what makes that API available at all; Chromium asks permission the first time.

Whichever route arrives first wins, and a browser whose event carried the image never reaches the second one — so Firefox is never prompted. Text goes down the second route too when it has to, through xterm's own `paste()`, so it stays bracketed. A delivery then closes the door behind it for 750 ms, and an upload of the identical byte count within 1.5 s is refused outright (the status line says so), because the agent must never be handed two paths for one image. Both exist because a paste has no identity of its own: neither the DOM nor the clipboard API gives a paste an identity, Gecko dispatches a second paste event for the same keystroke, and in Chromium the clipboard read can resolve before the event does — without that window a single Ctrl+V uploaded the screenshot twice in both engines. When neither route produces anything the status line under the terminal says which step came up empty, because a silent paste is otherwise indistinguishable from a keystroke that never arrived.

### Terminal size with two clients

zellij sizes a shared session to its **smallest** attached client — measured against 0.45.1: a 200x50 client and a 100x30 one give a 100x29 session, and it springs back to 200x50 when the small client leaves. A client *larger* than the session shrinks nobody.

So the browser may **grow** the session freely, and that is what it does on attach: it adopts the geometry recorded on the container, then asks for its own window's grid. **Shrinking** is what would drag another client down, so a request for less than the browser's current size is refused with `409` while anyone else is attached; the browser then scales the rendered grid to fit the window instead.

The zoom control in the header changes the type size and asks the session for the grid that now fits — larger type, fewer columns, as in any terminal emulator. When the session cannot follow because another client is attached, the grid stays as it is and is painted at the chosen size, scrolling if it no longer fits.

Two consequences are worth knowing: if you resize your *terminal* while a browser is attached, zellij still reflows to the smaller of the two, and there is no fix for that at this layer; and a session's geometry is fixed when it is created, so `--web-size` (or the dashboard, which sends the browser's own grid) decides where it starts.

### The systemd user service

`install.sh` installs `~/.config/systemd/user/ai-sandbox-web.service` and offers to enable it.

```bash
systemctl --user status ai-sandbox-web
systemctl --user restart ai-sandbox-web
journalctl --user -u ai-sandbox-web -f
```

Two things to know:

- The unit deliberately sets `NoNewPrivileges=no`. Rootless podman execs the setuid helpers `newuidmap`/`newgidmap`, which `no_new_privs` blocks outright — "hardening" that line breaks every sandbox the dashboard starts.
- Without lingering, logging out stops your systemd user manager, and with it the dashboard *and* your running sessions. Enable it if you want sessions to survive logout:

  ```bash
  loginctl enable-linger "$USER"
  ```

If you have no systemd user manager, run the dashboard in the foreground instead:

```bash
ai-sandbox web            # or: ai-sandbox web --port 9000
```

### Tests

```bash
bash test/test_webui.sh   # no root required, unlike the BPF tests
```

## License

[GPLv3](LICENSE)
