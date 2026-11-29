# How `libs/` is organised

The layout doc lives with the rest of the documentation:
[`docs/reference/layout.md`](../docs/reference/layout.md).

The short version: one directory per library, each owning everything about it —
its sources, its C if it has any, its tests, its examples, its benchmarks and
its README. A library is a *module* of the `goost` package, not a package of its
own, because Goose looks for a package's modules in the package root and a
program can hold only one version of a package.
