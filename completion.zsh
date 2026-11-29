# completion.zsh — zsh TAB completion for the launcher, the admin and undo.
# Sourced by shell-hook.sh in zsh. Tool names come from the admin (it knows
# tools.conf and its includes), run ids from undo: nothing is parsed twice.

_AIS_LAUNCHER=""   # written by install: full paths of the three programs
_AIS_ADMIN=""
_AIS_UNDO=""
[ -n "${ZSH_VERSION:-}" ] && [ -x "$_AIS_ADMIN" ] || return 0

_ais_tools() {        # -> reply: your sandboxed tools
  reply=(${(f)"$("$_AIS_ADMIN" _complete tools 2>/dev/null)"})
}

_ais_complete() {
  local -a c opts
  case ${words[1]:t} in
    ${_AIS_LAUNCHER:t})
      if (( CURRENT == 2 )); then _ais_tools; c=($reply); _describe -t tools 'sandboxed tool' c
      else _files; fi ;;

    ${_AIS_ADMIN:t})
      if (( CURRENT == 2 )); then
        c=('add:find a tool and sandbox it' 'update:change a tool, or the secrets rules'
           "remove:put a tool's real program back" 'list:every tool and its status'
           'check:test the sandbox walls here' 'uninstall:remove the programs')
        _describe -t commands command c
      elif (( CURRENT == 3 )); then
        _ais_tools; c=($reply)
        case ${words[2]} in
          remove) c+=('--all:every tool') ;;
          update) c+=('secrets:the secrets rules') ;;
          *) return 1 ;;
        esac
        _describe -t tools tool c
      fi ;;

    ${_AIS_UNDO:t})
      local i=2
      while (( i < CURRENT )) && [[ ${words[i]} == -* ]]; do (( i++ )); done
      (( CURRENT == i )) || return 1
      if [[ $PREFIX == -* ]]; then
        opts=('-n:dry run' '-f:force: undo what changed since' "-y:don't ask" '-h:help')
        _describe -t options option opts
      else
        c=('last:undo the newest run' 'all:undo everything' 'purge:delete log and backups (after all)')
        # runs still open: "RUN  DATE TIME  USER  COMMAND"
        c+=(${(f)"$("$_AIS_UNDO" 2>/dev/null \
            | sed -nE 's/^([0-9]{8}-[0-9]{6}-[0-9]+)  ([^ ]+ [^ ]+)  [^ ]+  (.*)$/\1:\2  \3/p')"})
        _describe -t commands 'run or command' c
      fi ;;
  esac
}

# compdef exists only after compinit: register now, or at the first prompt
# (a root install's /etc/zsh/zshrc runs before your own compinit).
_ais_register() {
  (( $+functions[compdef] )) || return 0
  compdef _ais_complete ${_AIS_LAUNCHER:t} ${_AIS_ADMIN:t} ${_AIS_UNDO:t}
  add-zsh-hook -d precmd _ais_register
}
autoload -Uz add-zsh-hook
add-zsh-hook precmd _ais_register
_ais_register
