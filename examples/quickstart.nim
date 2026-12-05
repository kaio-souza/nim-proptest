## Quickstart: passing properties, a planted bug and a custom generator.
import proptest, std/[unittest, algorithm, math]

proc splitBill(totalCents, people: int): seq[int] =
  ## Each person pays an equal share. Planted bug: the remainder is lost.
  let share = totalCents div people
  for _ in 1 .. people: result.add share

proc buggyReverse(xs: seq[int]): seq[int] =
  ## Planted bug: drops the last element when there are more than 3.
  for i in countdown(xs.high, 0): result.add xs[i]
  if xs.len > 3: result.setLen(result.len - 1)

suite "quickstart":
  test "sort is idempotent":
    forAll(xs in seq[int]):
      check xs.sorted.sorted == xs.sorted

  test "reverse twice is identity (finds the planted bug)":
    forAll(xs in seq[int]):
      check buggyReverse(buggyReverse(xs)) == xs

  test "custom generators shrink for free":
    let evens = ints(0, 10_000).filter(proc(x: int): bool = x mod 2 == 0)
    forAll(n in evens):
      check n < 100

suite "billing":
  test "splitting a bill never loses money (finds the lost cent)":
    forAll(total in ints(0, 1_000_000), people in ints(1, 20)):
      check splitBill(total, people).sum == total
