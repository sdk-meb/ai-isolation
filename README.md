# ai-isolation-setup 
##### [العربية](./README.ar.md)
A sandbox for AI coding tools on Debian/Wayland. It covers CLIs and desktop apps: Claude Code, Copilot CLI, Cursor, and anything you add later.

- **Root setup is preferred, not required.**
  - As root (`su -`): programs go to `/usr/local`, root-owned, so nothing running as you can modify them.
  - As a normal user: programs go to `~/.local`. This works, with a warning.
- **The config lives in your home.** Each of *your* sandboxed tools has its own file, `~/.config/ai-sandbox/tools.d/<tool>.conf`; `~/.config/ai-sandbox/tools.conf` holds the global defaults. Created from the defaults on first use, private (`600`, folder `700`), and **never visible inside the sandbox** (a tool with `show-config = yes` gets a generated, read-only summary of its own settings instead).
- **Interactive add.** `ai-sandbox-admin add <name>` searches the system and your home for the tool by name and asks a few questions.
- **Nothing changes for you.** The real program is moved aside (`claude` → `.ai-real-claude`) and a tiny wrapper takes its place. Typing `claude`, clicking Cursor in the menu, an IDE or a script calling the absolute path: every caller gets the sandbox. No extra bin folder, no PATH tricks.

> **bubblewrap decides what the AI can see; seccomp user notification decides what it may run.**

| Layer | Program | Job | When it decides |
|---|---|---|---|
| Walls | `bwrap` (bubblewrap) | Which files, processes and devices exist for the tool | Once, at start |
| Guard (optional) | `aisup` (seccomp `USER_NOTIF`) | Which programs the tool may **exec**: allow, deny, or ask you | On every `execve`/`execveat` |
| Sound | `aiaudio` | Microphone and speaker: allow, deny, or ask you | When a recording or playback starts |

---

## How a tool gets started

```
shell `claude` · IDE · script · menu launcher (Exec=/usr/share/cursor/cursor)
        │
        ▼
~/.local/bin/claude          ← now a 5-line wrapper (made by `add` / `list`):
        │                       exec /usr/local/bin/ai-sandbox run claude "$@"
        ▼
ai-sandbox <tool> [args]        reads ~/.config/ai-sandbox/tools.conf
        │
        ▼
[aisup policy] ─► bwrap … ─► ~/.local/bin/.ai-real-claude   (the real program)
```

Root install: `/usr/local/bin/ai-sandbox`. User install: `~/.local/bin/ai-sandbox`.

- Inside the sandbox the original path is the real program again, so a tool can still call itself by name.
- **A tool calling another sandboxed tool** (e.g. `code` runs `copilot`, or a CLI runs a GUI app): no second sandbox. Every other tool in your `tools.conf` has its real program mounted read-only at its original path (`~/.local/bin/copilot` is a symlink to the real program inside, as on the host; a script in your home also gets its own folder, read-only). So calling it just runs the original program, behind the **caller's** walls. To give it its files too, list it in the caller's **`runs =`** (see [`tools.conf`](#toolsconf)); otherwise it may need to log in again or get a token through `env-pass` (e.g. `GH_TOKEN`). If a wrapper is still reached somehow, the launcher sees it is already inside (marker `/run/.ai-sandbox` + pid 1 is `bwrap`) and runs the real program directly. `$AI_SANDBOX` names the outer tool.
- **Updates:** run the real one outside the sandbox, e.g. `~/.local/bin/.ai-real-claude update`. If an update writes a new program over the wrapper (e.g. `npm install -g` of a newer version), the shell hook (at every shell start) moves it aside and wraps it again.
- **Root-owned folders** (e.g. `/usr/share/cursor`): `add`/`list` use `sudo`. A file owned by a Debian package is moved with `dpkg-divert`, so `apt upgrade` installs new versions to `.ai-real-<tool>` and **never touches the wrapper**. See [Updates, packages and secrets](#updates-packages-and-secrets).
- Arguments pass through unchanged (`claude --resume`, `cursor .`).

---

## Files

This folder is the source. `install` copies the programs from it.

| Source file | Root install (preferred) | User install | Purpose |
|---|---|---|---|
| `ai-sandbox.sh` | `/usr/local/bin/ai-sandbox` | `~/.local/bin/ai-sandbox` | Launcher. Reads your `tools.conf` and builds the bwrap (+ aisup) command. |
| `ai-sandbox-admin.sh` | `/usr/local/bin/ai-sandbox-admin` | `~/.local/bin/ai-sandbox-admin` | Install, plus managing your tools. |
| `undo.sh` | `/usr/local/bin/ai-sandbox-undo` (+ copy in `/var/lib/ai-sandbox/`) | `~/.local/bin/ai-sandbox-undo` (+ copy in `~/.local/state/ai-sandbox/`) | Reverses logged changes. Self-contained. |
| `lib.sh`, `check.sh`, `shell-hook.sh`, `completion.zsh` | `/usr/local/lib/ai-sandbox/` | `~/.local/lib/ai-sandbox/` | Config parser, wall tests, re-wrap-after-update hook, zsh TAB completion (the hook loads it in zsh: commands, your tools, `--all`/`secrets`, undo's options and open run ids). |
| `paths.conf` | `/usr/local/lib/ai-sandbox/` | `~/.local/lib/ai-sandbox/` | **Every name, folder, file name and program the scripts use** (install folders, state and config locations, the `.ai-real-` prefix, `bwrap`/`zenity`/`cc`, the read-only system mounts, search folders...). The code holds none of them. Fail closed: a missing key or a bad line stops every program. Change names *before* installing. The installer writes the lib folder into the installed scripts (`LIB_DIR=`) and the admin path into the shell hook (`ADMIN=`). |
| `aisup.c` | `/usr/local/lib/ai-sandbox/aisup` | `~/.local/lib/ai-sandbox/aisup` | seccomp exec supervisor. Compiled if `libseccomp-dev` + `cc` are present. |
| `aiaudio.c` | `/usr/local/lib/ai-sandbox/aiaudio` | `~/.local/lib/ai-sandbox/aiaudio` | Microphone / speaker guard. Compiled if `cc` is present. |
| `tools.conf`, `policy.conf` | `/usr/local/lib/ai-sandbox/` | `~/.local/lib/ai-sandbox/` | **Defaults**, copied into each user's config on first use. |
| `install.sh` / `uninstall.sh` | — | — | `install.sh` installs (see above; it runs the source copy of `ai-sandbox-admin`). `uninstall.sh` is a shortcut for `ai-sandbox-admin uninstall`. |
| `Makefile` | — | — | Builds `./aisup` and `./aiaudio` locally, for development only. |

Per user, always in your home:

| Path | What |
|---|---|
| `~/.config/ai-sandbox/tools.d/<tool>.conf` | **One of your AI tools** and what it may see. |
| `~/.config/ai-sandbox/tools.conf` | The **global defaults** of every tool (and, old form, tools still written as `[sections]`). |
| `~/.config/ai-sandbox/policy.conf` | Your aisup exec rules. |
| `<dir>/<tool>` (the original path, e.g. `~/.local/bin/claude`) | The wrapper. |
| `<dir>/.ai-real-<tool>` | The real program, moved aside. `remove` / `remove --all` put it back. |
| `~/.local/state/ai-sandbox/` | Action log, backups, and a copy of `ai-sandbox-undo` (root: `/var/lib/ai-sandbox/`). Never visible inside the sandbox. |

**How your config is protected:**
- The launcher only starts if your config files belong to you and aren't group/world-writable.
- It **refuses to start** a tool whose project or `rw` paths would make any of these writable inside the sandbox: the config, any tool's wrapper, the user-install programs, `~/.zshrc` or `~/.bashrc`.

---

## Install

**Preferred: as root.**
```sh
su -
apt install bubblewrap                    # required
apt install passt                         # for net = private
apt install xdg-dbus-proxy                # for sync = … (gui tools follow your settings live)
apt install libseccomp-dev gcc zenity     # optional: aisup, sound, the ask dialogs
apt install libnotify-bin                 # optional: "is using your microphone" notices
cd /home/<you>/Workspace/sh-scripts/ai-isolation-setup
bash install.sh
exit
```
Root install:
- copies the programs and default configs into `/usr/local`
- builds `aisup` and `aiaudio`
- adds the re-wrap hook to `/etc/zsh/zshrc` and `/etc/bash.bashrc`

It **doesn't touch any home**. Each user then runs this once, as themselves:
```sh
ai-sandbox-admin list     # creates ~/.config/ai-sandbox/, asks before wrapping each tool
```

**Alternative: as your normal user** (no root needed):
```sh
cd ~/Workspace/sh-scripts/ai-isolation-setup
bash install.sh           # → ~/.local, hook in ~/.zshrc + ~/.bashrc, wraps your tools
```
User install refuses to run if a root install already exists. In that case, just run `ai-sandbox-admin list`.

> This folder is inside `~/Workspace`, which Cursor can write to. Review its changes before installing, especially as root.

**Then** open a **new terminal** and check:
```sh
head -5 ~/.local/bin/claude   # → "# ai-sandbox wrapper …"
cd ~/Workspace/some-project
ai-sandbox-admin check   # all PASS?
claude                   # sandboxed
```

---

## Commands

### `ai-sandbox`

| Command | What it does |
|---|---|
| `ai-sandbox <tool> [args…]` | Start a tool from your `tools.conf` sandboxed. The wrappers call this (as `ai-sandbox run <tool>`, same thing). |
| `ai-sandbox shell` | Built-in test profile: bash with only the common rules. |
| `ai-sandbox <tool> [args…]` for a `run =` tool | A tool that is **not installed** (a source checkout, `npx …`, a test) has no wrapper: this is the only way it starts. See [Tools that are not installed](#tools-that-are-not-installed-run). |

That is its only job. Everything else is in `ai-sandbox-admin`.

| Variable (per run) | Effect |
|---|---|
| `AI_PROJECT=/path` | Use this project dir instead of the one in `tools.conf`. |
| `AISUP=1` | Force the exec supervisor on. |
| `AI_NEW_SESSION=0` | Don't detach from the terminal (see TIOCSTI below). |
| `AI_DEBUG=1` | Print the final command before running it. |

### `ai-sandbox-admin`

| Command | Run as | What it does |
|---|---|---|
| `uninstall` | root → system install; user → user install | Remove the programs. A user uninstall also runs `remove --all` and asks before deleting `~/.config/ai-sandbox`. Before a root uninstall, users should run `remove --all`. |
| `add [name]` | you | Interactive add (see below). |
| `remove <name>` | you | Put the real program back (and remove a dpkg diversion), then delete the tool's section. Logged, so `ai-sandbox-undo last` brings it back. Its data is kept. |
| `update [name]` | you | Change a tool you already added from a menu, without editing its file: `show-config`, project, type, add/remove `rw` / `ro` / `rw-file` paths (secrets are refused), args, `env-pass`, aisup, `runs`, network, microphone, speaker, its own `policy` / `secrets` file. Shows the diff, checks it like `add` does, and asks before saving. Logged: `ai-sandbox-undo last` reverses it. The programs (`exec`/`wrapped`, or `run`) are changed with `remove` + `add`. |
| `update secrets` | root or you | Same, for the secrets rules: add a `deny`, un-hide a built-in entry with `allow`, or remove a rule. As root it edits `/etc/ai-sandbox/secrets.conf`; as you, `~/.config/ai-sandbox/secrets.conf` (root install: `deny` only). A rule it can't parse is refused before saving. |
| `remove --all` | you | Put every real program back. The config is kept. |
| `list` | you | Shows every tool (a file in `tools.d/` that isn't `NAME.conf` with letters, digits, `_` and `-` is skipped with a warning), what it may see (project, `rw`, `ro`, `runs`, aisup) and its status: `boxed` (sandboxed), `not-synced` (in `tools.conf`, not wrapped yet: runs unsandboxed), `replaced` (an update wrote over the wrapper), `orphan` (real program gone), `missing` (not installed), `removed` (taken out with `remove`; shows the `ai-sandbox-undo` id to bring it back), `command` (a `run =` tool: not installed, nothing to wrap, start it with `ai-sandbox <tool>`). Then offers to wrap the `not-synced`/`replaced` ones (sudo for root-owned folders). Changes nothing unless you say yes. Run it after editing the config by hand. If some tools are still `[sections]` of `tools.conf` (old form), it offers to move each one to `tools.d/<tool>.conf`, in one logged run (`ai-sandbox-undo last` puts them back). |
| `check` | you | Run the wall tests from the current directory (`AISUP=1` for the supervisor). |

The shell hook does the re-wrap part of `list` silently at every shell start (never with sudo).

`add`, `remove`, `update [name]` and `list` refuse to run as root, because the config is per user (`update secrets` is the exception: as root it edits `/etc/ai-sandbox/secrets.conf`).

### What `add` asks

1. **Which program.** It searches `/usr/bin`, `/usr/sbin`, `/usr/local/bin`, `/usr/games`, `/opt`, `/usr/share`, `/usr/lib`, `/snap/bin`, plus your `~/.local/bin`, `~/.local/share`, `~/Applications`, `~/bin`, and the npm/bun/cargo/deno bin dirs. You pick one or more results by number (`4`, or `4 3` / `4,3`), or type one or more paths. **The first one is the main program.** Pick several when one tool has several programs, e.g. Devin's CLI script `/usr/share/devin-desktop/bin/devin-desktop` and its app binary `/usr/share/devin-desktop/devin-desktop`: each one gets its own wrapper and all of them run in the same `[section]`. If you pick a symlink and also its target (`/usr/bin/devin-desktop` → `…/bin/devin-desktop`), only the target is wrapped: the symlink already leads to that wrapper. `.desktop` files are not listed as programs.
   The last choices are **type a path by hand** and **not installed: a command to run**. The second one asks for a command (`pnpm dsh`, `npx -y @scope/tool`, `~/src/x/run.sh`) and writes a `run =` tool: no move, no wrapper, no program-folder step; it still asks the name, type, project, files in your home, env, aisup and `runs`. See [Tools that are not installed](#tools-that-are-not-installed-run).
2. **Profile name** (its `[section]`), plus **type**: `cli` or `gui`. It guesses `gui` if a menu launcher matches or the app is Electron.
3. **Project folder:** `cwd` for CLIs, `~/Workspace` for GUIs by default.
4. **Its files in your home, rated.** First it asks for **other names** its files may use (VS Code: `code` → also `vscode`, `Code`; a hint is pre-filled for known tools). It looks directly inside `~`, `~/.config`, `~/.local/share`, `~/.local/state` and `~/.cache` and shows every match as a table, most important first:
   ```
      #  type  importance   path
      1  dir   ##### 5/5    ~/.copilot/
                              main config: settings, login, extensions  -> suggested: read-write
      2  file  ####. 4/5    ~/.copilot.json
                              config file: settings/login (lost each run if skipped)  -> suggested: read-write file
      3  dir   ###.. 3/5    ~/.local/state/copilot/
                              state/logs: works without, forgets between runs  -> suggested: read-write
      4  dir   ..... 0/5    ~/.config/github-copilot/
                              SECRET (~/.config/github-copilot) - never visible inside  -> suggested: BLOCKED
   ```
   Importance: **5** main config dir (`~/.<name>`, `~/.config/<Name>`), **4** config file or `~/.local/share/<name>`, **3** `~/.local/state`, **2** cache (rebuilt each run if skipped) or a plain non-dot folder, **1** the name only *contains* the term (probably another program), **0** blocked (a secret). Anything you skip is gone after each run, because `$HOME` inside is an empty tmpfs. **Blocked** entries can't be picked: a known secret (the same list the launcher uses). A path another tool already uses **can** be picked: it shows `hint: SHARED with [tool], both will see it`. Answer **Enter** to take all suggestions, or **n** to decide each one (folder: `w` read-write / `r` read-only / `n` skip; file: `w` / `n`). Then you can **add paths by hand** (e.g. a folder nested elsewhere). Those are checked the same way, and a path that doesn't exist yet is created at the first run.
5. **The move.** Prefix for the real program (default `.ai-real-`), then a confirmation: `<path>` → `<dir>/.ai-real-<name>`, wrapper at `<path>`, for each picked program. How it moves:
   - a file **owned by a Debian package** → `dpkg-divert --rename` (with sudo), so package upgrades go to `.ai-real-<name>`;
   - any other file in a folder you can't write → `sudo mv`;
   - your own files → plain `mv`.
5b. **Program folder (home installs only).** If the program lives in your home, it offers read-only access to its folder. For an npm package it offers the whole package folder (`…/node_modules/<pkg>`). If the program is a symlink into a `versions/` folder (Claude Code style: `~/.local/bin/claude` → `~/.local/share/claude/versions/<ver>`), or sits in one, it also adds `exec-newest = <that folder>/*`.
6. **Extra arguments, environment variables, and the tools it runs.** `Tools it may run, with their files` lists your other tools; the names you give become `runs =`. Menu launchers need nothing: they start the original path, which is now the wrapper. For Electron apps the suggested arguments are `--ozone-platform=wayland --password-store=basic`.
7. **aisup:** yes or no. For a GUI app outside your home, `exec-allow = <app dir>/*` is added automatically.
8. **Save.** It shows the new `[section]` and runs the same checks as the launcher (files shared with another tool only print a hint). If you confirm, it writes it as `~/.config/ai-sandbox/tools.d/<name>.conf` and does the move(s).

---

## `tools.conf` and `tools.d/`

```
~/.config/ai-sandbox/
  tools.conf            the global defaults (key = value lines, see below)
  tools.d/claude.conf   one tool per file: its name is the file name (the wrapper runs `ai-sandbox run claude`)
  tools.d/dsh.conf
  policy.conf  secrets.conf
```
- **A tool's file** holds that tool's `key = value` lines, with **no `[header]`** (a `[section]` line in it is an error). The name is the file name: letters, digits, `_` and `-`, ending in `.conf`; other files are skipped (`list` warns). The folder is `700` and each file `600`, yours: the launcher refuses to start a tool whose file or folder is group/world-writable or not yours. Errors name the file: `config error: claude.conf:3: …`.
- **Old form:** a `[claude]` section in `tools.conf` still works, with a warning in `add` / `list` / `update`. `list` offers to move every old section to its own file; `update <tool>` moves that one when it saves. A tool in both places is an error until you keep one.
- **`show-config = yes`** (per tool or global; default no): the tool may read **its own settings** inside, at `/run/.ai-sandbox/config` (`paths.conf`: `inside-config`; also in `$AI_SANDBOX_CONFIG`). The launcher **generates** that file at each start, read-only: what applies to this run, after globals, `runs =` and `share`/`sync` are merged: the program (`run` or `exec`), type, the real project folder, net and ports, mic, speaker, aisup, every `rw` / `rw-file` / `ro` that is mounted, `runs`, `share`, `sync`, `env-pass` names, `env-set` **names only** (`NAME=(hidden)`: values can be keys) and `exec-allow`. Never in it: the config files themselves, `policy.conf` / `secrets` rules, or other tools' settings. Use it so an agent knows what it may touch without guessing.

The keys of a tool (here as the file `tools.d/claude.conf`; in the old form the same lines follow `[claude]` in `tools.conf`):

```ini
# tools.d/claude.conf
wrapped = ~/.local/bin/claude     # ORIGINAL path → becomes the wrapper
exec = ~/.local/bin/.ai-real-claude   # where the real program is moved (absolute or ~/…)
type = cli                        # cli | gui
project = cwd                     # cwd | /dir   (read-write work area)
rw = ~/.claude                    # read-write dir, created if missing   (repeatable)
rw-file = ~/.claude.json          # read-write file, created if missing  (repeatable)
ro = ~/.local/share/claude        # read-only dir, skipped if missing    (repeatable)
share = dconf fonts icons         # desktop settings it sees, as at start (see Desktop settings)
sync = theme                      # … and follows live (gui tools)
args = --flag                     # always passed to the program
env-set = DISABLE_AUTOUPDATER=1   # set inside                            (repeatable)
env-pass = ANTHROPIC_API_KEY      # copied in from your environment
exec-allow = /usr/share/x/*       # extra aisup allow rule                (repeatable)
exec-newest = ~/.local/share/claude/versions/*   # run the newest version found there
aisup = no                        # yes = run under the exec supervisor
mic = ask                         # no | ask | yes  (see Microphone and speaker)
speaker = ask                     # no | ask | yes
net = private                     # private | host | none  (see Network)
host-ports = 5432                 # private: ports of your localhost it may use     (repeatable)
open-ports = 3000                 # private: its ports you can open on localhost    (repeatable)
runs = copilot                    # other sandboxed tools it starts (see below)
policy = policy-claude.conf       # its own exec rules, INSTEAD of policy.conf   (optional)
secrets = secrets-claude.conf     # its own secrets rules, INSTEAD of secrets.conf (optional)
show-config = no                  # yes = it may read its own settings, generated (see above)
```

- `#` starts a comment anywhere on a line.
- **Global defaults.** `key = value` lines in `tools.conf` (above its first `[section]`, if it still has old-form ones) apply to every tool that doesn't set that key itself. A tool's own line replaces the global one; for repeatable keys (`rw`, `ro`, …) a tool's lines replace all the global lines of that key. Any key may be global except `exec`, `wrapped`, `exec-newest`, `run` and `runs`. In a tool, **`key` alone or `key =`** clears that key for the tool (the global value is dropped); lines after it add again. **There are no defaults in the code:** `type`, `project` and `aisup` must get a value, from the tool or a global line, and every tool needs `exec` (an installed program) or `run` (one that is not); `net` should (without one: `net-unset` in `paths.conf` = `host`, with a warning at every start) (a new `tools.conf` starts with `type = cli`, `project = cwd`, `aisup = no`, `net = private`; an older one needs these lines added at the top). `add` suggests the global values and leaves out a line that equals them.
  ```ini
  aisup = yes                 # every tool asks before unknown programs …
  env-pass = HTTPS_PROXY

  [claude]
  aisup = no                  # … except this one
  env-pass                    # and gets no HTTPS_PROXY
  ```
- **Every line is checked**, at every start and by `add`, `update`, `list`. A wrong one gives `config error: tools.conf:12 [claude]: type = window: must be cli or gui`: an unknown key, a value missing or not matching its rule (`type` cli|gui, `aisup` yes|no, `net` private|host|none, ports 1-65535, paths full `/…` or `~/…`, `env-set` NAME=VALUE, `env-pass` variable names, `exec-allow` /… or *…, `runs` existing tools, `share`/`sync` items listed in `paths.conf` `shareable` (`share` of an item that has only a live part, like `notify`, is refused: use `sync`), `policy`/`secrets` existing files), a single-value key set twice, no `exec`, a bad `[section]` name. The tool then doesn't start (without a terminal: an error dialog), `list` shows it as `broken`, and the error is appended to `~/.local/state/ai-sandbox/errors.log` (also every refused start).
- `shell` is a reserved name.
- A section without `wrapped =` is skipped by `list` with a warning (nothing would start it sandboxed).
- **Several programs in one tool:** repeat `exec =` + `wrapped =` as pairs, in order (the Nth `exec` is the real program behind the Nth `wrapped`). The first pair is the main program; `exec-newest` only applies to it. The numbers must match, or the section is refused.
  ```ini
  [devin]
  exec = /usr/share/devin-desktop/.ai-real-devin-desktop        # main: the app binary
  wrapped = /usr/share/devin-desktop/devin-desktop
  exec = /usr/share/devin-desktop/bin/.ai-real-devin-desktop    # its CLI script
  wrapped = /usr/share/devin-desktop/bin/devin-desktop
  ```
  An extra program's wrapper runs `ai-sandbox run --via <its path> <tool>`, and the launcher only accepts a `--via` path listed in that section. Inside the sandbox every `wrapped` path is its real program again, so the programs can call each other (the CLI script runs the app binary, not a second sandbox). `list`, `remove` and the shell hook handle every pair.
- <a id="tools-that-are-not-installed-run"></a>**Tools that are not installed: `run = COMMAND [ARGS…]`**, instead of `exec` / `wrapped`. For a source checkout run with `pnpm …`, a package you only want through `npx`, or a quick test. Nothing is moved or wrapped, so the command itself (e.g. `pnpm`) keeps running normally for everything else; the tool starts **only** with `ai-sandbox <name> [more args]` (the extra args are added at the end). `list` shows it as `command`, and the shell hook leaves it alone.
  ```ini
  [dsh]
  run = pnpm dsh                    # ai-sandbox dsh web  ->  pnpm dsh web, inside
  project = ~/Workspace/ai-test/deepseek-hurm/deepseek-harness   # where it starts; read-write
  net = private
  open-ports = 3080                 # its web UI, opened to your browser
  rw = ~/.cache/pnpm
  ```
  - **COMMAND** is a full path (`/…`, `~/…`) or a name looked up on **your** `PATH` when it starts (outside). A sandbox wrapper is refused: start that tool by its own name, or use `runs =`. Words are split on spaces; quotes and backslashes are refused.
  - That file is visible read-only inside, at the path it was found under; for a script in your home, its folder too (an npm package: the whole `…/node_modules/<pkg>`), unless that is your home itself. Its folder goes first on `PATH` inside, so the program can call itself by name. Anything else it needs from your home (a runtime, a store, its settings) goes in `ro` / `rw`.
  - The **project** is where it starts (or your current folder, if that is inside it) and the only place it may write besides `rw`. For a source checkout that is the checkout, so the code it runs is writable inside: build and install it there, in the box. Don't run that code outside the box afterwards.
  - Nested: a `run =` tool has no wrapper, so another sandboxed tool can't start it by name; give that tool `runs = <name>` and the files it needs instead.
- **`runs = B C …`**: this tool starts those sandboxed tools (an editor runs `copilot`, a CLI runs a GUI app). They run inside *this* tool's sandbox, so it also gets their `rw`, `rw-file`, `ro`, `env-set`, `env-pass`, `exec-allow`, `host-ports`, `open-ports`, `share` and `sync` (but keeps its own `net`), all through the same secret checks. If one of them is `type = gui`, a `cli` tool also gets the GUI parts (Wayland socket, GPU, `/sys` read-only, runtime dir; its `/tmp` stays fresh). With no Wayland session it warns and starts anyway, without them. An unknown name is ignored with a warning.
  ```ini
  [code]
  wrapped = /usr/bin/code
  exec = /usr/bin/.ai-real-code
  type = gui
  rw = ~/.config/Code
  runs = copilot          # copilot inside VS Code finds its login in ~/.copilot
  ```
- **Several tools may use the same files** (`[code]` and `[copilot]` both `rw = ~/.copilot`). That is allowed. `add` and `list` print `hint: [x] '~/.copilot' is shared with [y]: both tools see it`; the launcher says nothing.
- **A new sandbox for every run.** The same tool can run many times at once; each run gets its own sandbox (and a gui tool its own runtime dir and `/tmp`, in `<runtime-dir>/.run-<tool>.*`). A run's folder is deleted by a later launch once the last process of that run has ended. All runs of a tool still share its files (settings, profile), so an app that allows only one instance per profile may refuse a second window or open it in the first one.
- **Config files per tool.** By default every tool uses the three shared files: `tools.conf`, `policy.conf` and `secrets.conf`. Two optional lines in a `[section]` give one tool its own files:
  - **`policy = FILE`**: that tool's aisup rules. They are used **instead of** `policy.conf`; the shared file is ignored for that tool. The launcher still puts `allow <bwrap>`, `allow <its exec>` and its `exec-allow` lines first.
  - **`secrets = FILE`**: that tool's secrets rules, used **instead of** your `~/.config/ai-sandbox/secrets.conf`. The built-in `secrets.list` and the admin's `/etc/ai-sandbox/secrets.conf` always apply too, so a tool's own file can't un-hide what those hide. Same rules as your `secrets.conf`: `deny` and `allow` in a user install, `deny` only in a root install.
  ```ini
  [copilot]
  wrapped = ~/.local/bin/copilot
  exec = ~/.local/bin/.ai-real-copilot
  rw = ~/.copilot
  aisup = yes
  policy = policy-copilot.conf    # stricter exec rules for this tool only
  ```
  Every FILE is a **file name in `~/.config/ai-sandbox/`** (sub-folders ok; no `/`, `~` or `..`, and a symlink may not point out of the folder). So, like `tools.conf`, it is never visible inside a sandbox and can't be made writable by `rw`. It must exist, belong to you, and not be group/world-writable. Otherwise the tool shows as `broken` in `list` and won't start. `update <name>` can set `policy` and `secrets` and offers to create the file as a copy of the shared one. A tool started through `runs =` runs inside the caller's sandbox, so the **caller's** policy and secrets apply.

The default tools:

| Tool | Program | Read-write | Read-only | Notes |
|---|---|---|---|---|
| `claude` | `~/.local/bin/claude` | `~/.claude`, `~/.claude.json` | `~/.local/share/claude` | `DISABLE_AUTOUPDATER=1`; passes `ANTHROPIC_API_KEY` |
| `copilot` | `~/.local/bin/copilot` | `~/.copilot` | — | passes `GH_TOKEN`, `GITHUB_TOKEN`, `COPILOT_GITHUB_TOKEN` |
| `cursor` | `/usr/share/cursor/cursor` | `~/.config/Cursor`, `~/.cursor`, project `~/Workspace` | — | gui; Wayland, no keyring; root-owned folder → `list` uses sudo |

---

## Updates, packages and secrets

- **Tools that update into a `versions/` folder** (Claude Code). Tested with the real updater (2.1.311 → 2.1.325): it sees that `~/.local/bin/claude` is not its symlink, prints *"auto-update leaves it untouched"*, and only adds the new version under `versions/`. The wrapper stays byte-identical, also when you re-run the official installer.
  - **Old versions pile up.** Because of the wrapper, the updater says it *"cannot tell which version your launcher needs, so it keeps them all"*. Delete old folders in `~/.local/share/claude/versions/` yourself now and then; `exec-newest` always runs the highest one.
  - **This is what those versions do, not a promise.** Anthropic can change the updater. `../vm-test` installs *today's* stable and latest each run, so re-run `tests/run-all.sh 00 60 97` after a big Claude update. If a future updater does overwrite the wrapper, the fallback still works (tested by `global-test.sh` #6): the shell hook (every new terminal) sees the wrapper is gone and wraps the new program again. In between, `claude` from an **already open** terminal runs unsandboxed. Check with `ai-sandbox-admin list`.
- **`exec-newest = GLOB`** handles that: at every start the launcher runs the **highest version** among the *executable files* matching GLOB, compared with `sort -V` (so `1.10` > `1.9`; names, not file times). `.ai-real-<tool>` stays a **symlink**; the shell hook (a new terminal) re-points it to that newest version, so running `.ai-real-<tool>` directly and undo use the newest too. If your `tools.conf` predates this, add `exec-newest = ~/.local/share/claude/versions/*` under `[claude]`.
- **Files owned by a Debian package** (e.g. Cursor in `/usr/share/cursor`) are moved with `dpkg-divert --rename`, not `mv`. Tested with a real apt repo: `apt upgrade` and `apt install --reinstall` install the new version to `.ai-real-<tool>`, the wrapper stays byte-identical and `dpkg -V` stays clean. `remove` and undo remove the diversion again.
  - **`apt remove` of a wrapped package** deletes the real program but not our wrapper (dpkg doesn't know it). The wrapper is then an orphan: running it says *"its Debian package was probably removed; clean up with: ai-sandbox-admin remove <tool>"*, and a new terminal warns the same. Run that command.
- **npm tools in your home:** `add` gives read-only access to the whole package folder (`…/node_modules/<pkg>`), not only its `bin/`.
- **Known secrets are never exposed**, whatever `tools.conf` says. No project, `rw` or `ro` may be, contain or sit inside one of them. Symlinks are resolved first. The built-in list covers:
  - keys and credentials: `~/.ssh`, `~/.gnupg`, `~/.password-store`, `~/.pki`, `~/.netrc`, `~/.git-credentials`, `~/.local/share/keyrings`, 1Password (`~/.config/op`), Bitwarden;
  - cloud: `~/.aws`, `~/.azure`, `~/.config/gcloud`, `~/.oci`, `~/.kube`, `~/.docker`, doctl, hcloud, `~/.terraform.d`, `~/.vault-token`, rclone;
  - developer tokens: `~/.config/gh`, hub, glab, `~/.config/github-copilot`, `~/.npmrc`, `~/.yarnrc.yml`, `~/.pypirc`, cargo and gem credentials;
  - browsers and mail: `~/.mozilla`, `~/.thunderbird`, Chrome, Chromium, Brave, Edge, Vivaldi, Opera — and **all of `~/snap` and `~/.var/app`** (snap and Flatpak apps, which keep their browser profiles there).
- **The list is a data file: `secrets.list`**, installed next to `lib.sh` (root install: `/usr/local/lib/ai-sandbox/secrets.list`, root-owned `644`, so `cat` it, and change it only with `sudo`). One `deny PATH` per line. A reinstall replaces it, so put your own changes in a **`secrets.conf`**, which no reinstall ever touches. Both are created for you, with comments and no rules:
  - **`/etc/ai-sandbox/secrets.conf`**: the admin's rules, created by a root install (root-owned `644`). Takes `deny ~/.config/mytool` and `allow ~/.pki` (un-hide a built-in entry), one per line. It is read last, so it has the final word.
  - **`~/.config/ai-sandbox/secrets.conf`**: your own rules, created on first use (mode `600`, never visible inside the sandbox). In a **root install it takes only `deny`**: it is your file, so a rule there may add secrets but never remove one (an `allow` line stops every tool from starting, with a message). In a user install it takes `deny` and `allow`.
- **It fails closed.** No tool starts if `secrets.list` is missing, has no `deny` line, has a line it doesn't understand, or isn't a full path, or if it or any folder above it is writable by group/others (a sticky root folder like `/tmp` is fine). In a root install it must also be owned by root. The same goes for `/etc/ai-sandbox/secrets.conf` if it exists: it must be root-owned and not group/world-writable, otherwise nothing starts (before, it was only ignored with a warning). A missing or tampered list never means "no secrets". `ai-sandbox-admin add` uses the same list to mark paths as BLOCKED.
- **The list is not complete.** It names known locations. A tool that stores its token somewhere else is not protected, so keep `rw`/`ro` narrow.
- **AI tool data is per tool by default, and shared only where you say so.** A tool sees only the paths in its own section (and those of the tools in its `runs =`). If its `rw`, `rw-file`, `ro` or fixed `project` is, contains or sits inside a path another tool lists, that is allowed, and `add`/`list` show a **hint** (`… is shared with [tool]: both tools see it`), so a shared login (e.g. `~/.copilot` for `[code]` and `[copilot]`) is always a visible choice. Symlinks are resolved first. A `cwd` project inside another tool's data is not refused either. Editor data such as `~/.config/Code` is not on the secrets list: give the editor its own entry (`[code]` with `rw = ~/.config/Code`), and any other tool that lists it shows up with a hint. **Nothing guards `~/.config/Code` against a tool you give it to**, and it can hold tokens (VS Code started with `--password-store=basic` keeps them there in an easily decrypted file).
- **The list protects you only in a root install.** In a user install `secrets.list` is in `~/.local/lib/ai-sandbox`, owned by you, and so is the launcher that reads it, so any program running as you can edit either one (tested: removing `~/.ssh` made the key readable).

## What every tool gets

| | |
|---|---|
| Read-only | `/usr` (plus `/bin`, `/sbin`, `/lib`, `/lib64` symlinks), `/etc`, `~/.gitconfig`, `~/.config/git`, DNS dirs in `/run` |
| Read-write | the project dir (and the tool's `rw` / `rw-file` entries) |
| Fresh / private | `/proc`, `/dev`, `/dev/shm`, `/tmp`; **`$HOME` is an empty tmpfs** |
| Namespaces | everything unshared (the network too, unless `net = host`); `--die-with-parent` (except a GUI app's CLI, below), `--cap-drop ALL`, `no_new_privs` (sudo/setuid don't work) |
| Environment | cleared, then only `HOME USER LOGNAME PATH SHELL TERM COLORTERM LANG LANGUAGE LC_ALL EDITOR VISUAL` (+ `env-set` / `env-pass`) |
| Session | `--new-session` (blocks TIOCSTI) unless `AI_NEW_SESSION=0` |

The launcher refuses to use `/`, `/home`, `/usr`, `/etc`, `/tmp` or `$HOME` as the project dir. When started from a subfolder of the project, the tool starts in that subfolder.

**`gui` tools also get:**
- The Wayland socket and `/dev/dri` (GPU), plus read-only `/sys`.
- Their own runtime dir and `/tmp` for each run, under `$XDG_RUNTIME_DIR/ai-sandbox/.run-<tool>.*/`, deleted by a later launch once that run has ended.
- **No X11**, **no keyring**, and **no D-Bus** except the filtered bus of a `sync` item (see [Desktop settings](#desktop-settings-share--sync)).
- **The app's own CLI works** (`cursor .`, `cursor file.py`, `cursor --version`, `cursor --install-extension …`). `/usr/bin/cursor` is a script that runs the wrapped binary with `ELECTRON_RUN_AS_NODE=1` and `cli.js`. The launcher keeps that variable (and skips `args`, which are Electron flags). Then:
  - The window that `cli.js` opens keeps running after `cli.js` exits, in the same sandbox. That sandbox ends when its last process ends.
  - The terminal gets `cli.js`'s output and exit code right away. `$(cursor --version)` and `cursor . | cat` return too.
  - A second `cursor file` starts its own sandbox; it does not reach the running window.
  - Windows opened this way don't get `args`. Electron picks Wayland by itself, and with no keyring inside it stores secrets the basic way.

**Never visible:** `~/.ssh`, `~/.gnupg`, `~/.aws`, browser profiles, shell history, other tools' tokens, `SSH_AUTH_SOCK`, and **the sandbox config**. So `git push` and `ssh` must be done outside the sandbox.

### Desktop settings: share / sync

A tool's home is empty, so by default it doesn't see your theme, fonts or icons. You decide, item by item, what it gets:

| In `tools.conf` | The tool gets | It follows your changes? |
|---|---|---|
| item not listed | nothing | — |
| `share = ITEM …` | the item's files (read-only) and env vars | no: it sees the settings it started with |
| `sync = ITEM …` | the same, plus the item's live channel | yes, at once (gui tools; a cli tool gets the `share` part) |

```ini
share = dconf fonts icons     # global: every tool …
sync = theme

[claude]
share =                       # … except claude: nothing shared
sync =

[cursor]
share = fonts                 # cursor: only fonts, and the theme live
```

A tool's own `share` / `sync` line replaces the global one (like every key); `share =` alone = none. If an item is in both, `sync` wins. A new `tools.conf` starts with `share = dconf fonts icons` and `sync = theme`; an older one shares nothing until you add them.

**The items** are data, not code: `shareable` and `share-<item>` in `paths.conf`. Each item is a list of parts:

| Part | Meaning |
|---|---|
| `ro:PATH` | a read-only file or folder; skipped if missing. It joins the tool's `ro`, so the secret checks still refuse anything in your secrets list |
| `env:NAME` | copied in when set |
| `bus:RULE` | an `xdg-dbus-proxy` rule; used only by `sync` |

| Item | `share` | `sync` adds |
|---|---|---|
| `theme` | GTK 3/4 `settings.ini` and `gtk.css`, `GTK_THEME` | the desktop portal's read-only Settings (dark/light, accent, fonts) and its `SettingChanged` signal: Electron and GTK4 apps switch as soon as you run `gsettings set org.gnome.desktop.interface color-scheme prefer-dark` |
| `dconf` | `~/.config/dconf`: **all** your gsettings, read-only (GTK3 apps read their theme there) | — |
| `fonts` | `~/.config/fontconfig`, `~/.local/share/fonts`, `~/.fonts` | — |
| `icons` | `~/.local/share/icons`, `~/.icons`, `XCURSOR_THEME`, `XCURSOR_SIZE` | — |
| `notify` | — (`sync` only) | desktop notifications: the app can show pop-ups |

Add your own item by naming it in `shareable` and giving it a `share-<name>` line.

**How sync works.** A gui tool with synced bus parts gets a filtered copy of your session bus, made by `xdg-dbus-proxy` (the way Flatpak does it). Only the `bus:` rules of its synced items get through; everything else on the bus is unreachable: the keyring, the file chooser, screen cast, other apps. Its socket is `$XDG_RUNTIME_DIR/bus` inside (`inside-bus` in `paths.conf`), and the proxy ends with the sandbox's last process. If `xdg-dbus-proxy` is missing or fails, the tool warns and starts anyway with the `share` part only, never with an open bus.

In VS Code-based editors, the theme follows the system only with `window.autoDetectColorScheme` on.

---

## Network

| `net =` | Internet | Your localhost | Needs |
|---|---|---|---|
| `private` | yes | only `host-ports` | `passt` |
| `host` | yes | **everything** | — |
| `none` | no | no | — |

**Why not `host`:** many local services ask for no password: adb, dev databases, Redis. With `net = host` a tool can use them all. Through an adb server it can control a connected phone, with no `adb` program and no keys inside.

With `net = private`:
- Each run has its own localhost and abstract sockets. The host's other addresses (Docker bridges, `fe80::…`) are unreachable too. Addresses that appear after the start (a new Docker network) are not.
- `host-ports` lets a tool use a TCP port of your localhost. `open-ports` lets you open a TCP port of the tool on `127.0.0.1`. If that port is already in use, it is skipped with a warning.
- A localhost DNS resolver (`127.0.0.53`) is replaced inside by the real servers behind it.
- **Still reachable: the internet and your LAN** (router, NAS, a phone with Wi-Fi adb).
- If anything fails, the tool doesn't start.

`pasta` starts a small holder process in a new network namespace, and `bwrap` is started inside that namespace. The tool has no capabilities, so it can't change it. Holder and pasta end with the sandbox.

---

## Microphone and speaker

```ini
[claude]
mic = ask        # no | ask | yes
speaker = yes    # no | ask | yes
```

Not set anywhere = `no` (`audio-unset` in `paths.conf`). Both can be global lines. Or use `ai-sandbox-admin update <tool>` → microphone / speaker. It applies from the next start.

- **`ask`** opens a dialog when the tool *starts* to record or play:
  - **Allow**: until this run of the tool closes.
  - **Only now**: this recording or playback only.
  - **Deny** (the default button; also no answer in 60 s): refused, and it can't ask again for 30 s.
- **`yes`**: no dialog. Every recording that starts without one shows a desktop notification, "claude is using your microphone". It replaces the previous one from the same tool instead of adding another to the notification list; a different tool or a different kind of notice gets its own.
- **Log:** `~/.local/state/aiaudio.log`. UPPERCASE entries came from you.

**How it works.** The tool never sees your sound server. Giving it the PipeWire/PulseAudio socket would allow both microphone and speaker, recording what your other programs play, loading modules, and changing other programs' sound. Instead, `aiaudio` runs outside, gives the tool its own socket (`PULSE_SERVER`), reads every request, and forwards only what is allowed:
- **Only the default microphone and default speaker.** Choose them in your desktop settings; a device chosen inside the tool is ignored.
- **Never a monitor** (what other programs play), whichever way it is asked for.
- **Only its own streams** can be changed or listed. No modules, no system volume, no default device.
- No shared memory, no file descriptors. A request it can't parse closes the connection.

Programs that use PulseAudio or ALSA work (Electron, Firefox, `ffmpeg`, `arecord`, `paplay`). Programs that speak only native PipeWire (`pw-cat`) or JACK don't. A tool in another tool's `runs =` uses that tool's `mic` / `speaker`.

Once you allowed a recording, it isn't checked again until it stops. To take an "Allow" back, close the tool.

---

## Exec supervisor (aisup)

It's turned on per tool with `aisup = yes`, or for one run with `AISUP=1`. If it's required but not built, the tool **refuses to start**.

```
ai-sandbox ─► aisup (outside the sandbox, supervisor)
               └─ fork ─► no_new_privs + seccomp filter ─► exec bwrap ─► tool ─► children
                              execve/execveat ── paused ──► rules
                                                            allow → runs
                                                            deny  → EPERM
                                                            ask   → zenity dialog (60 s → deny)
```

- **Rules for a run.** The launcher puts `allow <bwrap> *`, `allow <tool's exec>*` and the tool's `exec-allow` lines first, then appends `~/.config/ai-sandbox/policy.conf`, or the tool's own `policy = FILE` in its place.
- **Matching.** Each line is `allow|deny|ask <glob>`, matched against `"/abs/path arg1 arg2 …"`. The first match wins, and `default <action>` applies at the end. `*` also matches `/`.
- **Default `policy.conf`:**
  - Allows `/proc/self/exe` (Electron helpers) and normal system programs.
  - Denies `sudo`, `su` and `pkexec`.
  - Asks for network tools, `rm -r…`, `git push`, `npm publish`, `python3 -c` and `perl -e`.
  - `default ask`.
- **Missing programs.** An exec of a path that doesn't exist fails with `ENOENT`, without a prompt or log entry.
- **Log.** Decisions go to `~/.local/state/aisup.log` (or `$AISUP_LOG`). Lowercase entries came from the policy; UPPERCASE entries came from you.
- **TIOCSTI.** It's blocked by the filter, so `AISUP=1 AI_NEW_SESSION=0` is safe.
- **Fails closed.** If aisup dies, the sandbox gets SIGKILL and pending execs fail with `ENOSYS`.
- **TOCTOU.** The notification ID is checked with `SECCOMP_IOCTL_NOTIF_ID_VALID` after the arguments are read and again after a dialog.
- **One dialog at a time.**

---

## Limits

- **Root install vs user install:**
  - A root install makes the *programs* tamper-proof.
  - Your *config* is in your home either way. It's safe from the AI (invisible inside the sandbox), but not from other programs running as you outside it.
  - A user install makes the programs just as editable as the config — including `secrets.list`.
- **Bypass is still possible on purpose.** Running `.ai-real-<tool>` directly is not sandboxed, and a tool that bundles its own copy elsewhere (e.g. an IDE extension shipping its own `claude`) needs its own entry.
- **Exec rules are a guard rail.**
  - `python3 -c …` is one exec, so only the interpreter is checked.
  - Another thread can rewrite the path after aisup reads it (the TOCTOU race).
  - The hard wall is the bwrap mounts.
- **Where a tool connects on the internet is not filtered**, even with `net = private`. This is the biggest open hole: a tool sees only its project, but can send that project anywhere. See [Not implemented yet](#not-implemented-yet).
- **Not covered:**
  - Sandboxing Flatpak and Snap apps themselves.
  - Launchers whose `Exec=` starts with `env …`.
- **Tested in VMs, not on many machines.**
  - **CLI tools:** `../vm-test/` runs the whole suite on a fresh Debian 12 VM with the real Claude Code and Codex CLI (install, real updates, real `apt upgrade`, undo). All checks pass; the open network and the config weaknesses above are reported as warnings.
  - **Real Cursor, Wayland:** a second VM (`vagrant up gui`) runs the real Cursor from its official apt repo on sway. Tested: start from the menu and from `cursor .`; every Cursor process is sandboxed; it can't see `~/.ssh` and friends; Chromium's own sandbox still works inside (no `--no-sandbox`); `apt --reinstall` and an upgrade keep the wrapper; `remove` undoes it.
  - **Cursor, not tested:** logging in, the integrated terminal and Cursor's own agent sandbox. Its agent sandbox is the `cursorsandbox` helper; it wants AppArmor and capabilities, which nothing inside bwrap has, so expect it to be unavailable. bwrap is the wall either way. All three need a real account and clicks; `../vm-test/README.md` has the manual steps.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `claude` still unsandboxed | Run `ai-sandbox-admin list` and answer `y`. `head -2 ~/.local/bin/claude` must show `# ai-sandbox wrapper`. |
| `… must belong to you and not be group/world-writable` | `chmod 600 ~/.config/ai-sandbox/*.conf` |
| `… would be writable inside and contains …` | A `rw`/`project` path covers the sandbox's own files. Use a narrower path. |
| `refusing to expose '…'` | `cd` into a project folder first, or set `AI_PROJECT=`. |
| `run this as your normal user` | `add`, `remove` and `list` manage *your* config. Leave the root shell first. |
| `root already installed it system-wide` | No user install is needed. Just run `ai-sandbox-admin list`. |
| `net = private needs 'pasta'` | `apt install passt`. |
| `sync = … only shares, it won't follow changes` | `apt install xdg-dbus-proxy`; or it was started without a desktop session bus (`DBUS_SESSION_BUS_ADDRESS` unset). The shared files still work. |
| An app doesn't follow dark/light | Add `sync = theme` (and `share = dconf` for GTK3 apps) to the tool or the global lines; in VS Code-based editors also turn on `window.autoDetectColorScheme`. |
| `no DNS server it could reach` | Your resolver runs on localhost and its upstream wasn't found. Set `net-dns` in `paths.conf` to an IP. |
| A login page can't return to the tool, or a dev server doesn't open | Add its port to `open-ports`, or paste the login code into the tool. |
| `aiaudio is not installed: no microphone, no sound` | `apt install gcc`, then run `bash install.sh` again. |
| No sound, and no dialog | `mic` / `speaker` is `no` or not set, or you denied it less than 30 s ago. See `~/.local/state/aiaudio.log`. |
| `aisup is not installed` | `apt install libseccomp-dev gcc`, then run `bash install.sh` again. |
| Cursor: *SUID sandbox helper … not configured* | Not needed on Debian 12: Chromium's sandbox works inside bwrap (tested). If your kernel blocks it anyway, add `--no-sandbox` to `args` in `[cursor]` and run `ai-sandbox-admin list`; bwrap is still the wall. |
| `cursor .` opens `cli.js` as a file | Your installed `ai-sandbox` is older than the Electron CLI fix. Re-run the install. |
| Cursor shows no window | `AI_DEBUG=1 ai-sandbox cursor` in a terminal and read the errors. |
| Claude: config not saved | Replace `rw-file = ~/.claude.json` with `env-set = CLAUDE_CONFIG_DIR=~/.claude`. |
| Copilot asks to log in every time | There's no keyring inside. Export `GH_TOKEN` before starting it. |
| Too many aisup prompts | Read `~/.local/state/aisup.log` and add `allow` lines above `default ask` in your `policy.conf`. |
| CLI doesn't redraw on resize | Use `AISUP=1 AI_NEW_SESSION=0`. |
| `make`: `missing separator` | `Makefile` recipe lines must start with a TAB. |

## Log and undo

Every change on disk is logged by `ai-sandbox-admin` (install, add, remove, list, uninstall, the shell hook's re-wraps) and by `ai-sandbox` (folders and files it creates for a tool). Anything overwritten or deleted is copied to `backups/` first.

| Who | Log | Backups |
|---|---|---|
| root | `/var/lib/ai-sandbox/actions.log` | `/var/lib/ai-sandbox/backups/` |
| you | `~/.local/state/ai-sandbox/actions.log` | `~/.local/state/ai-sandbox/backups/` |

A command that changes nothing writes nothing. Changes made with `sudo` (e.g. wrapping Cursor) are in *your* log, marked `sudo`, and their undo uses sudo too.

```sh
ai-sandbox-undo                 # runs that can still be undone, newest first, with their changes
ai-sandbox-undo last            # undo the newest run (asks first; -y = don't ask, -n = dry run)
ai-sandbox-undo <RUN-ID>        # undo one run
```
Everything at once, log included: `ai-sandbox-admin uninstall --purge` (see [Uninstall](#uninstall)).

- **It can stop anywhere.** Every change is logged *before* it is made, so a Ctrl-C, a crash, a power cut or a failing command never leaves a change the log doesn't know about. Undo recognises logged changes that never happened and skips them quietly. An undo that stopped half-way continues where it left off when you run it again. `../vm-test` (test 98) kills install, list, uninstall and undo with SIGKILL at **every single step**, for a user install, a root install, and a `dpkg-divert` of a package file. Each time, undoing every run and purging gives back the home and the system **byte for byte** as before, except for the tool data and newer versions listed under *What stays* below.
- **Which undo to run.** The very first thing `install` does is put the undo tool next to the log, so even an install that stopped at its first step can be undone with `~/.local/state/ai-sandbox/ai-sandbox-undo last` (root: `/var/lib/ai-sandbox/ai-sandbox-undo last`).
- **Shell rc files** (`~/.bashrc`, `~/.zshrc`, `/etc/bash.bashrc`, `/etc/zsh/zshrc`): undo removes exactly the 2 lines the install added. Your own later edits stay. A leftover hook line is harmless anyway: it only runs if its script exists.

- **Safe by default.** Before reversing a change, it checks that the thing still looks the way the log says. The check compares content (a sha256 hash), not mtime: rewriting the same content does not count as a change. If you or an update changed it since (e.g. you edited `tools.conf` by hand), that step is skipped and reported. `-f` forces it, after saving the current version to `backups/forced-*`.
- **Non-empty folders are never deleted**, even with `-f` (e.g. `~/.claude` once the tool has saved data in it).
- **Undoing the install or an uninstall** removes or restores `ai-sandbox-undo` itself. For that case, use the copy next to the log, which always stays: `~/.local/state/ai-sandbox/ai-sandbox-undo` (root: `/var/lib/ai-sandbox/ai-sandbox-undo`).
- **Re-wraps after an update** are logged as notes, not as changes: undoing the install leaves the *newest* version of the tool in place. The obsolete old version is dropped, not backed up.
- **Backups** hold every file the setup overwrote or deleted. `uninstall --purge` deletes them with the log.

## Uninstall

```sh
ai-sandbox-admin remove --all        # each user: put the real programs back (config kept)
ai-sandbox-admin uninstall           # remove the programs, wrappers and hooks; keeps the log
ai-sandbox-admin uninstall --purge   # … and every trace: back to before the install
su -; ai-sandbox-admin uninstall [--purge]   # root install (each user first: remove --all)
```

The tools' own data (`~/.claude`, `~/.config/Cursor`, …) is never touched.

**Two ways out:**
- **`uninstall`** removes the programs, the wrappers and the hooks, and asks about your config. It keeps the log, so `~/.local/state/ai-sandbox/ai-sandbox-undo last` can still bring it all back.
- **`uninstall --purge`** asks once, uninstalls, then undoes **every** logged change (wrappers → real programs, rc-file hooks, `~/.local/bin` + `~/.local/lib/ai-sandbox`, your config, the folders it made), and finally deletes the log, the backups, the undo copy, `errors.log`, `~/.local/state/aisup.log` and every **empty** folder the sandbox created. That's the one to use after a trial. First **close every sandboxed tool**.

What stays after `--purge`, on purpose:
- the data a tool saved while it ran (`~/.claude/…`), exactly as if it had run without the sandbox;
- a newer tool version an updater installed meanwhile;
- anything **you changed after** the sandbox made it (typically `tools.conf` edited by hand): that step is skipped and reported, and then **nothing is purged**, so nothing is lost. Look, then force those steps and finish the purge with the copy next to the log:

```sh
~/.local/state/ai-sandbox/ai-sandbox-undo            # what is left, and why
~/.local/state/ai-sandbox/ai-sandbox-undo -f _purge  # force them (current versions saved first), then purge
```

**Root install** (`/usr/local`): every user first runs `ai-sandbox-admin remove --all` (their wrappers, and `dpkg-divert`s made with sudo, are in *their* log). Then as root `ai-sandbox-admin uninstall --purge`. `/etc/ai-sandbox/secrets.conf` is kept once you edited it: `rm -r /etc/ai-sandbox` by hand.

**Check that nothing is left.** Each command should print nothing:

```sh
ls -d ~/.config/ai-sandbox ~/.local/lib/ai-sandbox ~/.local/state/ai-sandbox \
      ~/.local/state/aisup.log ~/.local/state/aiaudio.log ~/.local/bin/ai-sandbox* "$XDG_RUNTIME_DIR/ai-sandbox" \
      /usr/local/lib/ai-sandbox /usr/local/bin/ai-sandbox* /var/lib/ai-sandbox /etc/ai-sandbox 2>/dev/null
grep -n 'ai-sandbox' ~/.bashrc ~/.zshrc /etc/bash.bashrc /etc/zsh/zshrc 2>/dev/null   # hook lines
find ~/.local/bin ~/.local/share /usr/local /usr/share /opt -maxdepth 3 -name '.ai-real-*' 2>/dev/null   # moved programs
grep -rlI 'ai-sandbox wrapper' ~/.local/bin /usr/local/bin /usr/share /opt 2>/dev/null   # wrappers left
dpkg-divert --list 2>/dev/null | grep ai-real                                            # package diversions
```

If something still shows up:

| Left over | Why | Remove with |
|---|---|---|
| `$XDG_RUNTIME_DIR/ai-sandbox/` | runtime folder (sockets, private `/tmp`); it's in RAM and goes away at logout/reboot | `rm -rf "$XDG_RUNTIME_DIR/ai-sandbox"` |
| `~/.config/ai-sandbox/` | skipped because you edited it, and not forced | `rm -r ~/.config/ai-sandbox` |
| a wrapper and its `.ai-real-<x>` | an update replaced something in a way undo couldn't verify | `mv <dir>/.ai-real-<x> <dir>/<x>` (it overwrites the wrapper) |
| a `dpkg-divert` | root-owned program wrapped with sudo | `sudo rm <path> && sudo dpkg-divert --local --rename --divert <dir>/.ai-real-<x> --remove <path>` |
| `/etc/ai-sandbox/secrets.conf` | kept by uninstall because you edited it | `sudo rm -r /etc/ai-sandbox` |

**Never removed, on purpose:** the tools' own data, such as `~/.claude`, `~/.claude.json`, `~/.copilot`, `~/.config/Code`, `~/.vscode`, `~/.config/Cursor` and `~/.cursor`. The tools use these without the sandbox too, and they hold your logins, history and settings. Undo only removes such a folder if the sandbox created it and it is still empty. Delete them yourself only if you want to remove **the tools'** data as well (that logs you out of them).

## Not implemented yet

- **Network allowlist:** a proxy that only allows each tool's API domains, on top of `net = private`. It should also block your LAN. Until then, treat every sandboxed tool as able to upload its project.
