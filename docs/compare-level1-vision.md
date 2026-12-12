# Level 1: global vision — isolation options compared

Three ways to keep an AI tool (CLI or desktop app) away from the rest of your
machine:

| Option | One-line idea |
|---|---|
| **ai-sandbox** (this repo) | Wrap each tool's installed binary in a bubblewrap sandbox. No image, no daemon. |
| **Docker** | Run the tool from a container image through a root daemon. |
| **User groups / privileges** | Run the tool as a separate Linux user, using file permissions and groups. No containers. |

## Short verdict

- **Best for a single Debian workstation with host-installed CLIs and desktop
  apps:** ai-sandbox.
- **Best for images, reproducible environments, CI, teams, and non-Linux
  hosts:** Docker (rootless Podman is the safer variant on Linux).
- **Best for simplicity and zero extra software:** a separate user account. It
  is the weakest isolation of the three.

Docker is not the universal winner. On this machine, Docker would be the right
choice only if you need images, and then you should harden it (see level 3).

## What each option is best at

- **ai-sandbox:** least privilege per tool, no root daemon, mounts only what
  the config lists, filtered D-Bus, a microphone consent gate, an exec policy,
  and an undo log.
- **Docker:** reproducible environments, easy sharing of a full environment,
  mature tooling, and the same behaviour on every machine that runs it.
- **User groups:** nothing new to install or learn, and standard Unix
  permissions.

## What each option is weakest at

- **ai-sandbox:** internet egress is not filtered. Tools run from host binaries,
  so you must maintain them. Security rests on a small, self-written codebase
  that has not been audited by a third party.
- **Docker:** the daemon runs as root, and the `docker` group is root-equivalent.
  Default networking reaches the LAN. GUI and audio sharing are manual and easy
  to get wrong.
- **User groups:** the same user still owns your home unless you separate it.
  No network isolation. No GUI isolation. Any process of that user can read the
  user's files.

## Which to trust

Trust the option whose isolation boundary matches your threat. Docker is the
right answer when the tool must run from an image; it is the wrong answer when
the main concern is a root daemon on a personal machine. ai-sandbox is the right
answer for host-installed tools and desktop apps, but its claims are only as
strong as its tests (`ai-sandbox-admin check`, `make test`) and the code review
behind them.

Details, usage, and the full comparison are in:
- `compare-level2-usage.md`
- `compare-level3-full.md`
