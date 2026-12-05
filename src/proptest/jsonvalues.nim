## JSON values (G11). Not part of `import proptest`, which stays free of
## `std/json`: `import proptest/jsonvalues`.

import std/[json, unicode]
import choices, gen

export json

{.push stackTrace: off, lineTrace: off.}

proc drawJson(src: ChoiceSource; depth: int): JsonNode =
  ## One value: the kind first (null is the simplest), then its content.
  ## Arrays and objects only while `depth > 0`, shorter when nested.
  case src.drawIndex(if depth > 0: 7 else: 5)
  of 0: result = newJNull()
  of 1: result = newJBool(src.drawBool())
  of 2: result = newJInt(src.drawInt(low(int32).int, high(int32).int))
  of 3: result = newJFloat(src.drawFloat(allowNaN = false, allowInf = false))
  of 4:
    var s = ""
    var m = src.initMany(0, 20)
    while src.more(m): s.add Rune(src.drawRune()).toUTF8
    result = newJString(s)
  of 5:
    result = newJArray()
    src.enterNested()
    defer: src.leaveNested()
    var m = src.initMany(0, 8)
    while src.more(m): result.add src.drawJson(depth - 1)
  else:
    result = newJObject()
    src.enterNested()
    defer: src.leaveNested()
    var m = src.initMany(0, 8)
    while src.more(m):
      var key = ""
      var k = src.initMany(0, 8)
      while src.more(k): key.add alphanumeric[src.drawIndex(alphanumeric.len)]
      result[key] = src.drawJson(depth - 1)

proc jsonNodes*(maxDepth = 3): Gen[JsonNode] =
  ## JSON values: `null`, booleans, integers, finite floats and Unicode
  ## strings, nested in arrays and objects up to `maxDepth` levels. Shrinks
  ## toward `null`, then simpler scalars and fewer elements.
  if maxDepth < 0: raise newException(ValueError, "jsonNodes: maxDepth < 0")
  newGen(proc(src: ChoiceSource): JsonNode = src.drawJson(maxDepth))

proc arbitrary*(src: ChoiceSource; t: typedesc[JsonNode]): JsonNode =
  ## `x in JsonNode`: values of `jsonNodes()`.
  src.drawJson(3)

{.pop.}
