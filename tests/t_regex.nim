## Strings from regular expressions (G10) and domain generators (G11).

import std/[unittest, strutils, sets, times, uri, net]
import proptest, proptest/jsonvalues

proc minimal[T](g: Gen[T]; pred: proc(x: T): bool): string =
  ## The shrunk value of `g` for which `pred` is false. A plain `runProperty`:
  ## `forAll` does not expand inside a generic proc.
  let prop = proc(src: ChoiceSource) =
    let mark = src.beginInput()
    let x = g.generate(src)
    let stop = src.endInput(mark)
    if src.recordInputs: src.recordInput("x", x, mark, stop)
    beginBody(src)
    doAssert pred(x)
  let r = runProperty(prop, initSettings(seed = 1, cases = 300))
  doAssert r.status == psFailed
  r.failures[0].inputs[0].value

proc always[T](x: T): bool = false

suite "fromRegex":
  test "G10: generated strings have the pattern's shape":
    forAll(initSettings(seed = 1, cases = 300),
           s in fromRegex(r"^[a-c]{2}(x|yy)\d+$")):
      check s.len >= 4
      check s[0] in {'a'..'c'} and s[1] in {'a'..'c'}
      let rest = if s[2] == 'x': s[3 .. ^1] else: (check s[2 .. 3] == "yy"; s[4 .. ^1])
      check rest.len >= 1 and rest.allCharsInSet(Digits)

  test "G10: classes, escapes, negation, counted repetition":
    forAll(initSettings(seed = 2, cases = 300),
           a in fromRegex(r"[^abc]{3}"), b in fromRegex(r"\w\s\W\x41\.[-_a]{1,3}"),
           c in fromRegex(r"(?:ab|cd)*e?f{2,}"), d in fromRegex(r"(?P<n>z)(?<m>y)[]x]")):
      check a.len == 3
      for ch in a: check ch notin {'a', 'b', 'c'} and ord(ch) < 128
      check b[0] in {'a'..'z', 'A'..'Z', '0'..'9', '_'}
      check b[1] in {' ', '\t', '\n', '\r', '\f', '\v'}
      check b[2] notin {'a'..'z', 'A'..'Z', '0'..'9', '_'}
      check b[3 .. 4] == "A."
      check b.len in 6 .. 8
      for ch in b[5 .. ^1]: check ch in {'-', '_', 'a'}
      check c.endsWith("ff")
      check d in ["zy]", "zyx"]

  test "G10/S5: shrinks toward the first alternative, fewer repetitions, simple characters":
    check minimal(fromRegex(r"(cat|dog)[0-9]+"), always[string]) == "\"cat0\""
    check minimal(fromRegex(r"[x-z]{2,5}"), always[string]) == "\"xx\""
    check minimal(fromRegex(r"a.b"), always[string]) == "\"aab\""

  test "G10: unsupported syntax is rejected when the generator is built":
    for bad in [r"(a)\1", r"a(?=b)", r"(?i)a", r"a\bb", "[abc", "(ab", "ab)", "*a",
                r"[z-a]", r"\q", r"a{3,1}", r"[[:alpha:]]"]:
      expect ValueError:
        discard fromRegex(bad)

  test "G10: a literal brace is not a repetition":
    forAll(initSettings(seed = 3, cases = 50, suppress = {hcFewDistinct}),
           s in fromRegex(r"a{x}b{,2}")):
      check s == "a{x}b{,2}"

suite "domain generators":
  test "G11: date-times are UTC, in range, and shrink toward the epoch":
    let lo = dateTime(2000, mJan, 1, zone = utc())
    let hi = dateTime(2030, mDec, 31, 23, 59, 59, zone = utc())
    forAll(initSettings(seed = 1, cases = 300), d in dateTimes(lo, hi), t in Time,
           e in Duration, any in DateTime):
      check d >= lo and d <= hi
      check d.timezone == utc()
      check any.year in 1 .. 9999
      check t.toUnix in -62135596800'i64 .. 253402300799'i64
    check minimal(dateTimes(lo, hi), always[DateTime]) == "2000-01-01T00:00:00Z"
    check minimal(gen(DateTime), always[DateTime]) == "1970-01-01T00:00:00Z"
    check minimal(durations(initDuration(seconds = -5), initDuration(seconds = 5)),
                  proc(d: Duration): bool = d < initDuration(seconds = 2)) == "2 seconds"

  test "G11: network strings are valid and shrink to the shortest form":
    forAll(initSettings(seed = 2, cases = 300), ip in ipv4s(), ip6 in ipv6s(),
           host in domainNames(), mail in emails(), url in urls()):
      check parseIpAddress(ip).family == IpAddressFamily.IPv4
      check parseIpAddress(ip6).family == IpAddressFamily.IPv6
      # RFC 5952 form: lowercase groups without leading zeros, `::` at most
      # once and only for two or more zero groups (std/net's `$` also
      # compresses a single zero group, so it is not compared).
      let halves = ip6.split("::")
      check halves.len <= 2
      var groups = 0
      for h in halves:
        if h.len == 0: continue
        for g in h.split(':'):
          inc groups
          check g.len in 1 .. 4 and g.allCharsInSet(HexDigits - {'A'..'F'})
          check g == "0" or g[0] != '0'
      check (if halves.len == 1: groups == 8 else: groups <= 6)
      check host.len <= 253 and '.' in host
      for label in host.split('.'):
        check label.len in 1 .. 63
        check not label.startsWith("-") and not label.endsWith("-")
      check mail.count('@') == 1 and mail.split('@')[1].count('.') >= 1
      let u = parseUri(url)
      check u.scheme in ["http", "https"]
      check u.hostname.len > 0
    check minimal(ipv4s(), always[string]) == "\"0.0.0.0\""
    check minimal(ipv6s(), always[string]) == "\"::\""
    check minimal(domainNames(), always[string]) == "\"a.aa\""
    check minimal(emails(), always[string]) == "\"a@a.aa\""
    check minimal(urls(), always[string]) == "\"http://a.aa\""

  test "G11: JSON values round-trip through the standard library":
    var kinds: HashSet[JsonNodeKind]
    forAll(initSettings(seed = 3, cases = 300), j in JsonNode, k in jsonNodes(1)):
      kinds.incl j.kind
      check parseJson($j) == j
    check kinds == toHashSet([JNull, JBool, JInt, JFloat, JString, JArray, JObject])
    check minimal(gen(JsonNode), always[JsonNode]) == "null"
