# Level 3: full comparison — ai-sandbox, Docker, user privileges

This is the complete reference. It states what each option protects, what it
does not, and where the evidence comes from. Where another option is better, it
says so.

## 1. Scope of each option

| | ai-sandbox | Docker (rootful) | Docker (rootless) / Podman | Separate user account |
|---|---|---|---|---|
| Unit of isolation | One tool per launch, built from the host's installed binary | One container per run, from an image | Same as Docker, without a root daemon | One Linux user with its own files |
| Kernel shared with host | Yes | Yes | Yes | Yes |
| Needs a root daemon | No | **Yes** (`dockerd`) | No | No |
| Needs root to install | Optional (root install is preferred, user install works) | Yes | No | Yes (to create the user) |
| Runs from | Host install | Image | Image | Host install |
| Config | `tools.d/<tool>.conf`, enforced on every launch path | `docker run` flags, set by you | Same | File permissions, ACLs |
| Enforced on all launches | Yes, the wrapper replaces the real command, and `.ai-real-<tool>` is the documented escape | No. Only if you always use your wrapper | No, same as Docker | Only if you always start the tool as that user |

## 2. Protection by area

### Filesystem

- **ai-sandbox:** home is empty (`--tmpfs $HOME`). Only `rw` / `ro` paths in the
  config exist inside. Secrets from `secrets.list` are refused even if a config
  lists them, with symlinks resolved first. The system is read-only.
- **Docker:** nothing from the host is visible unless mounted. The image's own
  files are visible. A `-v ~:/home` or docker socket mount removes the
  protection. Secret protection is only what you mount.
- **Rootless Docker / Podman:** as Docker, but file ownership maps to your user.
- **Separate user:** only what that user can read. Your home is safe only if
  its mode is `700` or it is not shared with the tool user. Same-user processes
  are not isolated.

### Privileges

- **ai-sandbox:** runs as you, `--cap-drop ALL`, `no_new_privs` (sudo and setuid
  stop working), optional `aisup` seccomp supervisor for `execve`.
- **Docker (rootful):** the daemon is root. Anyone in the `docker` group can
  start a container that mounts `/` and becomes root on the host. On this
  machine `docker:x:1001:root,<user>`, so `<user>` is root-equivalent through
  Docker.
- **Rootless Docker / Podman:** container root maps to your unprivileged user.
  Much smaller blast radius. Still uses user namespaces, which have had kernel
  bugs.
- **Separate user:** the tool's privileges are that user's. No capability
  reduction unless you add it yourself.

### Network

- **ai-sandbox:** `private` = internet yes, host localhost and LAN no (via
  pasta). `host` and `none` also exist. **Internet egress is not filtered.** This
  is the largest open gap.
- **Docker:** default bridge reaches the internet and the LAN. `--network none`
  is available. Localhost and LAN blocking needs firewall rules.
- **Podman:** rootless networking via pasta/slirp4netns. Same egress gap as
  Docker unless you add rules.
- **Separate user:** shares the host network with you. No isolation.

### GUI and desktop

- **ai-sandbox:** Wayland socket, GPU, read-only copies of theme/fonts/icons,
  live `sync` only through a filtered D-Bus proxy, notifications only if
  listed. No X11 sharing.
- **Docker:** Wayland socket and `/dev/dri` work, but they are manual. X11
  sharing gives keylogging and screen capture of other X apps. A raw D-Bus mount
  gives the keyring and desktop control. Easy to get wrong.
- **Separate user:** on X11, the user can connect to your display. On Wayland,
  access depends on the compositor. Not designed for isolation.

### Audio (mic and speaker)

- **ai-sandbox:** `mic` / `speaker` = `no` / `ask` / `yes`. `ask` shows a dialog,
  denies after 60 s, the denial lasts 30 s. Uses the `aiaudio` helper.
  Default in shipped config: `ask`. Unset: `no`.
- **Docker:** a mounted audio socket gives silent recording. No consent step.
- **Separate user:** if the user can reach your sound server, it can record.

### Execution control

- **ai-sandbox:** optional `aisup = yes` checks every `execve` against
  `policy.conf` (allow / deny / ask). Shipped defaults ask for `curl`, `wget`,
  `ssh`, `git push`, inline `python3 -c`, and system binaries.
- **Docker:** no equivalent. Docker's default seccomp profile filters syscalls,
  not program identity.
- **Separate user:** no equivalent.

### Secrets and tokens

- **ai-sandbox:** a built-in list of known token locations (ssh, gpg, aws, gcloud,
  browsers, keyrings, ...). Fails closed if the list is wrong. Not complete: a
  tool that stores its token elsewhere is not covered.
- **Docker:** you decide what to mount. Nothing is protected by default.
- **Separate user:** protected only by file permissions you set.

### Audit and undo

- **ai-sandbox:** every change is logged, backups kept, `ai-sandbox-undo` reverses
  a run, works after uninstall. Exec decisions logged to `aisup.log`.
- **Docker:** image and container history only. No undo of host changes.
- **Separate user:** whatever you log yourself.

## 3. Operations

| | ai-sandbox | Docker | Rootless Podman | Separate user |
|---|---|---|---|---|
| Updating the tool | Normal host package update | Rebuild or pull the image | Same as Docker | Normal host update, as that user |
| Reproducibility | Low: depends on host packages | High: image digest pins everything | High | Low |
| Team / CI sharing | Poor: each machine set up by hand | Good | Good | Poor |
| Cross-OS | Debian + Wayland only | Linux, macOS, Windows (via VM) | Linux | Linux |
| Dependencies | bubblewrap, passt, optional libseccomp, zenity | Docker Engine (root daemon) | Podman | None |
| Learning cost | Medium: config keys, merge rules | Medium: Docker concepts, images, flags | Medium | Low |
| Maturity | New, self-written, tested only by its own checks | Very mature | Mature | Mature (OS feature) |

## 4. Evidence and trust

- **ai-sandbox:** its config merge has 20 tests (`make test`, passing when
  checked). Its wall tests (`ai-sandbox-admin check`) were not run as part of
  this comparison. It has no third-party audit.
- **Docker:** large community, many audits over the years. The root daemon and
  the `docker` group are a known, accepted trade-off.
- **Rootless Podman:** smaller user base than Docker; relies on user namespaces.
- **Separate user:** relies on the kernel and standard Unix permissions. Very
  well understood, but it was never designed as a sandbox.

Trust follows the boundary you rely on. If the boundary is "a tool cannot see my
home", ai-sandbox and a separate user both give that, and ai-sandbox gives it
more reliably. If the boundary is "the root daemon is not exposed", rootless
Podman is the only option here that gives it.

## 5. Honest verdict per question

- **"Is Docker the best?"** No, not for a personal workstation that runs
  host-installed CLIs and desktop apps. Yes, for shared images, CI, and
  reproducibility, when run rootless.
- **"Is ai-sandbox the best?"** For this machine, yes for host tools and
  desktop apps. It has no image story, its code is not audited, and it does not
  filter the internet.
- **"Is a separate user the best?"** It is the simplest and has the least
  software, but the weakest isolation. Use it only for quick, low-risk tests.

## 6. What would change the verdict

- A need to ship an identical environment to other machines: Docker or Podman.
- A need to run images that you cannot install on the host: Docker or Podman.
- A need for internet egress control: neither option has it yet; add it to
  whichever you use.
- A need for an audited boundary: none of the three is audited here; get an
  outside review before trusting a boundary with secrets.

## 7. Known problems on this machine

- `<user>` is in the `docker` group. Treat that as root.
- `docker` is installed (`/usr/bin/docker`). `podman` is not.
- ai-sandbox has not had its wall checks run in this comparison.
