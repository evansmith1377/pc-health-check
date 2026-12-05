# `.claude/`

What the Claude Code configuration in this directory does, and why.

<!-- seed:permissions-baseline -->
## `settings.json` permissions

This list is tuned for **mostly autonomous** work. Claude edits files without
asking (`defaultMode: acceptEdits`), and it can run, without a prompt, a
whole task from first read to an open pull request: inspect, build, test,
move and delete files, all local git (history rewrites included), push a
feature branch and `gh pr create`. An agent that stops for approval every
few minutes isn't autonomous, and people who get a prompt every few minutes
start approving without reading.

### Where the line is

There are two kinds of "not allowed". An **`ask`** rule prompts in every mode,
auto mode included. A command with **no rule** prompts in default mode, and in
auto mode Claude's own classifier decides. So `ask` is kept short, for what
must always prompt, and for dangerous forms of commands that are otherwise
allowed. Everything else is left unlisted, so auto mode can use judgment
instead of interrupting.

Commands **always prompt** (`ask`) when their effect reaches shared state or
can't be undone:

- **The default branch, tags and releases:** `git push` naming `main` or
  `master` (force or not), `--tags`, `--mirror`, deleting a remote branch
  (`--delete`, `:branch`), `git tag`, `gh pr merge`, `gh release
  create`/`edit`/`delete`/`upload`, `gh workflow run`, package publishing.
  These change what other people build from. A bare `git push` while on
  `main` names no branch and gets through, so **protect the default branch
  on the server** (branch protection or a ruleset). That is the real guard.
- **Git to a host the repo didn't name:** `git push`/`pull`/`fetch` to a URL
  instead of a named remote. Git is allowed, so these need an `ask`.
- **Recursive deletes:** every recursive `rm` and every `find -delete`,
  and `git clean`, which takes untracked files (no reflog) in one go.
  Rules match text, not the path the shell will expand, so asks aimed only
  at outside paths missed quoted ones (`"$HOME"`), a `..` mid-path and
  globs (`.g*` reaches `.git`). The asks catch combined flags (`rm -vrf`)
  and a recursive flag after the target (`rm ~/x -r`). Removing a single
  file (`rm -f a.txt`) doesn't prompt; `rm -rf dist` does.

**Unlisted** (a prompt in default mode, the classifier's call in auto mode):
the network (`curl`, `wget`, `ssh`, `scp`, `gh api`), adding or removing
packages, and one-off code (`node -e`, `python -c`, `npx -y`, `xargs`,
`pwsh -Command`, `Invoke-Expression`). `docker` beyond read-only
`ps`/`logs`/`inspect` stays unlisted too: it effectively has root.
`WebSearch` is allowed; `WebFetch` still asks per domain.

Local git that rewrites history (`git reset --hard`, `git rebase`,
`git branch -D`, `git switch -C`, `git stash drop`) is **allowed**. The
reflog keeps every commit those orphan for weeks, so `git reflog` undoes any
of them. A force push to a feature branch is allowed too: that branch is the
agent's own work in progress.

### Three rules that keep the line honest

- **A boundary is only as strong as its most general member.** `node -e`,
  `python -c`, `npx -y`, `pwsh -Command`, `Invoke-Expression` and `xargs`
  can run anything, including `curl` or `git push origin main`, so they are
  never *allowed*. Where a general command is allowed, its escape hatch is an
  `ask`: `find -exec`/`-ok` and awk's `system()`, or every ask above becomes
  a suggestion. So is `git rebase --exec`/`-x`, and `--output` on any git command, which
  writes where it likes (a hook script included). `git fetch --upload-pack`
  runs a command. Git accepts any unambiguous prefix of a long option, so the
  rules match the shortest one (`--upl`, `--ex`, `--rece`). `git push
  --receive-pack`/`--exec` name a program to run. `Bash(...)` rules don't
  bind the PowerShell tool, which has its own `PowerShell(...)` rules.
- **Project scripts are allowed by name, not wholesale.** `npm test` or
  `dotnet build` run reviewed code from this repository. A blanket
  `npm run:*` or `dotnet run:*` would also run a script that deploys, or a
  file written a moment ago, so each script is allowed by name after reading
  what it runs.
- **Secrets are denied, not just unlisted.** `.env`, `.env.*`, `*.env`, key
  and certificate files (`.pem`, `.key`, `.p12`, `.pfx`) and SSH private keys
  (`id_rsa` and friends), at any depth, are in `deny`. That stops Claude's
  file tools (Read, Grep, Glob) from loading them by accident. It does **not**
  bind the shell: `cat` or `git show` can still print them. claude-seed's
  `guard-secrets` hook, where installed, refuses shell commands that name a
  secret file. Where secrets must be unreadable, turn on sandboxed Bash
  (macOS, Linux and WSL2, not native Windows), which merges these denies
  into its filesystem rules.

Rules match text, so they are a guard against mistakes, not against a
determined attacker. A combined flag (`git rebase -ix`) or a quote
inside an option in Bash (`--ex''ec`) gets past an ask. The PowerShell tool
parses the command first, and `--%`, splatting (`git @args`) or a `$env:`
assignment make it prompt. Sandboxed Bash or a PreToolUse hook is the way to
make this airtight.

When you add an entry, put it on the right side of that line and say why here
if it isn't obvious. Personal overrides, stricter or looser, go in
`.claude/settings.local.json`.

### Auto-compact window

`autoCompactWindow: 400000` makes a session compact its conversation at
400K tokens instead of the window Claude Code picks for the model. On a
1M-context model, the default lets a long autonomous task run far past the
point where a smaller, summarised context works better and costs less per
turn. Change it for the whole team here, or for yourself with `/autocompact`
or in `.claude/settings.local.json`.
<!-- /seed:permissions-baseline -->

<!-- seed:guard-secrets -->
## `hooks/guard-secrets.sh`

A PreToolUse hook on the Bash and PowerShell tools. It refuses any shell
command that names a secret file (`.env`, `*.env`, `.env.*`, `.envrc`,
`*.pem`, `*.key`, `*.p12`, `*.pfx`, `*.tfvars`, SSH private keys, `.netrc`,
`.git-credentials`, `.aws/credentials`, `.dev.vars`), and tells Claude to ask
the user to run it with `! <command>` instead. Templates (`.env.example`, `.sample`, `.template`, `.dist`,
`.defaults`) pass.

It exists because the `Read(...)` denies in `settings.json` bind Claude's file
tools, not the shell, so `cat .env` would otherwise print secrets into the
conversation. It catches the accidental path, not a determined one. Plenty
gets past it: commands that print secrets without naming the file, which are
the commonest leak (`grep -rn API_KEY .`, `git log -p` or `git diff` over a
committed secret, `env`, `printenv`, `docker compose config`, `dotnet
user-secrets list`); globs (`cat .en*`); copy-then-read; and a script that
opens the file. Where secrets must be
unreadable, use sandboxed Bash with `sandbox.filesystem.denyRead` (macOS,
Linux and WSL2; not native Windows).

Naming a file isn't always reading it, and three common shapes pass:
redirection targets (`echo 'X=1' >> .env` writes and prints nothing),
`echo`/`printf` arguments (`echo .env >> .gitignore` prints the word), and
here-doc bodies sent to `cat`, `tee`, `patch`, `git commit`/`apply`/`am`/`notes`/`tag`
or `gh pr`/`issue`/`api`/`release`/`gist` (a commit message or
`cat > notes.md <<'EOF'` that mentions `.env`). A command or process
substitution (`echo $(cat .env)`, `echo >(cat .env)`), an input redirect
(`< .env`, `<> .env`), `echo` text piped on (`echo .env | xargs cat`), a body sent anywhere else (`bash <<EOF`, `source /dev/stdin <<EOF`)
or piped on to anything else (`cat <<EOF | sh`), a body with an unquoted
delimiter that holds `$(` or a backtick (bash runs it), and an `echo` at the
start of a new line (it may be PHP's or Ruby's) are still scanned, because they
can read. Quote the delimiter (`<<'EOF'`) for text that mentions one.

Repo-specific secret files go in the `deny=( )` list at the top of the hook,
and false positives in `allow=( )`, one extended regex per line.
<!-- /seed:guard-secrets -->

<!-- seed:grilling -->
## `skills/grilling/`

Vendored from [mattpocock/skills](https://github.com/mattpocock/skills)
(`skills/productivity/grilling`, MIT) at `abeeaf95660ba9e8b7c753eb38f441ca707a8823`.
Don't edit it here; re-seed to update it.
<!-- /seed:grilling -->
