# shell-hook.sh — re-wrap tools that an update replaced; in zsh also load
# TAB completion for the three programs.
#
# Sourced from /etc/zsh/zshrc + /etc/bash.bashrc (root install) or from
# ~/.zshrc + ~/.bashrc (user install).
#
# Every sandboxed tool is a wrapper at its ORIGINAL path; the real program
# sits next to it as <prefix><tool>. If an update (e.g. `ai-tool update`)
# put a new real program over the wrapper, this moves it aside and wraps it
# again. It is silent unless it had to fix something, and it never asks for
# sudo (for root-owned folders it only warns: run `<admin> list`).

ADMIN=""        # written by install: the installed admin program (full path)
COMPLETION=""   # written by install: completion.zsh in the lib folder
if [ "$(id -u)" != 0 ] && [ -x "$ADMIN" ]; then
  "$ADMIN" verify -q
fi
if [ -n "${ZSH_VERSION:-}" ] && [ -r "$COMPLETION" ]; then . "$COMPLETION"; fi
unset ADMIN COMPLETION
