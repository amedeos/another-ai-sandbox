# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Rootless Podman containers for running AI coding agents (Claude Code, Claude Code via Vertex AI, Codex, Cursor Agent, opencode) in isolation. Each agent runs in a hardened, read-only container with minimal capabilities, resource limits, and an isolated network stack. An optional eBPF LSM program can block specific commands (e.g., `git push`) inside the container. An optional web dashboard (`web/`) gives browser access to sessions started with `--web`.

## Build & Lint Commands

**Build container images (requires Podman):**
```bash
podman build --format docker --tag localhost/agent-base:latest --file base/Containerfile base/
# or, instead of the line above, with the optional PrusaSlicer layer (off by default; install.sh asks)
podman build --format docker --build-arg WITH_PRUSASLICER=1 --tag localhost/agent-base:latest --file base/Containerfile base/
# claude and cursor: a new INSTALLER_CACHEBUST re-runs the installer stage (ai-sandbox-build passes one on every build)
podman build --format docker --build-arg INSTALLER_CACHEBUST=$(date +%s) --tag localhost/agent-claude:latest --file claude-code/Containerfile claude-code/
podman build --format docker --tag localhost/agent-codex:latest --file codex/Containerfile codex/
podman build --format docker --build-arg INSTALLER_CACHEBUST=$(date +%s) --tag localhost/agent-cursor:latest --file cursor-agent/Containerfile cursor-agent/
podman build --format docker --tag localhost/agent-opencode:latest --file opencode/Containerfile opencode/
```

**Lint:**
```bash
# Shell scripts (CI uses ShellCheck)
shellcheck ai-sandbox ai-sandbox-build install.sh base/ai-sandbox-supervise claude-code/entrypoint.sh codex/entrypoint.sh cursor-agent/entrypoint.sh opencode/entrypoint.sh test/test_bpf_blocker.sh test/test_login_relay.sh test/test_webui.sh

# Web dashboard and Codex sign-in relay (Python; CI runs py_compile + ruff)
python3 -m py_compile web/ai-sandbox-web ai-sandbox-login-relay && ruff check web/ai-sandbox-web ai-sandbox-login-relay

# Containerfiles (CI uses Hadolint)
hadolint base/Containerfile claude-code/Containerfile codex/Containerfile cursor-agent/Containerfile opencode/Containerfile
```

**BPF loader (optional, requires clang, bpftool, libbpf, BTF kernel):**
```bash
make -C bpf/                  # builds loader, installs to ~/.local/bin/ai-sandbox-loader
make -C bpf/ clean
```

**Tests (BPF blocker e2e, requires root + built images + BPF kernel support):**
```bash
sudo bash test/test_bpf_blocker.sh
```

**Tests (web UI e2e, requires built images + python3; NO root):**
```bash
bash test/test_webui.sh
```

**Tests (Codex sign-in relay, python3 + curl only: a fake podman, no images; CI runs it):**
```bash
bash test/test_login_relay.sh
```

## Architecture

There are three main Bash scripts, two Python scripts, and a BPF subsystem:

- **`ai-sandbox`** — the user-facing wrapper. Parses arguments, validates auth/images, constructs a `podman run` command with all security flags, and optionally starts the BPF loader for `--block-cmd` rules. Three execution modes: normal (`exec podman run`), BPF-blocking (starts the container in the background, resolves its cgroup, launches the loader, then `podman attach`), and web (`--web`: starts detached with `--rm`, then attaches with `podman exec ... zellij attach`, so detaching does not kill the agent). Also dispatches the `attach`/`list`/`stop`/`web` subcommands.

- **`ai-sandbox-build`** — standalone build script. Reads Containerfiles from `~/.local/share/ai-sandbox/` (installed by `install.sh`). Builds base first, then agent images on top. `--with-prusaslicer`/`--without-prusaslicer` set the base image's `WITH_PRUSASLICER` build arg; without either, the existing base image's `ai-sandbox.prusaslicer` label is kept.

- **`install.sh`** — installer/uninstaller. Checks prerequisites, copies scripts and Containerfiles, creates config dirs, optionally copies the host's CA bundle for sessions (`--with-host-ca`), builds images, optionally builds BPF loader, handles PATH setup. `--uninstall` reverses everything interactively.

- **`web/ai-sandbox-web`** — the web dashboard. Python, like `ai-sandbox-login-relay`, and standard-library only by policy: this project installs no runtime dependencies. It lists/starts/stops `--web` sessions and serves a browser terminal over SSE (output) plus POST (input), driving containers with `podman exec`.

- **`ai-sandbox-login-relay`** — the Codex sign-in. `codex login` waits for the OAuth redirect on `127.0.0.1:1455` inside the container while the browser is on the host, so `codex_login` in `ai-sandbox` runs the sign-in container under this relay: it binds the host's `127.0.0.1:1455`, runs the `podman run … login` command it is given in the foreground, and hands each callback to the container through `podman exec`. `ai-sandbox codex` signs in this way on its own when the sandbox has neither an API key nor a login, and on `--login`.

- **`base/ai-sandbox-supervise`** — entrypoint shim in every agent image. A transparent `exec "$@"` unless `AI_SANDBOX_WEB=1`, in which case it starts the agent in a detached zellij session and becomes the process that keeps the container alive.

- **`bpf/`** — eBPF LSM command blocker. `block_commands.bpf.c` hooks `bprm_check_security` (binary-only rules, blocks before exec) and uses a tracepoint (binary+arg rules, kills after exec). `loader.c` is the userspace loader using libbpf skeletons. Blocking is scoped to a container's cgroup v2.

**Container image hierarchy:** `base/Containerfile` (Fedora 45 + tooling) → agent-specific Containerfiles (`claude-code/`, `codex/`, `cursor-agent/`, `opencode/`) each `FROM localhost/agent-base:latest`. Nothing an agent needs at runtime may live under `/home/agent`, which is replaced by a tmpfs, and nothing else may be left there either. Podman fills that tmpfs with whatever the image keeps under `/home/agent`, at every start, so a leftover costs every session its size in memory: Claude Code's installer output did, at ~400 MB. Installers that write there (`claude-code/`, `cursor-agent/`) therefore run as `agent` in a build stage of their own, and only their result is copied into `/opt` of the final image. Deleting it in a later layer would not shrink the image, and a thrown-away stage keeps every other side effect of the installer out of the image as well. npm global installs (`codex/`, `opencode/`) already land outside `/home/agent`. CI checks that `/home/agent` stays nearly empty in every agent image. `~/.local` itself must stay a writable directory of the tmpfs, because Claude Code writes its lock files and a `.desktop` entry under it. `claude-code/entrypoint.sh` links only `~/.local/bin/claude`, which is where a native install keeps its launcher, and links it straight to `/opt/claude-local/share/claude/versions/<version>`: `claude doctor` reads that one link and expects a `claude/versions/` directory. The claude image sets `DISABLE_AUTOUPDATER=1`, because an update would only be downloaded into the tmpfs. Do not add `FORCE_AUTOUPDATE_PLUGINS`: it would bring back plugin updates by also overriding the user's own update opt-outs, and the updated plugin code would land in the host's `~/.claude`. Claude Code updates come from rebuilding instead: `ai-sandbox-build` passes a new `INSTALLER_CACHEBUST` to the claude and cursor builds, so each build runs the installer stage again. Cursor Agent's own self-update is left as it is: whatever it downloads in a session goes to the tmpfs.

## CI

Two GitHub Actions workflows on push/PR to `main`:
- **Lint** (`lint.yml`): ShellCheck on all `.sh`/`.bash` files + `ai-sandbox` + `ai-sandbox-build` + `base/ai-sandbox-supervise`; `py_compile` and `ruff` on `web/ai-sandbox-web` and `ai-sandbox-login-relay` (Python, which must stay out of the ShellCheck sweep), and `test/test_login_relay.sh`; Hadolint on all Containerfiles
- **Build** (`build.yml`): Builds all images with Podman, runs smoke tests (`--version` on each agent image, claude and cursor under a session's `--read-only`/tmpfs flags, a check that each agent image keeps under 1 MB in `/home/agent`, `login status` on codex to prove a subcommand still parses after the entrypoint's options, and that the installed codex lists `--no-daemon`, `zellij --version` and `uv --version` in the base image, and `ai-sandbox-supervise` passthrough); also builds the base a second time with `WITH_PRUSASLICER=1` and slices a cube in it headless, and checks that the default build has no PrusaSlicer

## Git Policy

Do NOT create commits automatically. All commits must be reviewed and approved by the user before being made.

## Conventions

- All scripts use `set -euo pipefail` and `#!/bin/bash`.
- Hadolint ignores are in `.hadolint.yaml`: DL3041 (dnf version pinning), DL3007 (FROM :latest for local base), DL3016 (npm version pinning). These are intentional for a rolling-release base.
- Container images are tagged `localhost/agent-{base,claude,codex,cursor,opencode}:latest`.
- `claude-vertex` shares the `agent-claude` image; there is no separate build target.
- Host directories that must persist are bind-mounted **outside** `/home/agent` (e.g. `opencode/` uses `/state`) and symlinked into place by the entrypoint. Mounting them directly under `/home/agent` makes podman create the parent directories as container root, which the `agent` user cannot write into.
- An entrypoint's own options for the agent go **before** `"$@"`: after a subcommand the CLI rejects top-level options (`codex login status --no-daemon` is a usage error), and `--help` hides this because it returns before unknown options are reported. An option a cached, older agent may not know is passed only when the agent's `--help` lists it (`codex/entrypoint.sh`).
- `codex` gets a Codex home of its own, `~/.config/ai-sandbox/codex` mounted as `~/.codex`, never the host's `~/.codex`. It is mounted straight onto `/home/agent/.codex`, as claude-vertex's `~/.claude` is, and with `:z` rather than `:Z`: a private label belongs to one container, so `ai-sandbox codex --login` or a second session would relabel the directory away from a session already running. The `/state` rule above is about deeper paths, whose missing parents podman would create as root, and the parent here is the tmpfs root itself, already owned by `agent`. Codex runs with `danger-full-access`, because its bubblewrap sandbox cannot start under `--cap-drop=ALL`, so everything mounted is writable without a prompt. The host's `~/.codex` holds what the host's codex executes outside any sandbox (`config.toml` `notify`, MCP server commands, hooks). For the same reason, an entrypoint never repairs or rewrites state in a host directory mounted into the container (PR #49 repointed symlinks in the host's `~/.codex`).
- The `agent` user (UID 1000) runs inside containers. `--userns=keep-id:uid=1000,gid=1000` maps host UID to container UID 1000.
- When adding or removing packages in `base/Containerfile`, always update the package list in the **Base Image** section of `README.md` to match.
- PrusaSlicer is opt-in (`ARG WITH_PRUSASLICER`, default 0; `install.sh` asks — yes on a first install, the current image's label on a reinstall — and retries without it when `ai-sandbox-build` exits 3) and has a layer of its own **after** the package layer. Keep it there: even headless it links GL/EGL/X11/GTK3/wx/WebKitGTK, which the package layer's `rpm -e --nodeps` strips for mupdf — added to that `dnf install` list instead, the build would succeed and the binary would not start. Do not run `strip` in that layer either: strip rewrites every file it touches, copying the package layer's files into the new one. The `ai-sandbox.prusaslicer` label is what `ai-sandbox-build` reads to keep the choice across rebuilds, and CI proves the layer with a real headless slice, not `--help`.
- Binaries downloaded into an image, and browser assets downloaded by `install.sh`, are pinned by version **and** verified against a pinned SHA256. Do not add an unverified download.
- Extra CA certificates (a company's internal root) reach sessions only as `NODE_EXTRA_CA_CERTS`: `install.sh --with-host-ca` (opt-in: default no on a first install, kept on a reinstall) copies the host's system bundle to `~/.config/ai-sandbox/ca-certs.pem`, and `ai-sandbox` mounts it `:ro,z` and passes the variable with `-e`. The variable adds to the runtime's own roots, which is why a whole bundle is fine; do not add `SSL_CERT_FILE`, which for OpenSSL replaces the image's bundle instead. Always a copy of ai-sandbox's own, never a symlink or a host system file, because the mount relabels its source; and never a file with a private key in it, because the agent reads everything mounted. Node and Bun read it (opencode, Claude Code, Cursor Agent). Codex does not, so `ai-sandbox` neither checks nor mounts the file for it: a broken file must not stop codex or its sign-in. curl, git and pip inside the container do not read it either; covering them is out of scope.
- Podman labels live under the `ai-sandbox.*` namespace. Any operation on a caller-supplied session name must re-verify `ai-sandbox.web=1` on the container itself (`resolve_web_container` in `ai-sandbox`, `resolve_container` in `ai-sandbox-web`) rather than trusting a listing — that is what makes non-`--web` sessions invisible rather than merely refused.
- **No container port is ever published.** The web layer reaches containers only through `podman exec`; `README.md` records the decision to keep host↔container network plumbing out of scope, and `test/test_webui.sh` enforces it. The Codex sign-in keeps to the same rule: `ai-sandbox-login-relay` listens on the host's `127.0.0.1:1455` only while `codex login` runs in a throwaway container, and forwards just `/auth/callback` and `/success` to it through `podman exec … curl`, with the URL on curl's stdin so that the authorization code never appears in a process listing or on the terminal.
- Anything that both container PID 1 and `podman exec` must agree on (e.g. `ZELLIJ_SOCKET_DIR`) belongs in the Containerfile as `ENV`, not as an entrypoint export: `podman exec` inherits `Config.Env`, not the entrypoint's runtime exports. The same applies to anything the *agent* must see: zellij gives its panes the environment of the zellij server, i.e. of container PID 1, so `TERM` reaches the agent only through `podman run` (`-e`, or the image's `ENV`). A `TERM` passed to `podman exec ... zellij attach` configures the client and never the agent — verified: a pane whose server had no `TERM` has none either, and the agent then renders in black and white.
- Never look a zellij session's socket up by the session name. Since 0.46 it is named by a random id, and a sqlite index under `$HOME/.cache/zellij` maps session names to ids, so `ai-sandbox-supervise` takes the one non-dot socket in the socket directory (a container holds exactly one session). The same index puts zellij's cache directory (`$XDG_CACHE_HOME`, else `$HOME/.cache`) beside `ZELLIJ_SOCKET_DIR` among what PID 1 and `podman exec` must agree on: with a different one, `zellij attach <name>` finds no session. It is the one exception to the `ENV` rule above. Both sides get `HOME=/home/agent` from the `agent` passwd entry, and an `ENV HOME` would also reach the agent images' `USER root` build steps (`npm install -g`), which would then write root-owned files into `/home/agent`. Known limitation, not handled: the agent can delete that index (`rm -rf ~/.cache/*` on a full tmpfs), and a full `/home/agent` may stop name lookups as well, since they open the WAL-mode index read-write (from the source, not yet observed). The session then keeps running but no longer resolves by name, so attach fails from both the terminal and the dashboard and only `ai-sandbox stop` ends it. Wiping `/tmp/zellij-sock` was already fatal before 0.46. A symlink named after the session does not help, because `zellij attach` validates against a listing that skips symlinks. A real fix would either re-register the name (`zellij --session <id> action rename-session <name>`) or address the session by its socket id everywhere.
- Never poll `zellij list-sessions` in a wait loop. Every zellij client connection resets the session's idle teardown, so the poll keeps alive the session it is waiting to see end; watch the session socket instead.
- Always check the exit status of a `podman` call. A bad `--format` template makes podman fail the whole invocation, which an unchecked caller reads as "no containers" rather than as an error. Prefer `--format json` for listings (`list_sessions` in `ai-sandbox-web`); where a template is used, remember its fields are Go **struct** names, not the JSON keys of the same output — the container id is `{{.ID}}`, and `{{.Id}}` is a template error.
- `--web` sessions start in zellij's **locked** mode, with `clear-defaults` on the locked block and only `Alt g` bound (`base/zellij.kdl`). Do not add keybindings and do not restore `default_mode "normal"`: zellij's stock bindings claim Ctrl+G/Q/P/N/S/O/T/H/B and most Alt keys before the pane sees them, and the agents bind several of those themselves (Claude Code: Ctrl+G, Ctrl+O, Ctrl+T, Ctrl+B, Ctrl+R). `clear-defaults` is load-bearing, because stock locked mode reserves Ctrl+G as its way out, and zellij's `Quit` is unbound in every mode: `Ctrl+Q` sits one key from the `Ctrl+O` of the detach chord, and `--rm` makes a quit destructive. The detach chord is therefore `Alt-g` then `Ctrl-o d`, in `README.md` and in `detach_hint` (one function, printed by both attach paths). zellij's default mouse bindings are bound in every mode, locked included, and several of its mouse actions, most of them new in 0.46, can end the session, start a shell that outlives the agent (so the session never ends and `--rm` never fires) or take the keyboard. These lines of `base/zellij.kdl` are therefore load-bearing in the same way:
  - `context_menu_enabled false`: the right-click menu offers *Close pane*, a quit by another route.
  - The `mousebinds` unbinds:
    - `Ctrl Left` on content: Ctrl+drag draws a floating shell.
    - `Alt Left`/`Alt Right`: pane grouping starts a key-capturing plugin where `c` closes the agent's pane. `Alt Left` has a second reason: an Alt+click on a file path in the agent's output goes to the link plugin, which opens it in a floating editor pane. That route runs before the `advanced_mouse_actions` gate, so only the unbind stops it.
  - `advanced_mouse_actions false`: the server's own gate on grouping. It is needed beside the unbinds, because an Alt+drag that starts where no press owner is recorded (the bottom bar) groups panes without any binding.
  - The `compact-bar` alias with `double_click_tab`/`double_click_empty "none"`: rename-tab takes the keys and leads to `x` closing the tab; new-tab opens a shell. The alias replaces the built-in one wholesale, so it must keep `role "compact-bar"`.
  - `session_indicator false`: one click opens the session manager.
  - `attention { startup_card "never" }`: a card that pops up over the agent's top-right corner after an attach, out of reach of the pre-attach `hide-floating-panes`.
  - `scroll_mode_sync false`: scrolling back would switch locked to Scroll mode, whose keys take the typing.
- Browser image paste has **two routes, and both are needed** (`web/static/app.js`). xterm.js encodes Ctrl+V as `^V` and cancels the DOM event, so `attachCustomKeyEventHandler` hands that key back to the browser — match it by `keyCode`, as xterm does, or the two decisions drift apart on a non-Latin layout. The paste event is enough for Firefox; Chromium hands the page no usable image on any gesture (its Ctrl+Shift+V is *paste as plain text*), so both gestures also arm `navigator.clipboard.read()`, which is available only because the dashboard is loopback-only and therefore a secure context. Read the event's `items` as well as its `files`, synchronously — a `DataTransferItemList` is emptied when the handler returns — and keep the listener in the **capture** phase on `#term`, registered once at module scope: xterm's own paste listeners are on the textarea and its root element and would otherwise type the image's `text/plain` sibling at the prompt, and a per-attach listener stacks one upload per Back/Attach cycle. The two routes arbitrate through one gesture record (`armPaste`/`claimPaste`), which *both* must claim before acting, **plus** a `PASTE_SETTLE_MS` window after any delivery: the record alone cannot tell a new paste from the one just served arriving again — the listener sees no gesture in flight either way — and without the window a single Ctrl+V delivered twice in both engines (Gecko dispatches a second paste event per keystroke; in Chromium the clipboard read resolves first). The listener therefore cancels every paste that lands on `#term` and routes text through `term.paste()` itself: one path per gesture is what makes a duplicate recognisable. **Arm the gesture synchronously in the keydown handler**, never inside the timer callback — the paste event lands ~2 ms after the keystroke, so a gesture that only comes into being at +200 ms leaves that event to arm one of its own, and two gestures for one press is two deliveries (the defect that cost several rounds; the timeline that found it is the pattern to reach for again). `sendImage` keeps a last-resort guard on identical byte counts within `PASTE_DUPLICATE_MS`, because the agent must never be handed two paths for one image.
- Nothing in `test/test_webui.sh` can fire a DOM `paste` event, so the browser half of paste is manual: check it in **both** Chromium and Firefox. Keyboard delivery, by contrast, is covered end to end (`test_ctrl_keys_reach_the_pane` runs `cat -v` in the pane and asserts on the bytes that arrive).
