# Contributing to Goost

Thanks for looking. This page is the whole policy — there is no CLA, no
contributor licence agreement, and no copyright assignment. Contributions are
accepted under [BSL-1.0](LICENSE).

## Before you start

- **Small changes: just send them.** A typo, a broken link, a failing assertion,
  a missing `close` — a pull request is the right first contact.
- **Large changes: open an issue first.** Anything that adds a dependency, a
  public function, a C file, or a second platform is a design question, and it
  is cheaper to settle it in an issue than in a review.
- **Not sure it is wanted?** Ask. "Is this in scope?" is never an unwelcome
  question; a 600-line surprise is.

## The two guards

Both are what CI runs, and both pass on `main` before anything is merged.

```sh
./test/run.sh        # every library's tests
./test/modules.sh    # every public module front, and every example
```

`run.sh` proves the library behaves. `modules.sh` proves it is *importable*: it
builds every front file in the package root (`asio.goose`, `io.goose`, …) and
everything under `libs/*/example/`. It exists because the tests import their
parts directly and would not notice that the front file the README tells people
to use no longer compiles.

You need a [Goose compiler](https://github.com/aardappel/goose) on `PATH`; see
[Getting started](docs/tutorials/getting-started.md). The
[dev container](.devcontainer) builds one for you.

## What "done" means here

This repository makes performance claims and asks you to trust them, so the bar
is a little higher than "it works on my machine":

- **A behaviour change comes with an assertion.** Add to the library's
  `test_*.goose`. A test prints one line on success and names the library and
  file on failure; there is no test framework to learn.
- **A public function comes with a reference entry.** `docs/reference/` is
  written by hand from the source — Goose has no Doxygen, no MRDocs, no
  generator. An undocumented public function is an unfinished one.
- **A performance claim comes with a reproducible measurement.** Measure the
  thing you are replacing, in the same run, on the same machine, in the same
  process where you can. Never quote a number from a previous run or from this
  site — see [run the benchmarks](docs/how-to/run-the-benchmarks.md). A claim
  that regresses the existing numbers needs to say so plainly, in the prose.
- **New C is a last resort.** `libs/asio/src/goost_native.c` exists for three
  facts Goose cannot express: thread-local `errno`, `getaddrinfo`, and
  `SIGPIPE`. "It was easier in C" is not a reason; say what Goose cannot do.
- **Format what you touch.** `goose format <file>` on the files in your change.
  The tree as a whole is not yet formatter-clean, so a whole-tree reformat is
  its own pull request, not a side effect.

Run this before you push:

```sh
./test/run.sh && ./test/modules.sh && properdocs build --strict
```

The third one needs `pip install -r requirements-docs.txt`. It is worth it: a
broken internal link fails the docs build, and `--strict` is why.

## Layout and naming

Read [repository layout](docs/reference/layout.md) before adding a library.
The short version: one directory per library under `libs/`, each owning its
sources, tests, examples and benchmarks; the importable module is a thin file in
the package root; C for the whole package is listed in one place, `goost.build`.

## Commit messages

The first line says what changed, in the imperative, and the body says why. Keep
the "why" — it is the part that cannot be recovered from the diff:

```
asio: close the fd on a failed connect

A connect that returns Refused left the descriptor open, so a client loop
that retried leaked one fd per attempt.
```

Prefix with the library when the change is local to one: `asio:`, `beast:`,
`pool:`, `docs:`, `ci:`.

## AI-generated contributions

AI-assisted pull requests are welcome on the same terms as any other: **you are
responsible for what you send.** Concretely, that means:

- **You have read every line.** Not "the model wrote it and the tests pass" —
  read it. Reviewers will ask why a line is there and "the model chose it" is
  not an answer that can be acted on.
- **You can explain it without the tool.** If you cannot describe what the
  change does and why in your own words, it is not ready.
- **You have run both guards, locally, on your machine.** CI is a second
  opinion, not your first look at whether it builds.
- **No invented benchmarks, no invented citations.** Numbers come from a run you
  did; comments citing Boost or the C++ standard come from the actual document.
  A fabricated measurement in a repository whose selling point is measurements
  is the worst possible failure.
- **Say so in the pull request** if a substantial part was generated. Not to
  disqualify it — to tell the reviewer where to look hardest, and to keep the
  reviews calibrated.
- **Small is still better.** A generated 800-line pull request is reviewed in
  proportion to how much of it a human will verify, which is not much. Split it,
  or expect it to sit.

A pull request that fails any of these is closed, not argued with. That is not a
comment on the tool that made it.

## Security

The reactor handles untrusted bytes. A parsing or framing bug that lets a peer
read out of bounds, or a length that overflows into a huge `prepare`, is a
security report rather than a normal issue — open a
[private security advisory](https://github.com/bsandham/goost/security/advisories/new)
instead of a public issue.

Note that workflows run on `pull_request`, not `pull_request_target`, so a pull
request from a fork gets no secrets and no write token. Keep it that way.
