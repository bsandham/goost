# Add a library

A library is one directory under `libs/` plus a thin module file in the package
root. The layout rules are in [repository layout](../reference/layout.md); this
page is the checklist.

## 1. The directory

```sh
mkdir -p libs/<name>/test libs/<name>/example
```

Put the sources in `libs/<name>/<name>.goose` — the analogue of Boost's
`include/`. If it needs C, it goes in `libs/<name>/src/` and you add it to
`goost.build`, which is the package's single sidecar:

```goose
c_sources = ["libs/asio/src/goost_native.c", "libs/<name>/src/<name>.c"];
```

Only `asio` has C today, and the reason to add more should be a fact Goose
cannot express (a thread-local, a syscall returning a linked list) — not
convenience.

## 2. The module front

Create `<name>.goose` in the package root:

```goose
// <name> — what it is, in one line: `import goost.<name>;`.
namespace <name>;
import .libs.<name>.<name>;
```

The `namespace` decides the call sites, so pick what callers should type
(`asio::`, `beast::`, `pool::`). If the library has parts a caller may want on
their own, give each one its own root file the way `io.goose` and `net.goose`
exist for `asio`.

## 3. Tests, an example, a benchmark

- `libs/<name>/test/test_<area>.goose`, a **root file** that imports the
  package by relative path (`import goost from "../../..";`) and asserts its own
  behaviour, printing one line on success. `test/run.sh` picks up every
  `libs/*/test/test_*.goose` automatically — there is nothing to register.
- `libs/<name>/example/<something>.goose` — a runnable program. CI builds every
  example, so this is also the guard that the public surface still compiles.
- `libs/<name>/bench/` — only if the library has a claim that needs a number.
  Measure against the thing you are replacing, in the same process, in the same
  run; see [run the benchmarks](run-the-benchmarks.md).

## 4. The documentation

- `libs/<name>/README.md` — what the library is, what it does not do, and how
  to run its example.
- `docs/reference/<name>.md` — every public type and function, written by hand
  from the source. There is no generated API documentation for Goose, so this
  is the reference.
- `docs/explanation/<name>.md` — the design and the measurements, if there are
  claims worth defending.
- A row in the README's library table, and an entry in `properdocs.yml`'s nav.

## 5. Check it

```sh
./test/run.sh
./test/modules.sh
```

Both are what CI runs. `run.sh` proves the library behaves; `modules.sh` proves
it is importable — it builds every front file in the package root and every
example. If the front does not compile on its own, the library is not importable
however well its tests pass, and a new root file is covered without editing the
script.
