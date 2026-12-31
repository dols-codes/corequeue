# Contributing

Anyone can open an issue or a pull request. One person looks after CoreQueue in
their spare time, so an answer may take a while, and not every change gets in.

## Before you start

- **Something is broken:** open an issue with what you did, what happened, your
  macOS version and what `corequeue --version` and `corequeue config` print. Take
  out folder names you don't want to share.
- **A small fix:** open a pull request.
- **A new feature, setting or bigger change:** open an issue first, so you don't
  spend time on something that doesn't fit.
- **A security problem:** don't open an issue. Use **Report a vulnerability**
  under the repository's Security tab.

## What fits

- No server, and nothing that runs while the queue is idle.
- No other packages: Perl and Swift as Apple's command line tools have them.
- The queue plans and never limits a program that uses too much.
- What CoreQueue learns stays on the computer.

## Your change

1. Fork the repository and make a branch.
2. Add or change a test: each `test-*.sh` file covers one part.
3. Run `sh test.sh`. It takes about two minutes and never touches your real queue.
4. Open a pull request that says what changes for the people who use it. For the
   menu bar app, add a picture with made-up project names.

Changes reach `main` only through a pull request with passing tests, and only the
maintainer merges. For a first contribution, the tests on GitHub start after the
maintainer has had a look.

Tests and examples use made-up names and data only: no real projects, people,
paths or keys.

By contributing you agree that your work is under the project's
[MIT license](LICENSE).
