#!/usr/bin/env python3
"""Patch upstream cmd/dashboard/main.go for -buildmode=c-shared.

- rename main() to runDashboard() (so_export.go provides the real main
  and the exported StartNezhaDashboard entry point)
- drop flag registration/parsing: in a shared library os.Args belongs to
  the host process (e.g. python3), so -c/-db must come from the JSON
  payload instead of the command line

Fails loudly if upstream main.go no longer matches, instead of silently
producing a broken library.
"""
import sys

path = sys.argv[1]
src = open(path, encoding="utf-8").read()
orig = src

assert src.count("\nfunc main() {") == 1, "func main() not found exactly once"
src = src.replace("\nfunc main() {", "\nfunc runDashboard() {", 1)

kept = []
removed = 0
for line in src.splitlines(keepends=True):
    if "flag.BoolVar(" in line or "flag.StringVar(" in line or "flag.Parse()" in line:
        removed += 1
        continue
    kept.append(line)
src = "".join(kept)
assert removed >= 3, f"expected to remove flag lines, removed {removed}"

if '"flag"' in src and "flag." not in src:
    src = src.replace('\t"flag"\n', "", 1)
assert "flag." not in src, "flag package still referenced after patch"
assert src != orig
open(path, "w", encoding="utf-8").write(src)
print(f"patched {path}: main->runDashboard, removed {removed} flag lines")
