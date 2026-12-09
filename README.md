# ai-isolation-setup

##### [العربية](./README.ar.md)

Runs AI coding tools (CLIs and desktop apps) inside a [bubblewrap](https://github.com/containers/bubblewrap) sandbox on Debian with Wayland. Each tool's original program is replaced by a small wrapper, so every caller (shell, menu launcher, IDE, script) starts the tool sandboxed.

## What a tool sees

- An **empty home**. Only the folders and files you pick are visible, and only as you choose (`rw`, `ro`, `rw-file`).
- Its **project folder**, the one place it may write.
- **Never visible:** the built-in secrets list (ssh, gpg, browser profiles, keyrings, …), your shell history and the sandbox's own config.
- **Network:** `net = private` (internet, not your localhost), `host` or `none`.
- **Microphone and speaker** only through a guard that asks you first.
- Optionally **`aisup`**: asks before an unknown program runs.

## Requirements

```sh
apt install bubblewrap                    # required
apt install passt                         # net = private
apt install xdg-dbus-proxy                # sync = (live desktop settings)
apt install libseccomp-dev gcc zenity libnotify-bin   # optional: aisup, audio, dialogs
```

## Install

Preferred, as root (the programs become root-owned):

```sh
su -
cd /path/to/ai-isolation
bash install.sh
exit
ai-sandbox-admin list      # as each user: creates ~/.config/ai-sandbox and wraps tools
```

As your normal user (no root needed): `bash install.sh`. It installs under `~/.local` and adds a hook to your shell rc files. A root install takes precedence.

Open a new terminal, then check the walls from a throwaway project folder:

```sh
ai-sandbox-admin check
```

## Source layout

```
bin/      ai-sandbox.sh, ai-sandbox-admin.sh, undo.sh   (the programs)
lib/      lib.sh (loader) + core, paths, conf, secrets, actlog (shared code)
share/    check.sh, shell-hook.sh, completion.zsh       (installed next to lib)
config/   paths.conf, tools.conf, policy.conf, secrets.list (defaults and names)
src/      aisup.c, aiaudio.c                             (seccomp and audio helpers)
docs/     diagram.html
```

`stage.sh` copies those into one flat `build/` folder, the layout that is installed. `make` does that and builds the two helpers into `build/`. `install.sh` and `uninstall.sh` run `stage.sh` first.

## Daily use

| Command | What it does |
|---|---|
| `ai-sandbox-admin add [name]` | Find a program, choose the files it may see, and wrap it. |
| `ai-sandbox-admin list` | Status of every tool, and what it may see. |
| `ai-sandbox-admin update [tool]` | Change a tool from a menu, or `update secrets`. |
| `ai-sandbox-admin remove <tool>` | Put the real program back. Its data is kept. `remove --all` does this for every tool. |
| `ai-sandbox-admin check` | Test the walls. |
| `ai-sandbox-admin uninstall [--purge]` | Remove the programs; `--purge` also undoes every logged change. |
| `ai-sandbox-undo [last\|RUN]` | Reverse logged changes (`-n` dry run, `-f` force, `-y` no prompts). |
| `ai-sandbox <tool> [args]` | Start a tool sandboxed by hand. |

## Configuration

All config is in `~/.config/ai-sandbox/` (private, never visible inside):

- `tools.conf`: global defaults for every tool. Its header lists the keys.
- `tools.d/<tool>.conf`: one file per tool, plain `key = value` lines.
- `policy.conf`: exec rules for aisup. `secrets.conf`: your own secret paths.

`tools.d/<tool>.conf` for a wrapped CLI:

```
wrapped = ~/.local/bin/ai-tool       # the original path, now the wrapper
exec    = ~/.local/bin/.ai-real-ai-tool
type    = cli
project = cwd
rw      = ~/.ai-tool                 # its data folder
rw-file = ~/.ai-tool.json
env-pass = AI_API_KEY                # copied in from your environment
```

`runs = OTHER` makes a tool start another one inside its own sandbox. The other tool's files, env and ports are added to the first tool's. Values both tools have are kept once, and the first tool's own lines win.

`paths.conf` (in the library folder) holds every name and folder the scripts use. A missing or bad line stops every program.

## Limits

- **Network is not filtered** by `net = private`. A tool can still send its project anywhere on the internet. This is the largest open gap; see below.
- **Exec rules are a guard rail.** `python3 -c …` is one exec, so only the interpreter is checked. The hard wall is the bwrap mounts.
- **Bypass is possible on purpose.** Running `.ai-real-<tool>` directly is not sandboxed. A tool that ships its own copy elsewhere needs its own entry.
- **Not covered:** Flatpak and Snap apps, and launchers whose `Exec=` starts with `env …`.
- **Tested** in Debian 12 VMs with real CLIs and a real Wayland desktop app. Logging in and the app's own agent sandbox were not tested.

## Not implemented yet

- **Network allowlist:** a proxy that allows only each tool's API domains, and blocks your LAN. Until then, treat every sandboxed tool as able to upload its project.

## Uninstall

```sh
ai-sandbox-admin uninstall          # programs and hooks; asks about your config
ai-sandbox-admin uninstall --purge  # also undoes every logged change
```

Your tools' own data (their folders in your home) is never removed. The undo tool keeps a copy in `~/.local/state/ai-sandbox/`, so `ai-sandbox-undo last` still works after an uninstall.
