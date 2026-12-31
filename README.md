# CoreQueue

Several projects, or several coding agents, on one Mac: each starts its own
browser tests and builds, everything slows down, and tests time out.

CoreQueue makes heavy jobs from every project share the computer's cores. The
ones that fit run at once, the rest wait in line, and a menu bar app shows what
runs, what waits and why.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/menu-dark.png">
  <img src="docs/menu.png" width="660" alt="The menu bar app: three jobs running on 10 of 10 cores with the time each has left, one waiting for 6 cores, and the last ones that passed or failed">
</picture>

- **It learns what a job needs.** It measures the cores each job really uses, so
  there is nothing to fill in per project.
- **Nothing runs while it's idle.** There is no server: just a script and a folder of
  locked files. A job that crashes gives up its turn by itself.
- **You decide the order.** Drag a waiting job, start it next, hold it, or stop
  one that runs.

## Start

You need a Mac with macOS 14 or later. In Terminal:

```sh
curl -L https://github.com/dols-codes/corequeue/releases/latest/download/corequeue.tar.gz | tar xz
cd corequeue
sh install.sh
open ~/Applications/CoreQueue.app
```

This puts the `corequeue` command in `~/.local/bin` and the menu bar app,
CoreQueue, in `~/Applications`. Then put it in front of anything heavy:

```sh
corequeue run "browser tests" -- npx playwright test
```

**It only helps with jobs that ask for a turn.** The [guide](docs/guide.md) shows
how to set up your projects and your coding agents, with text to paste into
`CLAUDE.md` or `AGENTS.md`.

Use the command above and not your browser: the app isn't notarized by Apple, so
macOS blocks a copy that a browser downloaded. To build it yourself instead, get
Apple's command line tools (`xcode-select --install`), clone this repository and
run `sh install.sh`.

To update, do the same again. To remove it, run `sh uninstall.sh` in that folder;
with `--all` your settings and the log of past jobs go too.

The command has code for Linux, without the menu bar app, but nobody has tested
it there yet.

## Use it in a project

Put `corequeue run "<what>" --` in front of a command, or ask for a turn inside a
script, when it reaches its heavy part:

```sh
if command -v corequeue >/dev/null; then
  corequeue take "browser tests" --pid "$$"
  export COREQUEUE_HELD=1   # what this script starts takes no second slot
fi
```

The slot frees itself when that process ends, even after a crash. `take` prints
`cores=<n>`, the cores the job may use, for a project that can size itself (how many browsers or compiler threads to run). A project should run
without waiting where CoreQueue isn't installed.

For a measurement that other jobs would distort, add `--alone`:

```sh
corequeue run "load test" --alone -- ./measure.sh
```

It waits for the running jobs to end, and no other job starts until it's done.
Everything else in line waits that long, so keep it for measurements. It holds
back jobs in the queue, not your other apps. The setting `alone <job>` does the
same for a job without changing its project:
`corequeue set "alone shop / load test" 1`.

A project only says which of its jobs are heavy. How many run at once, in what
order and when is up to CoreQueue, so changing that never touches a project.

### Browser tests on a Mac

Turn Chromium's sandbox on in every project that tests in it. Playwright turns
it off by default, and then a page that is clicked connects to macOS's input
system. macOS (seen on 27.2.1) never cleans up its side. At about 306,000 left
behind it ends the whole session: you are signed out and every app closes.

```js
// playwright.config.js, in `use`
launchOptions: { chromiumSandbox: process.platform === "darwin" },
```

Do the same in scripts that call `chromium.launch()` themselves. Only on a Mac:
in a Linux container Chromium may not start with it.

This shows the count. Signing out or restarting resets it:

```sh
top -l 1 -stats pid,command,ports | grep WindowServer
```

## How it decides

- All jobs together get a budget of cores: the whole computer, unless you set
  less.
- Each job counts for the cores it normally uses. CoreQueue measures that while
  jobs run and remembers it per project and job name. A job it doesn't know
  counts for 60% of the computer, and one that was always done within 20 seconds
  for 1 core (on a Mac, where it can tell that the job passed).
- The first in line starts when at least half of what it uses is free, and is
  told how many cores it may use. A smaller job that fits may go ahead of a big
  one that doesn't, for five minutes at most.
- A job that is known to be short starts right away: one at a time, when its last
  runs passed and almost all ended within a minute (on a Mac, where it can tell
  that a job passed). It gets the cores it normally uses, so
  all jobs together may be over the budget for that moment.
- You can put a waiting job first yourself: point at it in the menu bar app and
  choose **Start Next**, or use `corequeue next "shop (browser tests)"`. Nothing
  else starts before it then, so some cores may stay free while it waits for its
  room: at most half of what it uses, unless it runs alone. **Put Back** (`corequeue back`)
  undoes it.
- Or drag a waiting job to another place in line (`corequeue before <job> <other>`,
  `corequeue last <job>`). A smaller job may still go ahead of one that doesn't fit yet.
- **Hold** (`corequeue hold`) lets the others go before a waiting job until you
  press **Resume**. Its command just waits longer. A running job can't be held: its
  tests would run out of time, and it would keep its memory.
- **Stop** (`corequeue stop`) ends a running job with everything it started, or takes a
  waiting one out of the line. The Claude session that started it is told that you did
  that, and the same job of that session is refused until you press **Allow Again**
  (`corequeue allow`). A session can't use these two itself. A running job whose name
  says it releases, installs, updates or pushes something has no Stop: halfway, it
  could leave things half done.
- While other jobs run, a job also waits for the computer to be less busy, for
  ten minutes at most.
- Every job runs at a lower priority, so the apps you are using stay quick.

It plans and never enforces: a job that ignores `cores` can use more, and then
counts for what it uses.

## See it

- The menu bar app shows "2 +1" for two running and one waiting. Click it for
  which piece of work each job is for, its kind (browser tests, unit tests, build,
  full check, measurement and so on, from words in its name), about how much longer it
  takes, why a waiting one waits, and whether the last ones passed. Waiting jobs
  can be dragged, and buttons show at the pointer. Rest the
  pointer on a job for its branch, commit and folder.
- `corequeue status` shows the queue and who uses the CPU.
- `corequeue costs` lists the cores each job is expected to use, as does the
  **Jobs** page in the app's settings. A job that hasn't run for 30 days is
  forgotten, or for 3 days when it ran only once or twice. Cores you set stay.
- `history.tsv`, in the queue's folder (`corequeue config` prints it as `dir`),
  has a line for every job of the last 30 days: when it ran, what it was expected
  to use and did use, and what it waited for. The top of the `corequeue` file
  explains the columns. It stays on your computer.

The piece of work is the title of the Claude session that started the job, when
the Claude app started it. A project does
nothing for it. The file it comes from isn't documented and may change: without a title
(also for jobs you start in a terminal) the menu shows the pull request's title,
then the branch in words, then only the project.

How much longer comes from a job's earlier runs. Pull requests come from
GitHub's `gh` command, when it's installed and signed in: the app asks it while
the menu is open, at most once in five minutes per project. `CoreQueue set
pull_requests 0` turns that off. Passed or failed is a Mac feature: other
systems only tell it to the process that started the job.

## What it reads and keeps

Everything stays on your computer. CoreQueue sends nothing anywhere, except that
the menu bar app asks GitHub for pull request titles through `gh`, as above.

- **Processes:** the names of running programs and the CPU they use, to size jobs
  and to say what else keeps the computer busy. Never their arguments, documents
  or window titles.
- **Your project:** its folder, branch, commit and the name in its git remote.
- **The Claude app, if you use it:** the title of the session that started a job,
  and nothing else from it.
- **It keeps** settings in `~/.config/corequeue` and the log of jobs in
  `~/Library/Caches/corequeue`.

## Settings

Change them in the menu bar app: **Settings…**, or **Cores for All Jobs** for
the one you'll use most. In a terminal, `corequeue set budget 6` changes one and
`corequeue unset budget` puts back its default. Jobs that are already waiting
follow within seconds; running ones keep the cores they have.

They are kept as `KEY=VALUE` lines in `~/.config/corequeue/config`, which you
can also edit. The ones you are most likely to change:

| Setting | Default | What it does |
|---|---|---|
| `budget` | `100%` | Cores all jobs together may use: a number or a percentage. `0` counts jobs only (`slots`) |
| `budget_command` | none | A command that prints the budget, when something else decides it |
| `job_max` | `60%` | The most cores one job gets |
| `cost <job>` | measured | What a job counts for: `cost shop / browser tests = 3` |
| `alone <job>` | none | `1`: this job always runs alone: `alone shop / load test = 1` |
| `squeeze` | `50` | The first in line may start with this percentage of what it uses. `100`: only when all of it is free |
| `overtake` | `300` | How many seconds smaller jobs may go ahead of a big one that is waiting. `0`: never |
| `fast` | `60` | A job known to end within this many seconds may start right away, one at a time. `0`: never |
| `nice` | `10` | The priority jobs run at, 1 to 20 (higher gives way more). `0`: leave it |
| `slots` | `6` | Jobs at once, whatever their size |
| `history` | `30` | How many days to keep a line about every job. `0`: off |
| `memory` | `0` | `1`: that line also has the most memory the job held |

The top of the `corequeue` file lists them all, and `corequeue config` prints
the ones in use. Any of them can be set for one command, such as
`COREQUEUE_BUDGET=4`. `COREQUEUE=0` in front of a command skips the queue once.

The queue decides when jobs start; it can't hold back one that uses more than it
should. An app that limits CPU, such as CoreCap, can. Set its limit for your
coding agent above the queue's budget, so it only steps in when a job runs over,
or let the queue follow it with `examples/corecap-budget.sh`.

## Tests

`sh test.sh` takes about two minutes and never touches the real queue.

## Contributing

Issues and pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
