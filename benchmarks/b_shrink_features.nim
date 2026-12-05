## PF6/PF7 for in-body draws (C8), generated functions (C9) and regex strings
## (G10): shrink executions per reference bug, gated like b_shrink.
##
## A separate program because mined constants (ADR-0012) are shared by the
## whole program: cases added to b_shrink would shift its older numbers.
## Cases run with `explain = false` so the count is shrinking alone; the
## explain phase (S6) is timed separately, for information.
##
##   b_shrink_features --check    fail if any bug needs more executions
##   b_shrink_features --update   rewrite benchmarks/baseline/shrink_features.json

import std/[os, json, monotimes, times, strformat, tables, strutils]
import ../src/proptest

type Case = tuple[name: string; run: proc(explain: bool): PropertyResult]

proc cfg(seed: uint64; explain: bool): Settings =
  initSettings(seed = seed, explain = explain)

let cases: seq[Case] = @[
  ("in-body draw from a body bound (C8)", proc(e: bool): PropertyResult =
    forAllResult(cfg(4, e), n in ints(0, 1000), data in Draws):
      let k = data.draw(ints(0, n), "k")
      check k < 100),
  ("generated function (C9)", proc(e: bool): PropertyResult =
    forAllResult(cfg(5, e), f in funcs(int, ints(0, 100)), xs in seq[int]):
      var hits = 0
      for x in xs:
        if f(x) > 50: inc hits
      check hits < 2),
  ("regex id with digit 7 (G10)", proc(e: bool): PropertyResult =
    forAllResult(cfg(8, e), id in fromRegex(r"[a-z]{1,6}-[0-9]{1,4}")):
      check '7' notin id),
]

const baselineFile = currentSourcePath().parentDir / "baseline" / "shrink_features.json"

proc main() =
  var current = initOrderedTable[string, int]()
  echo &"""{"reference bug":<36} {"executions":>10} {"time ms":>9} {"+explain":>9}  counterexample"""
  for (name, run) in cases:
    discard run(false)                 # warm-up, so both timings start equal
    let t0 = getMonoTime()
    let r = run(false)
    let ms = (getMonoTime() - t0).inMicroseconds.float / 1000.0
    let te = getMonoTime()
    discard run(true)
    let explainMs = (getMonoTime() - te).inMicroseconds.float / 1000.0 - ms
    var total = 0
    var shown: seq[string]
    for f in r.failures:
      total += f.shrinkExecutions
      for (_, v) in f.inputs: shown.add v
      for step in f.steps: shown.add step
    current[name] = total
    echo &"{name:<36} {total:>10} {ms:>9.2f} {explainMs:>9.2f}  {shown.join(\", \")}"

  let args = commandLineParams()
  if "--update" in args:
    var j = newJObject()
    for k, v in current: j[k] = %v
    createDir(baselineFile.parentDir)
    writeFile(baselineFile, j.pretty & "\n")
    echo "baseline updated: ", baselineFile
  elif "--check" in args:
    let base = parseFile(baselineFile)
    var failed = false
    for k, v in current:
      if not base.hasKey(k):
        echo "FAIL: no baseline for '", k, "' (run with --update)"
        failed = true
      elif v > base[k].getInt:
        echo &"FAIL: '{k}' needs {v} executions, baseline {base[k].getInt}"
        failed = true
    if failed: quit 1
    echo "OK: no shrinking regression against ", baselineFile.extractFilename

main()
