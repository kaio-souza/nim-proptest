## Strings that match a regular expression (G10).
##
## `fromRegex(pattern)` parses the pattern once, when the generator is
## built, and raises `ValueError` for syntax it does not support. The whole
## string matches the pattern (`^` and `$` at its ends are accepted and
## change nothing). Shrinking: alternatives toward the first one, repetitions
## toward fewer, characters toward the simplest of their class.

import std/[strutils, algorithm]
import choices, gen

type
  RxKind = enum
    rxClass    # one character among `chars`
    rxConcat   # `items` in a row
    rxAlt      # one of `items`
    rxRepeat   # `items[0]` from `lo` to `hi` times
    rxEmpty    # nothing

  Rx = ref object
    case kind: RxKind
    of rxClass: chars: string
    of rxConcat, rxAlt, rxRepeat:
      items: seq[Rx]
      lo, hi: int
    of rxEmpty: discard

  Parser = object
    p: string
    i: int

const
  asciiAll = block:
    var s = ""
    for b in 0 .. 127: s.add char(b)
    s
  digitChars = "0123456789"
  wordChars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"
  spaceChars = " \t\n\r\f\v"

proc rank(c: char): int =
  ## Position of `c` in `charOrder`: lower is simpler.
  for i, x in charOrder:
    if x == c: return i

proc normalize(chars: set[char]): string =
  ## The characters of a class, simplest first, as the choice order.
  for c in chars: result.add c
  result.sort(proc(a, b: char): int = cmp(rank(a), rank(b)))

proc toSet(s: string): set[char] =
  for c in s: result.incl c

proc fail(ps: Parser; msg: string) {.noreturn.} =
  raise newException(ValueError, "fromRegex: " & msg & " at position " & $ps.i &
    " of " & ps.p.escape)

proc atEnd(ps: Parser): bool = ps.i >= ps.p.len
proc peek(ps: Parser): char = (if ps.i < ps.p.len: ps.p[ps.i] else: '\0')

proc hexDigit(ps: var Parser): int =
  if ps.atEnd: ps.fail("incomplete \\x escape")
  let c = ps.p[ps.i]
  inc ps.i
  case c
  of '0'..'9': ord(c) - ord('0')
  of 'a'..'f': ord(c) - ord('a') + 10
  of 'A'..'F': ord(c) - ord('A') + 10
  else: ps.fail("invalid hex digit in \\x escape")

proc escapeSet(ps: var Parser; inClass: bool): set[char] =
  ## After a backslash: the characters the escape stands for.
  if ps.atEnd: ps.fail("pattern ends with a backslash")
  let c = ps.p[ps.i]
  inc ps.i
  case c
  of 'd': toSet(digitChars)
  of 'D': toSet(asciiAll) - toSet(digitChars)
  of 'w': toSet(wordChars)
  of 'W': toSet(asciiAll) - toSet(wordChars)
  of 's': toSet(spaceChars)
  of 'S': toSet(asciiAll) - toSet(spaceChars)
  of 'n': {'\n'}
  of 't': {'\t'}
  of 'r': {'\r'}
  of 'f': {'\f'}
  of 'v': {'\v'}
  of 'a': {'\a'}
  of 'e': {'\e'}
  of '0': {'\0'}
  of 'x':
    let h = ps.hexDigit()
    {char(h * 16 + ps.hexDigit())}
  of '1'..'9':
    ps.fail("backreferences are not supported")
  of 'b', 'B', 'A', 'z', 'Z', 'G':
    if inClass and c == 'b': {'\b'}
    else: ps.fail("anchors other than ^ and $ at the ends are not supported")
  of 'p', 'P':
    ps.fail("Unicode properties are not supported")
  elif c in Letters:
    ps.fail("unknown escape \\" & c)
  else:
    {c}                      # an escaped punctuation character: itself

proc parseClass(ps: var Parser): Rx =
  ## After `[`: a character class, up to `]`.
  var negate = false
  if ps.peek == '^':
    negate = true
    inc ps.i
  var chars: set[char]
  var first = true
  while true:
    if ps.atEnd: ps.fail("unterminated character class")
    var c = ps.p[ps.i]
    if c == ']' and not first:
      inc ps.i
      break
    first = false
    if c == '[' and ps.i + 1 < ps.p.len and ps.p[ps.i + 1] == ':':
      ps.fail("POSIX classes ([:alpha:]) are not supported")
    inc ps.i
    var lo: set[char]
    if c == '\\':
      lo = ps.escapeSet(inClass = true)
    else:
      lo = {c}
    # A range `a-z`: only between two single characters.
    if ps.peek == '-' and ps.i + 1 < ps.p.len and ps.p[ps.i + 1] != ']' and card(lo) == 1:
      inc ps.i
      var hiC = ps.p[ps.i]
      inc ps.i
      var hiSet: set[char]
      if hiC == '\\': hiSet = ps.escapeSet(inClass = true)
      else: hiSet = {hiC}
      if card(hiSet) != 1: ps.fail("invalid range in character class")
      var a, b: char
      for x in lo: a = x
      for x in hiSet: b = x
      if a > b: ps.fail("range out of order in character class")
      for x in a .. b: chars.incl x
    else:
      chars = chars + lo
  if negate: chars = toSet(asciiAll) - chars
  if chars == {}: ps.fail("character class matches nothing")
  Rx(kind: rxClass, chars: normalize(chars))

proc parseAlt(ps: var Parser; depth: int): Rx

proc readCount(ps: var Parser): int =
  let start = ps.i
  while not ps.atEnd and ps.p[ps.i] in Digits: inc ps.i
  if ps.i == start: return -1
  if ps.i - start > 6: ps.fail("repetition count too large")
  parseInt(ps.p[start ..< ps.i])

proc parseBraces(ps: var Parser; lo, hi: var int): bool =
  ## At `{`: a counted repetition `{n}`, `{n,}` or `{n,m}`. Otherwise `{` is
  ## a literal character (as in PCRE), and nothing is consumed.
  let save = ps.i
  inc ps.i
  lo = ps.readCount()
  if lo < 0:
    ps.i = save
    return false
  if ps.peek == '}':
    inc ps.i
    hi = lo
    return true
  if ps.peek != ',':
    ps.i = save
    return false
  inc ps.i
  hi = ps.readCount()
  if hi < 0: hi = high(int)
  if ps.peek != '}':
    ps.i = save
    return false
  inc ps.i
  if hi < lo: ps.fail("repetition {n,m} with m < n")
  true

proc parseAtom(ps: var Parser; depth: int): Rx =
  let c = ps.p[ps.i]
  inc ps.i
  case c
  of '(':
    if ps.peek == '?':
      inc ps.i
      let k = ps.peek
      if k == ':': inc ps.i
      elif k == 'P' or (k == '<' and ps.i + 1 < ps.p.len and ps.p[ps.i + 1] notin {'=', '!'}):
        # Named group: (?P<name>...) or (?<name>...).
        while not ps.atEnd and ps.p[ps.i] != '>': inc ps.i
        if ps.atEnd: ps.fail("unterminated group name")
        inc ps.i
      elif k in {'=', '!', '<'}: ps.fail("lookaround is not supported")
      else: ps.fail("inline flags and special groups are not supported")
    let inner = ps.parseAlt(depth + 1)
    if ps.peek != ')': ps.fail("missing )")
    inc ps.i
    result = inner
  of '[': result = ps.parseClass()
  of '.': result = Rx(kind: rxClass, chars: normalize(toSet(asciiAll) - {'\n'}))
  of '\\':
    # The escape first: an object constructor allocates before evaluating its
    # fields, and an escape that raises would leak it (ARC, Nim 2.2.4).
    let chars = normalize(ps.escapeSet(inClass = false))
    result = Rx(kind: rxClass, chars: chars)
  of '*', '+', '?': ps.fail("nothing to repeat")
  of '^', '$': ps.fail("anchors other than ^ and $ at the ends are not supported")
  else: result = Rx(kind: rxClass, chars: $c)

proc parseConcat(ps: var Parser; depth: int): Rx =
  var items: seq[Rx]
  while not ps.atEnd and ps.peek notin {'|', ')'}:
    var atom = ps.parseAtom(depth)
    while not ps.atEnd:
      var lo, hi: int
      case ps.peek
      of '*': (lo, hi) = (0, high(int)); inc ps.i
      of '+': (lo, hi) = (1, high(int)); inc ps.i
      of '?': (lo, hi) = (0, 1); inc ps.i
      of '{':
        if not ps.parseBraces(lo, hi): break
      else: break
      # Lazy and possessive modifiers change matching, not the language.
      if ps.peek in {'?', '+'}: inc ps.i
      atom = Rx(kind: rxRepeat, items: @[atom], lo: lo, hi: hi)
    items.add atom
  result = Rx(kind: rxConcat, items: items)

proc parseAlt(ps: var Parser; depth: int): Rx =
  if depth > 100: ps.fail("groups nested too deeply")
  var items = @[ps.parseConcat(depth)]
  while ps.peek == '|' and not ps.atEnd:
    inc ps.i
    items.add ps.parseConcat(depth)
  result = if items.len == 1: items[0] else: Rx(kind: rxAlt, items: items)

proc parseRegex(pattern: string): Rx =
  var ps = Parser(p: pattern)
  var stop = pattern.len
  if pattern.startsWith("^"): ps.i = 1
  if pattern.len > ps.i and pattern.endsWith("$") and
     not (pattern.len >= 2 and pattern[^2] == '\\'):
    stop = pattern.len - 1
  ps.p = pattern[0 ..< stop]
  let rx = ps.parseAlt(0)
  if not ps.atEnd: ps.fail("unmatched )")
  result = rx

proc emit(src: ChoiceSource; rx: Rx; s: var string) =
  case rx.kind
  of rxEmpty: discard
  of rxClass: s.add rx.chars[src.drawIndex(rx.chars.len)]
  of rxConcat:
    for it in rx.items: emit(src, it, s)
  of rxAlt:
    emit(src, rx.items[src.drawIndex(rx.items.len)], s)
  of rxRepeat:
    var m = src.initMany(rx.lo, rx.hi)
    while src.more(m):
      emit(src, rx.items[0], s)

proc fromRegex*(pattern: string): Gen[string] =
  ## Strings that match `pattern` as a whole (G10). Supported: literals,
  ## `.`, classes `[a-z_]` and `[^...]`, `\d \w \s` and their negations,
  ## escapes (`\n`, `\x41`, `\.`), groups `(...)`, `(?:...)`, named groups,
  ## alternation `|`, and `* + ? {n} {n,} {n,m}` (lazy forms too). `.` and
  ## negated classes produce ASCII characters. Backreferences, lookaround,
  ## inline flags and anchors inside the pattern raise `ValueError`.
  let rx = parseRegex(pattern)
  newGen(proc(src: ChoiceSource): string = emit(src, rx, result))
