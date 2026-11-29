# The libraries

Boost-style subtrees: one directory per library, each owning everything about
it. The package around them is `goost`, and each library is a module of it, so
a program loads one with `import goost.asio;` or `import goost.beast;`.

```
libs/<lib>/
  <name>.goose     the library's own files: the analog of `include/`
  src/             its C, if it has any (only asio does)
  test/            test_*.goose, root files, run by test/run.sh
  example/         runnable programs, root files
  bench/           its benchmark, including the C++ side it compares against
  doc/             design and measurements
  README.md        what the library is and what it does not do
```

Three things differ from Boost, all of them because of how Goose defines a
package:

* **The importable module is a file in the package root**, next to
  `goost.goose`, because Goose looks for `goost.<name>` at the package root.
  So the root holds a thin front for each entry point (`asio.goose`,
  `beast.goose`, and the per-area `io.goose`, `http.goose`, …), and each of
  those imports the implementation under `libs/<lib>/`. The root file plays
  the part of Boost's umbrella header; the code is here.
* **One package, one sidecar.** Goose compiles a package's C from a single
  `<package>.build` at the root, so C sources are listed in `goost.build`
  rather than in a per-library build file.
* **A program has one version of a package**, and two packages cannot share a
  repository root, so these libraries cannot be separate packages in this
  repository. They are modules of `goost` instead.

Adding a library means adding `libs/<name>/`, a root `<name>.goose` that
imports it, its tests, and a row in the top-level README. If it needs C, the
sources go in `libs/<name>/src/` and `goost.build` gains a line.
