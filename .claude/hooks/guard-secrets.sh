#!/bin/bash
# PreToolUse hook (Bash, PowerShell): refuse shell commands that name a secret file.
#
# settings.json denies Read(.env*) and key files, but that binds Claude's file
# tools, not the shell: `cat .env` or `grep KEY api.env` still print secrets
# into the conversation. This closes the common, accidental path. It is not a
# security boundary (`cat .en*` gets past any name match); see .claude/README.md.
# Seeded from claude-seed (guard-secrets).
#
# Pure bash on purpose: it runs before every shell call, and forking grep and
# sed each time is slow in Git Bash on Windows.
set -u
# Case-insensitive, because Windows and macOS file systems are: `cat .ENV` reads
# .env. nocasematch rather than ${x,,}, which macOS's bash 3.2 lacks.
shopt -s nocasematch

# Secret files, matched against each whole path token. The last segment is
# .env / name.env / .env.<x> / .envrc, a key or certificate bundle, an SSH key,
# or a well-known credentials file. Repo-specific ones are appended at seed
# time, one extended regex per line.
deny=(
  '^(.*/)?([^/]*\.env(\.[[:alnum:]_-]+)*|\.envrc|[^/]+\.(pem|key|p12|pfx|tfvars)|id_(rsa|dsa|ecdsa|ed25519)|\.dev\.vars|\.netrc|\.git-credentials|\.aws/credentials)$'
)
# Tokens that match the above but are fine: templates meant to be committed,
# and the runtime's env object (process.env.X). Extend for the repo's runtime.
allow=(
  '\.env\.(example|sample|template|dist|defaults)$'
  '^(process|import\.meta)\.env(\.[[:alnum:]_]+)*$'
)

IFS= read -r -d '' input || true

# tool_input.command (both tools name it that) without jq, by parameter
# expansion only: a regex over the payload backtracks badly on heredoc-sized
# commands. JSON escapes (\\, \n, \r, \t, \") are blanked first, so the first
# bare quote ends the command and an escaped newline separates tokens.
[[ $input == *'"command"'* ]] || exit 0
rest="${input//\\\\/ }"
rest="${rest//\\[nrt]/ }"
rest="${rest//\\\"/ }"
rest="${rest#*\"command\"}"
rest="${rest#*\"}"
command="${rest%%\"*}"

# Most commands name nothing secret-shaped; skip the per-token loop for them.
# Only valid while deny holds just the built-in pattern. Plain globs, not an
# extglob alternation: that one takes seconds on a heredoc-sized command.
if [ "${#deny[@]}" -eq 1 ] && [[ $command != *.env* && $command != *.pem* && $command != *.key* \
  && $command != *.p12* && $command != *.pfx* && $command != *id_* && $command != *.tfvars* \
  && $command != *.dev.vars* && $command != *netrc* && $command != *credentials* ]]; then
  exit 0
fi

# Here-doc bodies sent to a non-interpreter (a commit message, `cat > notes.md`) are
# text that names a file without reading it, so they're dropped before scanning. A
# body fed to a shell or interpreter is code that might read it, so it stays.
scan=$command
for _ in 1 2 3 4 5 6 7 8; do
  [[ $scan == *'<<'* ]] || break
  before="${scan%%<<*}"
  after="${scan#*<<}"
  # A here-string (<<<) is a word, not a body: scan it as usual.
  [[ $after == '<'* ]] && { scan="$before ${after#<}"; continue; }
  # Only the head of $after: a regex or glob over a heredoc-sized string is slow.
  [[ ${after:0:200} =~ ^-?[[:space:]]*[\'\"]?([A-Za-z_][A-Za-z0-9_]*)[\'\"]? ]] || { scan="$before $after"; continue; }
  delim="${BASH_REMATCH[1]}"
  body="${after:${#BASH_REMATCH[0]}}" # before the next =~, which resets BASH_REMATCH
  segment="${before##*[;|&]}"
  read -r program _ <<<"$segment"
  program="${program##*/}"
  if [[ $program =~ ^(bash|sh|zsh|dash|ksh|fish|python[0-9.]*|node|deno|bun|perl|ruby|php|pwsh|powershell|eval|env|sudo|ssh|xargs)$ ]]; then
    scan="$before $after"
    continue
  fi
  # Keep what follows the terminator line (the delimiter as a whole word). Word
  # splitting finds it in one pass; ${body#*" $delim "} is quadratic on long input.
  set -f
  read -r -a words <<<"$body"
  tail=""
  found=0
  for word in "${words[@]}"; do
    if ((found)); then tail+=" $word"; elif [[ $word == "$delim" ]]; then found=1; fi
  done
  set +f
  scan="$before $tail"
done

# Separators reset the per-command state below; redirection targets are written,
# not printed; `echo`/`printf` arguments are literal text, unless a command
# substitution could make them a read.
literal_ok=1
[[ $scan == *'$('* || $scan == *'`'* ]] && literal_ok=0
scan="${scan//[;|&<]/ ; }"
scan="${scan//>/ > }"

set -f
hits=""
prev=";"
literal=0
for token in ${scan//[\'\`()=\\\{\},]/ }; do
  # A loop, not ${token%%+(:)}: that extglob is quadratic, and a hook that
  # times out lets the command run unchecked.
  while [[ $token == *: ]]; do token="${token%:}"; done
  if [[ $token == ';' ]]; then prev=';'; literal=0; continue; fi
  if [[ $token == '>' ]]; then prev='>'; continue; fi
  if [[ $prev == ';' && $literal_ok == 1 && $token =~ ^(echo|printf)$ ]]; then literal=1; fi
  # A file handed to a program as its env file is loaded, not printed.
  if [[ $prev == --env-file || $prev == '>' || $literal == 1 ]]; then prev=$token; continue; fi
  prev=$token
  for pattern in "${deny[@]}"; do
    [[ $token =~ $pattern ]] || continue
    for ok in "${allow[@]}"; do [[ $token =~ $ok ]] && continue 3; done
    hits+=" $token"
    break
  done
done

if [ -n "$hits" ]; then
  echo "guard-secrets: blocked; this command names a secret file:${hits}." >&2
  echo "Its contents would land in the conversation. If the user really wants it run, ask them to run it themselves with '! <command>'. To edit .gitignore, use the Edit tool instead." >&2
  exit 2
fi
exit 0
