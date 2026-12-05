## In-body draws (C8), generated functions (C9) and the explain phase (S6).

import std/[unittest, strutils]
import proptest

proc failure(r: PropertyResult): Failure =
  check r.status == psFailed
  check r.failures.len == 1
  r.failures[0]

proc input(f: Failure; name: string): tuple[value: string, free: bool] =
  for i, (n, v) in f.inputs:
    if n == name: return (v, f.free[i])
  raise newException(KeyError, "no input " & name)

suite "in-body draws":
  test "C8: a value drawn from a bound computed in the body shrinks with the case":
    for seed in 1'u64 .. 20:
      let r = forAllResult(initSettings(seed = seed), n in ints(0, 1000), data in Draws):
        let k = data.draw(ints(0, n), "k")
        check k < 100
      let f = r.failure
      check f.input("k").value == "100"
      check f.input("n").value == "100"   # the smallest bound that allows k = 100
      check f.inputs.len == 2              # `data` itself is not printed

  test "C8: draws are named draw 1, draw 2... and accept types":
    let r = forAllResult(initSettings(seed = 3), data in Draws):
      let a = data.draw(int)
      let b = data.draw(bools())
      check not (a > 10 and b)
    let f = r.failure
    check f.inputs.len == 2
    check f.inputs[0] == ("draw 1", "11")
    check f.inputs[1] == ("draw 2", "true")

  test "C8/RL6: a generator raising inside draw is a generator error":
    let bad = newGen(proc(src: ChoiceSource): int = raise newException(ValueError, "bad gen"))
    let r = forAllResult(initSettings(seed = 1), data in Draws):
      discard data.draw(bad)
    check r.status == psGeneratorError
    check "bad gen" in r.message

  test "C8: a filter inside draw discards the case like any filter":
    let r = forAllResult(initSettings(seed = 1, cases = 20), data in Draws):
      discard data.draw(ints(0, 10).filter(proc(x: int): bool = x > 100))
    check r.status == psGaveUp

  test "C8: draws replay exactly from the seed":
    var first, second: seq[int]
    for run in 0 .. 1:
      discard forAllResult(initSettings(seed = 77, cases = 30), data in Draws):
        let v = data.draw(ints(-50, 50))
        if run == 0: first.add v else: second.add v
    check first == second
    check first.len == 30

suite "generated functions":
  test "C9: a generated function is pure and shrinks to the calls that matter":
    for seed in 1'u64 .. 10:
      let r = forAllResult(initSettings(seed = seed), f in funcs(int, ints(0, 100)),
                           xs in seq[int]):
        for x in xs: check f(x) == f(x)       # pure
        check xs.len < 2 or f(xs[0]) + f(xs[1]) < 30
      let f = r.failure
      let fv = f.input("f").value
      check fv.startsWith("{") and fv.endsWith("}")
      check fv.count(':') <= 2              # at most the two calls of the check

  test "C9: an argument removed from the case takes its drawn result along":
    # Deleting the element 1 alone shifts f(1)'s result onto f(0) and the
    # case passes; the shrinker deletes both (late spans).
    for seed in 1'u64 .. 20:
      let r = forAllResult(initSettings(seed = seed), f in funcs(int, ints(0, 100)),
                           xs in seq[int]):
        var hits = 0
        for x in xs:
          if f(x) > 50: inc hits
        check hits < 2
      let f = r.failure
      check f.input("f").value == "{0: 51}"
      check f.input("xs").value == "@[0, 0]"

  test "C9: functions find a bug that needs a specific answer":
    # `applyTwice` is wrong when f(f(x)) != f applied twice through a cache bug.
    proc applyTwice(f: proc(x: int): int; x: int): int =
      let y = f(x)
      if y == 7: y else: f(y)              # planted: skips the second call on 7
    let r = forAllResult(initSettings(seed = 5, cases = 300),
                         f in funcs(int, ints(0, 10)), x in ints(0, 10)):
      check applyTwice(f, x) == f(f(x))
    let f = r.failure
    check f.input("x").value == "0"
    check "0: 7" in f.input("f").value

  test "C9: two-argument functions and result types":
    let r = forAllResult(initSettings(seed = 2), g in funcs(int8, bool, bool)):
      check not g(1, true)
    let f = r.failure
    check f.input("g").value == "{(1, true): true}"

  test "C9: a function never called prints as such":
    let r = forAllResult(initSettings(seed = 2), f in funcs(int, int), x in int):
      check x < 5
    check r.failure.input("f").value == "{} (never called)"

suite "explain":
  test "S6: inputs whose value does not matter are marked free":
    for seed in 1'u64 .. 20:
      let r = forAllResult(initSettings(seed = seed), a in int, s in string, b in seq[int]):
        check a < 10
      let f = r.failure
      check not f.input("a").free
      check f.input("s").free
      check f.input("b").free
      check formatReport(r).contains("s = \"\"  # other values tried fail too")

  test "S6: inputs that matter together are not marked":
    for seed in 1'u64 .. 20:
      let r = forAllResult(initSettings(seed = seed), a in ints(0, 100), b in ints(0, 100)):
        check (a + b) mod 7 != 3
      let f = r.failure
      check not f.input("a").free
      check not f.input("b").free

  test "S6: small values are tried too, not only large ones":
    proc truncate(s: string; n: int): string =
      if s.len <= n: s else: s[0 ..< n - 1] & "..."
    for seed in 1'u64 .. 20:
      let r = forAllResult(initSettings(seed = seed), s in string, n in ints(1, 80)):
        check truncate(s, n).len <= n
      check not r.failure.input("s").free     # "" passes: s matters

  test "S6: an input with a single possible value is not marked":
    let r = forAllResult(initSettings(seed = 1), a in ints(0, 0), b in int):
      check b < 10
    check not r.failure.input("a").free

  test "S6/C8: draws in the body are explained too":
    let r = forAllResult(initSettings(seed = 4), data in Draws):
      let x = data.draw(int, "x")
      let y = data.draw(string, "y")
      check x < 3
    let f = r.failure
    check not f.input("x").free
    check f.input("y").free

  test "S6/K1: explain = false marks nothing and runs fewer cases":
    var withExplain, without: int
    let r1 = forAllResult(initSettings(seed = 9), a in int, s in string):
      inc withExplain
      check a < 10
    let r2 = forAllResult(initSettings(seed = 9, explain = false), a in int, s in string):
      inc without
      check a < 10
    check r1.failures[0].free == @[false, true]
    check r2.failures[0].free.len == 0 or r2.failures[0].free == @[false, false]
    check withExplain > without
    check r1.failures[0].choices == r2.failures[0].choices   # same counterexample

  test "S6/O3: the JSON report says which inputs are free":
    let r = forAllResult(initSettings(seed = 9), a in int, s in string):
      check a < 10
    let line = toJsonLine(r)
    check "\"name\":\"a\",\"value\":\"10\",\"free\":false" in line
    check "\"name\":\"s\",\"value\":\"\\\"\\\"\",\"free\":true" in line

  test "S6: stateful failures and explicit examples are not explained":
    let r = forAllResult(initSettings(seed = 1), a in int, s in string, example(50, "x")):
      check a < 10
    for f in r.failures:
      if f.source == fsExample:
        check true notin f.free
