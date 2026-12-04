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
# commands. JSON escapes (\\, \r, \t) are blanked first and \" becomes a
# marker (\003, a space again before scanning), so the first bare quote ends
# the command. A newline ends a command, so \n becomes "; NL": the
# separator resets state, and NL marks it as a line break (see the token loop).
# A backslash before it is a line continuation, which joins instead. JSON can't
# carry raw control characters, so \001 to \003 can't collide with the input.
[[ $input == *'"command"'* ]] || exit 0
NL=$'\002'
rest="${input//\\\\/$'\001'}"
# Backslashes are blanked below, so remember any: an escaped backtick or $(
# would look real to the here-doc checks.
bs=0
[[ $rest == *$'\001'* ]] && bs=1
rest="${rest//$'\001\001'/ }" # an even run of backslashes escapes itself, not the newline
rest="${rest//$'\001'\\n/ }"
rest="${rest//$'\001'/ }"
rest="${rest//\\n/ ; $NL }"
rest="${rest//\\[rt]/ }"
Q=$'\003'
rest="${rest//\\\"/$Q}"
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

# Here-doc bodies sent to git, gh, cat, tee or patch (a commit message,
# `cat > notes.md`) are text that names a file without reading it, so they're
# dropped before scanning. Any other receiver might run the body (`bash`,
# `source /dev/stdin`, `awk -f -`), and so might a pipe or process substitution
# around it (`cat <<EOF | sh`, `tee >(sh) <<EOF`) unless every stage is on the
# list, so those bodies stay. An allowlist, because an interpreter list always
# misses one. An unquoted delimiter expands $( and backticks in the body, so
# such a body stays too (`git commit -F - <<EOF` around `$(cat .env)`).
closed_re='(\$\(|<\()[[:alnum:]_ ./:=%@+,$-]*\)|`[[:alnum:]_ ./:=%@+,$-]*`'
scan=$command
for _ in 1 2 3 4 5 6 7 8; do
  [[ $scan == *'<<'* ]] || break
  before="${scan%%<<*}"
  after="${scan#*<<}"
  # A here-string (<<<) is a word, not a body: scan it as usual.
  [[ $after == '<'* ]] && { scan="$before ${after#<}"; continue; }
  # A backslash can sit in the delimiter (`<<E\OF` ends at EOF) or the body, and
  # it's blanked by now, so where the body ends can't be told: keep it.
  ((bs)) && { scan="$before $after"; continue; }
  # Only the head of $after: a regex or glob over a heredoc-sized string is slow.
  # The delimiter is the whole word, quotes removed (`<<END-NOTES`, `<<E'O'F`).
  [[ ${after:0:200} =~ ^-?[[:space:]]*([^[:space:]\;\|\&\<\>\(\)]+) ]] || { scan="$before $after"; continue; }
  body="${after:${#BASH_REMATCH[0]}}" # before the next =~, which resets BASH_REMATCH
  delim="${BASH_REMATCH[1]}"
  quoted=0
  [[ $delim == *[\'$Q]* ]] && quoted=1
  delim="${delim//[\'$Q]/}"
  # Anything else ($'EOF', E\OF) quote-removes in ways this can't follow, and a
  # misread delimiter would drop the commands after the body: keep it instead.
  [[ $delim =~ ^[A-Za-z0-9_.-]+$ ]] || { scan="$before $after"; continue; }
  line="${body:0:500}"
  line="${line%%;*}"
  line="${line//||/ }"
  # Past this length the checks below get slow, and real commit or PR commands
  # are far shorter, so keep the body rather than spend the hook's time budget.
  ((${#before} > 2000)) && { scan="$before $after"; continue; }
  keep=0
  ctx=$before
  # Blank closed substitutions that hold only plain words (`cd "$(git rev-parse
  # --show-toplevel)" &&`). A quote, comment, brace, separator, backslash or a
  # case pattern's bare ) could fake a close, so with any of them, they stay.
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    ((bs == 0)) && [[ $ctx =~ $closed_re ]] || break
    [[ " ${BASH_REMATCH[0]//[^[:alnum:]_]/ } " == *' case '* ]] && break
    ctx="${ctx/"${BASH_REMATCH[0]}"/ }"
  done
  segment="${ctx##*[;|&]}"
  # >( gets the command's output, so it's a receiver wherever it sits.
  [[ $before == *'>('* || $line == *'>('* ]] && keep=1
  stages=("$segment")
  [[ $line == *'|'* ]] && IFS='|' read -r -a more <<<"${line#*|}" && stages+=("${more[@]}")
  # Inside a substitution still open, fail closed: counting brackets is fooled
  # by quotes. The here-doc must sit directly inside the last one, and whatever
  # receives the substitution counts too (`git commit -m "$(cat <<EOF`, not
  # `eval`, `bash <(cat <<EOF`).
  if [[ $ctx == *'$('* || $ctx == *'`'* || $ctx == *'<('* || $ctx == *'>('* ]]; then
    o="${ctx%[\$\<\>]\(*}"
    o=${#o}
    [[ $ctx == *'$('* || $ctx == *'<('* || $ctx == *'>('* ]] || o=-1
    b=-1
    [[ $ctx == *'`'* ]] && { b="${ctx%\`*}"; b=${#b}; }
    if ((b > o)); then outer="${ctx:0:b}" inner="${ctx:b+1}"; else outer="${ctx:0:o}" inner="${ctx:o+2}"; fi
    [[ $inner == *[\;\|\&\)\`]* ]] && keep=1
    stages+=("${outer##*[;|&]}")
    # Its output becomes arguments, so it must be a message (`git commit -m "$(`,
    # `gh pr create --body "$(`), not a file name for `cat $(` or `git commit -F $(`.
    ow="${outer%[\"$Q]}"
    ow="${ow%"${ow##*[![:space:]]}"}"
    ow="${ow##*[[:space:]]}"
    ow="${ow%=}"
    op="${outer##*[;|&]}"
    read -r op _ <<<"${op//$NL/ }"
    # Per program: git's -t is --template, which names a file.
    case "${op##*/}" in
      git) [[ $ow =~ ^(-m|--message)$ ]] || keep=1 ;;
      gh) [[ $ow =~ ^(-b|--body|-t|--title|-n|--notes)$ ]] || keep=1 ;;
      *) keep=1 ;;
    esac
  fi
  for stage in "${stages[@]}"; do
    ((keep)) && break
    stage="${stage//$NL/ }"
    set -f
    read -r -a ws <<<"$stage"
    set +f
    # Skip plain NAME=value words. git and gh qualify only for subcommands
    # that take stdin as text: `git -c alias.x='!sh' x` or a shell alias runs it.
    i=0
    while [[ ${ws[i]:-} =~ ^[A-Za-z_][A-Za-z0-9_]*=[^\$\`\(]*$ ]]; do i=$((i + 1)); done
    program="${ws[i]:-}"
    i=$((i + 1))
    if [[ ${program##*/} == git ]]; then
      while :; do
        case "${ws[i]:-}" in
          -C | -c) [[ ${ws[i + 1]:-} =~ [\$\`\(] ]] && keep=1; i=$((i + 2)) ;;
          --git-dir=* | --work-tree=* | --no-pager) i=$((i + 1)) ;;
          *) break ;;
        esac
      done
    fi
    sub="${ws[i]:-}"
    case "${program##*/}" in
      cat | tee | patch) ;;
      git) [[ $sub =~ ^(commit|apply|am|notes|tag|hash-object)$ ]] || keep=1 ;;
      gh) [[ $sub =~ ^(pr|issue|api|release|gist)$ ]] || keep=1 ;;
      *) keep=1 ;;
    esac
  done
  if ((keep)); then
    scan="$before $after"
    continue
  fi
  # Keep what follows the terminator line (the delimiter as a whole word). Word
  # splitting finds it in one pass; ${body#*" $delim "} is quadratic on long input.
  set -f
  read -r -a words <<<"$body"
  tail=""
  found=0
  lead=""
  first=1
  pend=""
  for word in "${words[@]}"; do
    # The rest of the `<<EOF` line is commands, not body (`cat <<EOF; cat .env`).
    # The `;` before NL is the line break's own; a real one is kept.
    if ((first)); then
      if [[ $word == "$NL" ]]; then first=0; elif [[ $word == ';' ]]; then pend+=" ;"; else tail+="$pend $word"; pend=""; fi
      continue
    fi
    if ((found == 2)); then
      tail+=" $word"
    elif ((found)); then
      # The line break after the terminator inside `$(cat <<'EOF' … EOF )` isn't
      # a separator worth keeping: it would make the substitution look open.
      if [[ $word == ';' || $word == "$NL" ]]; then lead+=" $word"; continue; fi
      [[ $word == ')'* ]] || tail+="$lead"
      tail+=" $word"
      found=2
    elif [[ $word == "$delim" ]]; then
      found=1
    elif ((!quoted)) && [[ $word == *'$('* || $word == *'`'* ]]; then
      keep=1
      break
    fi
  done
  set +f
  # No terminator found: fail closed rather than drop everything after it.
  ((found)) || keep=1
  if ((keep)); then scan="$before $after"; else scan="$before $tail"; fi
done

# Separators reset the per-command state below; redirection targets are written,
# not printed; `echo`/`printf` arguments are literal text, unless a command
# substitution or process substitution could make them a read.
scan="${scan//$Q/ }"
literal_ok=1
[[ $scan == *'$('* || $scan == *'`'* || $scan == *'>('* || $scan == *'<('* ]] && literal_ok=0
# A pipe hands the "literal" words to a program (`echo .env | xargs cat`).
nopipe="${scan//||/ }"
[[ $nopipe == *'|'* ]] && literal_ok=0
# `<>` opens its target for reading too, so it isn't a write-only redirect.
scan="${scan//<>/ ; }"
scan="${scan//[;|&<]/ ; }"
scan="${scan//>/ > }"

set -f
hits=""
n=0
prev=";"
literal=0
for token in ${scan//[\'\`()=\\\{\},]/ }; do
  # A loop, not ${token%%+(:)}: that extglob is quadratic, and a hook that
  # times out lets the command run unchecked.
  while [[ $token == *: ]]; do token="${token%:}"; done
  if [[ $token == ';' ]]; then prev=';'; literal=0; continue; fi
  # After a line break, `echo`/`printf` may be a script's own (PHP, Ruby, Perl
  # in a kept body or a quoted -e), so the literal exemption needs a real `;`.
  if [[ $token == "$NL" ]]; then prev=NL; literal=0; continue; fi
  if [[ $token == '>' ]]; then prev='>'; continue; fi
  if [[ $prev == ';' && $literal_ok == 1 && $token =~ ^(echo|printf)$ ]]; then literal=1; fi
  # A file handed to a program as its env file is loaded, not printed.
  if [[ $prev == --env-file || $prev == '>' || $literal == 1 ]]; then prev=$token; continue; fi
  prev=$token
  for pattern in "${deny[@]}"; do
    [[ $token =~ $pattern ]] || continue
    for ok in "${allow[@]}"; do [[ $token =~ $ok ]] && continue 3; done
    hits+=" $token"
    # A few names are enough to block; collecting every one is slow on a big body.
    n=$((n + 1))
    ((n < 5)) && break
    break 2
  done
done

if [ -n "$hits" ]; then
  echo "guard-secrets: blocked; this command names a secret file:${hits}." >&2
  echo "Its contents would land in the conversation. If the user really wants it run, ask them to run it themselves with '! <command>'. To edit .gitignore, use the Edit tool instead." >&2
  exit 2
fi
exit 0
