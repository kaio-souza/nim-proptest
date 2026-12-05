## Domain generators (G11): times and network strings.
##
## Times are UTC and shrink toward the Unix epoch and whole seconds. Network
## strings are valid by construction and shrink toward the shortest form
## (`a.aa`, `a@a.aa`, `0.0.0.0`, `http://a.aa`).

import std/[times, strutils]
import choices, gen, regexgen

{.push stackTrace: off, lineTrace: off.}

# ---------------------------------------------------------------------- times

const
  minUnixSeconds = -62135596800'i64   ## 0001-01-01T00:00:00Z
  maxUnixSeconds = 253402300799'i64   ## 9999-12-31T23:59:59Z

proc drawTime(src: ChoiceSource; lo, hi: Time): Time =
  ## Seconds first, then nanoseconds: shrinks toward the epoch, whole seconds.
  let s = src.drawInt(lo.toUnix, hi.toUnix)
  let nlo = if s == lo.toUnix: lo.nanosecond else: 0
  let nhi = if s == hi.toUnix: hi.nanosecond else: 999_999_999
  initTime(s, src.drawInt(nlo, nhi))

proc arbitrary*(src: ChoiceSource; t: typedesc[Time]): Time =
  ## Any time of the years 1 to 9999.
  src.drawTime(fromUnix(minUnixSeconds), fromUnix(maxUnixSeconds))

proc arbitrary*(src: ChoiceSource; t: typedesc[DateTime]): DateTime =
  ## Any UTC date and time of the years 1 to 9999.
  src.arbitrary(Time).utc

proc arbitrary*(src: ChoiceSource; t: typedesc[Duration]): Duration =
  ## Any duration of up to 10 000 years, either sign; shrinks toward zero.
  let span = maxUnixSeconds - minUnixSeconds
  initDuration(seconds = src.drawInt(-span, span),
               nanoseconds = src.drawInt(0, 999_999_999))

proc dateTimes*(lo = fromUnix(minUnixSeconds).utc;
                hi = fromUnix(maxUnixSeconds).utc): Gen[DateTime] =
  ## UTC dates and times in `lo .. hi`; shrinks toward the value closest to
  ## the epoch, with whole seconds.
  if lo > hi: raise newException(ValueError, "dateTimes: lo > hi")
  let a = lo.toTime
  let b = hi.toTime
  newGen(proc(src: ChoiceSource): DateTime = src.drawTime(a, b).utc)

proc durations*(lo, hi: Duration): Gen[Duration] =
  ## Durations in `lo .. hi`, to the nanosecond; shrinks toward the value
  ## closest to zero.
  if lo > hi: raise newException(ValueError, "durations: lo > hi")
  newGen(proc(src: ChoiceSource): Duration =
    initDuration(nanoseconds = src.drawInt(lo.inNanoseconds, hi.inNanoseconds)))

# ------------------------------------------------------------ network strings

proc hexGroup(v: int): string =
  ## A group of an IPv6 address: lowercase hex without leading zeros.
  result = toHex(v, 4).toLowerAscii
  while result.len > 1 and result[0] == '0': result.delete(0 .. 0)

proc domainNames*(): Gen[string] =
  ## Host names: one to three labels of letters, digits and inner hyphens,
  ## then a top-level domain of 2 to 6 letters. Shrinks toward `a.aa`.
  fromRegex("([a-z0-9]([a-z0-9-]{0,14}[a-z0-9])?\\.){1,3}[a-z]{2,6}")

proc emails*(): Gen[string] =
  ## E-mail addresses: a dot-atom local part (RFC 5322 characters) at a
  ## domain name. Shrinks toward `a@a.aa`.
  let local = fromRegex("[a-z0-9!#$%&'*+/=?^_`{|}~-]{1,12}(\\.[a-z0-9!#$%&'*+/=?^_`{|}~-]{1,12}){0,2}")
  let domain = domainNames()
  newGen(proc(src: ChoiceSource): string =
    result = local.generate(src)
    result.add '@'
    result.add domain.generate(src))

proc ipv4s*(): Gen[string] =
  ## IPv4 addresses in dotted-decimal form. Shrinks toward `0.0.0.0`.
  newGen(proc(src: ChoiceSource): string =
    for i in 0 .. 3:
      if i > 0: result.add '.'
      result.add $src.drawInt(0, 255))

proc ipv6s*(): Gen[string] =
  ## IPv6 addresses: eight groups of lowercase hex digits, with the longest
  ## run of two or more zero groups written `::` (RFC 5952). Shrinks toward `::`.
  newGen(proc(src: ChoiceSource): string =
    var groups: array[8, int]
    for g in groups.mitems: g = src.drawInt(0, 0xFFFF)
    var bestStart, bestLen = -1
    var i = 0
    while i < 8:
      if groups[i] == 0:
        var j = i
        while j < 8 and groups[j] == 0: inc j
        if j - i >= 2 and j - i > bestLen:
          bestStart = i
          bestLen = j - i
        i = j
      else:
        inc i
    if bestLen < 0:
      for k in 0 .. 7:
        if k > 0: result.add ':'
        result.add hexGroup(groups[k])
    else:
      for k in 0 ..< bestStart:
        if k > 0: result.add ':'
        result.add hexGroup(groups[k])
      result.add "::"
      for k in bestStart + bestLen .. 7:
        if k > bestStart + bestLen: result.add ':'
        result.add hexGroup(groups[k]))

proc urls*(): Gen[string] =
  ## `http` and `https` URLs: a domain name, an optional port, path
  ## segments and an optional query. Shrinks toward `http://a.aa`.
  let domain = domainNames()
  let segment = fromRegex("[a-zA-Z0-9._~-]{0,10}")
  let query = fromRegex("[a-z0-9]{1,8}=[a-zA-Z0-9]{0,8}(&[a-z0-9]{1,8}=[a-zA-Z0-9]{0,8}){0,3}")
  newGen(proc(src: ChoiceSource): string =
    result = if src.drawBool(): "https://" else: "http://"
    result.add domain.generate(src)
    if src.drawBool(0.3):
      result.add ':'
      result.add $src.drawInt(1, 65535)
    var m = src.initMany(0, 5)
    while src.more(m):
      result.add '/'
      result.add segment.generate(src)
    if src.drawBool(0.3):
      result.add '?'
      result.add query.generate(src))

{.pop.}
