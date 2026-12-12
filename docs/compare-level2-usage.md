# Level 2: usage — how to run each option

This level shows how each option is used day to day. For the reasons behind
each step, see `compare-level3-full.md`.

## 1. ai-sandbox (this repo)

Install and check:

```sh
bash install.sh                      # user install, or: su - then bash install.sh
ai-sandbox-admin check               # tests that the walls hold; run from an empty project folder
```

Wrap a tool and see what it may see:

```sh
ai-sandbox-admin add <ai-tool>          # answer the prompts (project, folders, net, mic)
ai-sandbox-admin list                # what each tool can see
cd ~/some-project && <ai-tool>          # the wrapper starts it sandboxed
```

Change or undo:

```sh
ai-sandbox-admin update <ai-tool>       # edit the tool's config from a menu
ai-sandbox-admin remove <ai-tool>       # put the real binary back; data kept
ai-sandbox-undo -n last              # preview an undo of the last change
```

Config lives in `~/.config/ai-sandbox/tools.d/<tool>.conf`. Example:

```
wrapped  = ~/.local/bin/ai-tool
exec     = ~/.local/bin/.ai-real-ai-tool
type     = cli
project  = cwd
rw       = ~/.ai-tool
env-pass = AI_API_KEY
net      = private
mic      = no
speaker  = no
```

## 2. Docker

Install and run an image as a non-root user, with the project mounted:

```sh
docker run --rm -it \
  --user "$(id -u):$(id -g)" \
  --cap-drop ALL --security-opt no-new-privileges \
  --read-only --tmpfs /tmp --tmpfs "$HOME" \
  -v "$PWD:/work" -w /work \
  IMAGE@sha256:<digest> <command>
```

Notes:
- Pin the image by digest, not `:latest`.
- Add `--network none` for an offline tool. Otherwise the default bridge
  reaches the LAN; restrict that with firewall rules.
- For GUI apps, add the Wayland socket and `--device /dev/dri` only. Do not
  mount X11 or the raw session bus.
- Never mount `/var/run/docker.sock` or use `--privileged`.

## 3. User groups / privileges

Create a separate account for the tool and give it only the folders it needs:

```sh
sudo useradd -m -s /bin/bash aitool
sudo mkdir -p /srv/aiwork && sudo chown aitool:aitool /srv/aiwork
sudo -u aitool -H bash -c 'cd /srv/aiwork && <ai-tool>'
```

Limit your own home to that user:

```sh
chmod 700 ~                          # your home: no other user can read it
```

Share a folder without giving access to the rest of home:

```sh
sudo setfacl -m u:aitool:rwx /home/<user>/Project   # requires the acl package
```

The `docker` group on this machine (`docker:x:1001:root,<user>`) is a
privilege, not a convenience: membership is root-equivalent. Do not use it as
a sandbox.

## Which one for which job

| Job | Use |
|---|---|
| Host-installed CLI | ai-sandbox |
| Desktop app with theme and notifications | ai-sandbox |
| Tool that ships only as an image | Docker or Podman, pinned, non-root |
| Quick throwaway test | Separate user account, or a container with `--network none` |
