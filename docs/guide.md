# Using CoreQueue in your projects and with coding agents

CoreQueue only helps with jobs that ask it for a turn. This page shows how to
make your projects ask, and how to make your coding agents ask too. Install it
first: see the [README](../README.md#start).

## 1. Pick the heavy jobs

Queue what keeps several cores busy for more than about 10 seconds: browser
tests, full test suites, big builds, type checks of a whole repository. Leave
out quick things like formatting one file, and things that never end, like a
development server: it would keep its turn all day.

Give each job a short name that stays the same: "browser tests", "build",
"check". CoreQueue remembers how many cores each name uses per project, and the
menu bar app picks its symbol from words like "build", "unit tests" and "browser".

## 2. Make a project ask for its turn

Pick one of these. The first two also cover agents that never read a word about
CoreQueue, because the project's own commands ask.

### In front of a command

Copy [examples/queued.sh](../examples/queued.sh) into your project as
`scripts/queued.sh`. People and build servers without CoreQueue then run the
command right away. In `package.json`:

```json
{
  "scripts": {
    "build": "sh scripts/queued.sh build vite build",
    "test:browser": "sh scripts/queued.sh 'browser tests' playwright test"
  }
}
```

In a Makefile:

```make
test:
	sh scripts/queued.sh "unit tests" go test ./...
```

### Inside a script

When a script does light work first, let it ask right before its heavy part:

```sh
if [ "${COREQUEUE_HELD:-}" != 1 ] && command -v corequeue >/dev/null; then
  corequeue take "full check" --pid "$$" || exit
  export COREQUEUE_HELD=1   # what this script starts takes no second turn
fi
```

The turn ends when the script does, also after a crash.

### Only when you type it

Nothing in the project changes:

```sh
corequeue run "browser tests" -- npx playwright test
```

A job inside a job never waits for a second turn, so it does no harm when a
queued script calls another queued one.

## 3. Let a job use the cores it got

This step is optional. `corequeue run` tells the command how many cores it may
use in `COREQUEUE_CORES`. A job that follows it leaves room for the others:

```js
// playwright.config.js
workers: Number(process.env.COREQUEUE_CORES) || undefined,
```

```sh
corequeue run build -- sh -c 'make -j "$COREQUEUE_CORES"'
corequeue run "unit tests" -- sh -c 'cargo test -j "$COREQUEUE_CORES"'
```

In a script that uses `take`, read it from the output:

```sh
cores=$(corequeue take "full check" --pid "$$" | sed -n 's/^cores=//p')
```

## 4. Tell your coding agents

Paste this into the file your agent reads: `CLAUDE.md` for Claude Code,
`AGENTS.md` for Codex and many others. To cover all your projects at once, use
`~/.claude/CLAUDE.md` or `~/.codex/AGENTS.md`.

```markdown
## Heavy jobs
- Run builds, test suites and browser tests through corequeue, so they take turns
  with other projects on this computer: `corequeue run "<what>" -- <command>`.
  Skip that when the project's own command already does it.
- Use a short name that stays the same, such as "browser tests" or "build".
- It may wait minutes for its turn. That is normal: run it in the background or
  with a long timeout, and don't start it a second time.
- Jobs of about 10 seconds or less don't need it.
- Never skip the queue, and never stop another job. If corequeue says that a
  person stopped the job, ask me before you try again.
```

### Waiting and timeouts

Agents cut off commands that take long, and waiting in line counts. Claude Code
stops a command in the foreground after 2 minutes, or 10 at most when Claude asks
for more. Running it in the background avoids that. You can also raise both, in
`~/.claude/settings.json`:

```json
{
  "env": {
    "BASH_DEFAULT_TIMEOUT_MS": "1800000",
    "BASH_MAX_TIMEOUT_MS": "3600000"
  }
}
```

### Agents in a sandbox

All jobs share one folder, `~/Library/Caches/corequeue`. An agent whose commands
run in a sandbox has to be allowed to write there, or its jobs can't join the
line. For Codex, in `~/.codex/config.toml`, with your own home folder:

```toml
[sandbox_workspace_write]
writable_roots = ["/Users/YOU/Library/Caches/corequeue"]
```

A sandbox may also keep CoreQueue from measuring what a job uses. If its jobs
always count for the most a job gets, set the cores yourself:
`corequeue set "cost shop / browser tests" 4`.

### What works only with the Claude app

Jobs started by a session in the Claude desktop app show that session's title in
the menu, and stopping a job tells that session. Everything else works the same
for every agent and for you: jobs then show the pull request, the branch or the
project.

## 5. See that it works

Start two heavy jobs in two projects and look at the menu bar app, or run:

```sh
corequeue status
```

After a few runs `corequeue costs` shows what each job really uses.

## When something looks wrong

- **`corequeue: command not found`:** `~/.local/bin` isn't in your `PATH`. Run
  `sh install.sh` again: it says which line to add.
- **A job waits and nothing runs:** the computer may be busy with something else.
  `corequeue status` says with what. After ten minutes the job starts anyway.
- **A job counts for too many cores:** a new job counts for 60% of the computer
  until it has run once. Set it by hand with `corequeue set "cost shop / build" 3`.
- **You need it now:** choose **Start Next** in the menu, or put `COREQUEUE=0` in
  front of the command to skip the queue once.
- **The computer should stay quicker for you:** give the queue fewer cores, for
  example `corequeue set budget 6`.

## With CoreCap

CoreQueue decides when jobs start, but can't hold back one that uses more than
it should. [CoreCap](https://dols.app/corecap), a separate app, limits the CPU a
program may use. The queue can follow CoreCap's limit for your agent:

```sh
mkdir -p ~/.config/corequeue
cp examples/corecap-budget.sh ~/.config/corequeue/
corequeue set budget_command "sh ~/.config/corequeue/corecap-budget.sh cli:claude"
```
