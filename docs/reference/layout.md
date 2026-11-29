# Repository layout

The repository is laid out the way Boost lays out its repositories: one package,
a `libs/` directory holding one subtree per library, and each library owning its
sources, its tests, its examples, its benchmarks and its documentation.

The package is `goost` and it provides three libraries, as the modules `asio`,
`beast` and `pool`.

```
goost/
  goost.goose          the package entry (every package has one)
  goost.build          the package sidecar: the C of the whole package
  asio.goose           the `asio` module a program imports
  beast.goose          the `beast` module a program imports
  pool.goose           the `pool` module a program imports
  io.goose net.goose buffer.goose common.goose     asio's parts, each importable alone
  http.goose websocket.goose sha1.goose            beast's parts, each importable alone
  libs/
    README.md          a signpost to this page
    asio/
      README.md
      common.goose io.goose net.goose buffer.goose  the library (Boost's include/)
      src/goost_native.c                            its C
      test/                                           test_*.goose, run by test/run.sh
      example/                                        runnable programs
      bench/                                          the Boost.Asio comparison
    beast/
      README.md
      sha1.goose http.goose websocket.goose
      test/ example/ bench/
    pool/
      README.md
      batch.goose
      test/ example/ bench/
  docs/                this documentation site
  test/run.sh          runs every test of every library
```

## The rules, and why they are not Boost's

Three things differ from Boost, all of them because of how Goose defines a
package:

* **The importable module is a file in the package root**, next to
  `goost.goose`, because Goose looks for `goost.<name>` at the package root. So
  the root holds a thin front for each entry point (`asio.goose`,
  `beast.goose`, and the per-area `io.goose`, `http.goose`, …), and each of
  those imports the implementation under `libs/<lib>/`. The root file plays
  the part of Boost's umbrella header; the code is in `libs/`.
* **One package, one sidecar.** Goose compiles a package's C from a single
  `<package>.build` at the root, so C sources are listed in `goost.build`
  rather than in a per-library build file.
* **A program has one version of a package**, and two packages cannot share a
  repository root, so these libraries cannot be separate packages in this
  repository. They are modules of `goost` instead.

## What a library directory holds

```
libs/<lib>/
  <name>.goose     the library's own files: the analog of `include/`
  src/             its C, if it has any (only asio does)
  test/            test_*.goose, root files, run by test/run.sh
  example/         runnable programs, root files
  bench/           its benchmark, including the C++ side it compares against
  README.md        what the library is, what it does, and what it does not do
```

The design notes and the measurements are in this documentation site, under
[Explanation](../explanation/asio-design.md), because they are what a reader
reads before adopting a library and they need to be searchable in one place.

Test programs are root files: they import the package with a path relative to
themselves (`import goost from "../../..";`), so they build from anywhere.

## Adding a library

Add `libs/<name>/`, a root `<name>.goose` that imports it, its tests, a
reference page in `docs/reference/`, and a row in the top-level README. If it
needs C, the sources go in `libs/<name>/src/` and `goost.build` gains a line.

Two guards in CI fail if you forget the mechanical parts: every root module must
compile when imported on its own, and every example must build. So a front file
left pointing at a module that no longer exists is a red build, not a surprise
for whoever tries the example next.
