## Run loop of a property: generate, execute, shrink, re-run, report.

import std/[os, strutils, math, monotimes, times, hashes]
import prng, choices, signature, shrink, database, jsonout, watchdog

export reportFormat

export signature

type
  Verbosity* = enum
    ## What is printed (O2). `PROPTEST_VERBOSITY` sets the default.
    vQuiet = "quiet"      ## Failures only.
    vNormal = "normal"    ## Also warnings, and statistics of properties that use labels.
    vVerbose = "verbose"  ## Also every statistic, and each case's inputs.
    vDebug = "debug"      ## Also every accepted shrink step.

  Settings* = object
    ## Per-property settings (K1). Build with `initSettings`.
    name*: string          ## Property name; derives its seed. Empty: `file:line`.
    cases*: int            ## Passing cases required.
    maxSize*: int          ## Size reached by the last case.
    maxDiscardRatio*: int  ## Give up after `cases * maxDiscardRatio` discards.
    maxShrinks*: int       ## Execution budget for shrinking each failure.
    maxChoices*: int       ## Maximum choices per case (RL7).
    maxFailures*: int      ## Distinct failures kept and shrunk (RL5).
    maxSteps*: int         ## Stateful tests: maximum commands per sequence.
    verbosity*: Verbosity  ## What is printed (O2).
    swarm*: bool           ## Stateful tests: swarm testing (ADR-0012).
    edgeBias*: float       ## Share of edge-case proposals while exploring (G8).
    mineConstants*: bool   ## Integer literals of the test file as boundary hints (ADR-0012).
    deadline*: int         ## Per-case deadline in ms; 0 = off (RL8). `PROPTEST_DEADLINE`.
    timeBudget*: int       ## Exploration time budget in ms; 0 = none (PF8).
    shrinkTimeBudget*: int ## Shrinking time budget per failure in ms; 0 = none (S4).
    suppress*: set[HealthCheck] ## Health checks not to run (RL11).
    maxDepth*: int         ## Nesting depth of recursive data while exploring (ADR-0013).
    report*: string        ## JSON Lines file the result is appended to; empty = none (O3). `PROPTEST_REPORT`.
    hangTimeout*: int      ## A case running longer (ms) is reported and the process ends (RL10); 0 (default) = off. `PROPTEST_HANG_TIMEOUT`.
    explain*: bool         ## After shrinking, mark the inputs whose value does not matter (S6).
    seed*: uint64          ## Run seed; 0 uses `PROPTEST_SEED` or a random one.

  HealthCheck* = enum
    ## Early warnings with a fix (RL11); `initSettings(suppress = {...})`.
    hcLargeData        ## Many cases exceed `maxChoices`.
    hcFewDistinct      ## Far fewer distinct inputs than cases.
    hcSlowGeneration   ## Generating inputs takes most of the run time.

  PropertyStatus* = enum
    psPassed          ## Every case passed.
    psFailed          ## At least one reproducible counterexample.
    psFlaky           ## Failures did not reproduce when re-run (RL3).
    psGaveUp          ## Too many discarded cases.
    psGeneratorError  ## A generator raised (RL6).
    psInsufficientCoverage  ## Every case passed, but a `cover` requirement was not met (D2).

  FailureSource* = enum
    fsExplored   ## Found by random exploration.
    fsDatabase   ## Replayed from the failure database (R3).
    fsExample    ## An explicit `example(...)` (R4).

  Failure* = object
    signature*: Signature
    source*: FailureSource
    choices*: seq[uint64]      ## Minimal choice sequence.
    message*: string
    stackTrace*: string
    inputs*: seq[tuple[name, value: string]]
    free*: seq[bool]           ## Per input: other values of it fail the same way (S6).
    steps*: seq[string]        ## Stateful tests: the failing sequence as Nim calls.
    machine*: string           ## Stateful tests: the machine name.
    shrinkExecutions*: int
    shrinkStopped*: bool       ## Shrinking hit its time budget: best counterexample so far (S4).
    flaky*: bool
    spans: seq[Span]
    inputSpans: seq[InputSpan]
    exampleIndex: int

  PropertyResult* = object
    name*: string
    status*: PropertyStatus
    runSeed*: uint64
    casesRun*: int
    discarded*: int
    firstFailureAt*: int       ## Case number (1-based, discards included) of the first failure; 0 if none.
    filterDiscards*: int
    overruns*: int
    failures*: seq[Failure]
    message*: string           ## Details for `psGaveUp`, `psGeneratorError`, `psInsufficientCoverage`.
    labels*: seq[LabelStat]    ## `classify`/`cover`/`label` counts, and stateful statistics (D1).
    labeledCases*: int         ## Cases the label percentages refer to (discards excluded).
    lengthHist*: array[8, int] ## Stateful: sequence lengths 0, 1, 2-3, 4-7, ... 64+.
    warnings*: seq[string]     ## Health checks and coverage notes (RL11, O4).
    targets*: seq[tuple[label: string, best: float]] ## Best `target` score per name (ADR-0016).
    verbosity*: Verbosity

  PropertyProc* = proc(src: ChoiceSource) {.closure.}
    ## Generates the inputs and runs the body once.

  Outcome = enum
    ocPass, ocDiscard, ocOverrun, ocFail, ocGenError

  CaseResult = object
    outcome: Outcome
    filter: bool
    signature: Signature
    message: string
    stackTrace: string

proc envInt(name: string; default: int): int =
  let v = getEnv(name).strip
  if v.len == 0: return default
  try: parseInt(v)
  except ValueError: raise newException(ValueError, name & " is not an integer: " & v)

proc envVerbosity(): Verbosity =
  let v = getEnv("PROPTEST_VERBOSITY").strip.toLowerAscii
  if v.len == 0: return vNormal
  for x in Verbosity:
    if $x == v: return x
  raise newException(ValueError, "PROPTEST_VERBOSITY must be quiet, normal, verbose or debug: " & v)

proc initSettings*(name = "";
                   cases = envInt("PROPTEST_CASES", 100);
                   maxSize = 100;
                   maxDiscardRatio = 10;
                   maxShrinks = envInt("PROPTEST_MAX_SHRINKS", 2000);
                   maxChoices = defaultMaxChoices;
                   maxFailures = 3;
                   maxSteps = 50;
                   verbosity = envVerbosity();
                   swarm = true;
                   edgeBias = defaultEdgeBias;
                   mineConstants = true;
                   deadline = envInt("PROPTEST_DEADLINE", 0);
                   timeBudget = envInt("PROPTEST_TIME_BUDGET", 0);
                   shrinkTimeBudget = 0;
                   suppress: set[HealthCheck] = {};
                   maxDepth = defaultMaxDepth;
                   report = getEnv("PROPTEST_REPORT");
                   hangTimeout = envInt("PROPTEST_HANG_TIMEOUT", 0);
                   explain = true;
                   seed = 0'u64): Settings =
  ## Defaults can be changed globally with environment variables (K2):
  ## `PROPTEST_CASES`, `PROPTEST_MAX_SHRINKS`, `PROPTEST_SEED`,
  ## `PROPTEST_REPORT`, ...
  Settings(name: name, cases: cases, maxSize: maxSize, maxDiscardRatio: maxDiscardRatio,
           maxShrinks: maxShrinks, maxChoices: maxChoices, maxFailures: maxFailures,
           maxSteps: maxSteps, verbosity: verbosity, swarm: swarm,
           edgeBias: edgeBias, mineConstants: mineConstants,
           deadline: deadline, timeBudget: timeBudget,
           shrinkTimeBudget: shrinkTimeBudget, suppress: suppress, maxDepth: maxDepth,
           report: report, hangTimeout: hangTimeout, explain: explain, seed: seed)

proc validate*(s: Settings) =
  ## Raises `ValueError` describing the first invalid setting (K3).
  template req(cond: bool; msg: string) =
    if not cond: raise newException(ValueError, "invalid proptest settings: " & msg)
  req s.cases >= 1, "cases must be >= 1"
  req s.maxSize >= 0, "maxSize must be >= 0"
  req s.maxDiscardRatio >= 0, "maxDiscardRatio must be >= 0"
  req s.maxShrinks >= 0, "maxShrinks must be >= 0"
  req s.maxChoices >= 1, "maxChoices must be >= 1"
  req s.maxFailures >= 1, "maxFailures must be >= 1"
  req s.maxSteps >= 1, "maxSteps must be >= 1"
  req s.edgeBias >= 0.0 and s.edgeBias <= 1.0, "edgeBias must be in 0.0 .. 1.0"
  req s.deadline >= 0, "deadline must be >= 0 (ms; 0 disables it)"
  req s.maxDepth >= 0, "maxDepth must be >= 0"
  req s.timeBudget >= 0, "timeBudget must be >= 0 (ms; 0 means none)"
  req s.shrinkTimeBudget >= 0, "shrinkTimeBudget must be >= 0 (ms; 0 means none)"
  req s.hangTimeout >= 0, "hangTimeout must be >= 0 (ms; 0 disables the watchdog)"

proc passed*(r: PropertyResult): bool {.inline.} = r.status == psPassed

proc wilsonUpper*(hits, n: int; z = 1.96): float =
  ## Upper bound of the Wilson score interval for a proportion: `cover` fails
  ## only when even this bound is below the requirement (ADR-0012).
  if n == 0: return 1.0
  let p = hits / n
  let nf = n.float
  let z2 = z * z
  (p + z2 / (2 * nf) + z * sqrt(p * (1 - p) / nf + z2 / (4 * nf * nf))) / (1 + z2 / nf)

proc checkCoverage(r: var PropertyResult) =
  ## D2: fail confidently-low `cover` requirements; note the uncertain ones.
  let n = r.labeledCases
  for st in r.labels:
    if st.kind != lkCover: continue
    let observed = if n == 0: 0.0 else: 100.0 * st.cases.float / n.float
    if observed >= st.required: continue
    let line = "cover '" & st.name & "': " & formatFloat(observed, ffDecimal, 1) &
      "% of " & $n & " cases, " & formatFloat(st.required, ffDecimal, 1) & "% required"
    if 100.0 * wilsonUpper(st.cases, n) < st.required:
      if r.status == psPassed: r.status = psInsufficientCoverage
      if r.message.len > 0: r.message.add "\n"
      r.message.add line
    else:
      r.warnings.add line & " (too few cases to be sure; raise `cases`)"


# ----------------------------------------------------------------- execution

# The run loop executes once per case and per shrink step: no stack or line
# traces in its own frames. A failure's stack trace is captured when the
# exception is raised, from the frames of the property and the code under
# test, which keep theirs (library frames are skipped by signatures anyway).
{.push stackTrace: off, lineTrace: off.}

proc classify(src: ChoiceSource; e: ref Exception; r: var CaseResult) =
  if src.phase == cpGenerate:
    r.outcome = ocGenError
    r.message = "[" & $e.name & "] " & e.msg
  else:
    r.outcome = ocFail
    r.signature = signatureOf(e)
    r.message = e.msg
    if src.recordInputs:
      r.stackTrace = e.getStackTrace()

proc execute(prop: PropertyProc; src: ChoiceSource; limitNs = 0'i64;
             property = ""): CaseResult =
  let t0 = if limitNs > 0: getMonoTime() else: MonoTime()
  try:
    prop(src)
    result.outcome = ocPass
  except FilterExhausted:
    result.outcome = ocDiscard
    result.filter = true
  except DiscardCase:
    result.outcome = ocDiscard
  except Overrun:
    result.outcome = ocOverrun
  except CatchableError as e:
    classify(src, e, result)
  except Defect as e:
    # Not reachable with --panics:on (A7): the process ends instead.
    classify(src, e, result)
  if src.recordInputs: src.finishInputs()
  if limitNs > 0 and result.outcome in {ocPass, ocDiscard}:
    # RL8: a case that returned, but too late, is a failure of its own kind.
    let took = (getMonoTime() - t0).inNanoseconds
    if took > limitNs:
      result.outcome = ocFail
      result.filter = false
      result.signature = Signature(kind: "DeadlineExceeded", location: property)
      result.message = "case took " & formatFloat(took.float / 1e6, ffDecimal, 1) &
        " ms; deadline " & formatFloat(limitNs.float / 1e6, ffDecimal, 1) & " ms"

proc echoCase(name: string; n: int; outcome: Outcome; src: ChoiceSource) =
  ## `verbose`: one line per case (O2).
  var parts: seq[string]
  for (k, v) in src.inputs: parts.add k & " = " & v
  if src.steps.len > 0: parts.add src.steps.join("; ")
  let what = case outcome
    of ocPass: "passed"
    of ocDiscard: "discarded"
    of ocOverrun: "too large"
    of ocFail: "FAILED"
    of ocGenError: "generator error"
  echo "  [", name, "] case ", n, " ", what, ": ", parts.join(", ")

proc sizeFor(s: Settings; attempt: int): int {.inline.} =
  ## Sizes grow from 0 to `maxSize` over the run: simple cases first. Every
  ## attempt counts, discarded ones included, so a property that discards
  ## small inputs (`assume(xs.len > 30)`) still reaches larger ones.
  if s.cases <= 1: s.maxSize
  else: min(s.maxSize, (s.maxSize * attempt) div (s.cases - 1))

# --------------------------------------------------------- JSON report (O3)

proc statusName(s: PropertyStatus): string =
  case s
  of psPassed: "passed"
  of psFailed: "failed"
  of psFlaky: "flaky"
  of psGaveUp: "gaveUp"
  of psGeneratorError: "generatorError"
  of psInsufficientCoverage: "insufficientCoverage"

proc toJsonLine*(r: PropertyResult; durationMs = 0.0): string =
  ## One property result as a single line of JSON (O3). The seed is a string:
  ## it does not fit the 53-bit integers of many JSON readers.
  result = "{"
  result.addJson("format", reportFormat); result.add ','
  result.addJson("name", r.name); result.add ','
  result.addJson("status", statusName(r.status)); result.add ','
  result.addJson("passed", r.status == psPassed); result.add ','
  result.addJson("seed", $r.runSeed); result.add ','
  result.addJson("program", getAppFilename()); result.add ','
  result.addJson("replay", "PROPTEST_SEED=" & $r.runSeed & " " & getAppFilename()); result.add ','
  result.addJson("casesPassed", r.casesRun); result.add ','
  result.addJson("discarded", r.discarded); result.add ','
  result.addJson("firstFailureAt", r.firstFailureAt); result.add ','
  result.addJson("durationMs", round(durationMs, 3)); result.add ','
  result.addJson("message", r.message); result.add ','
  result.add "\"failures\":["
  for i, f in r.failures:
    if i > 0: result.add ','
    result.add '{'
    result.addJson("kind", f.signature.kind); result.add ','
    result.addJson("location", f.signature.location); result.add ','
    result.addJson("message", f.message); result.add ','
    result.addJson("source", (case f.source
      of fsExplored: "explored"
      of fsDatabase: "database"
      of fsExample: "example")); result.add ','
    result.addJson("flaky", f.flaky); result.add ','
    result.addJson("choices", f.choices.len); result.add ','
    result.addJson("shrinkExecutions", f.shrinkExecutions); result.add ','
    result.addJson("shrinkStopped", f.shrinkStopped); result.add ','
    result.add "\"inputs\":["
    for j, (name, value) in f.inputs:
      if j > 0: result.add ','
      result.add '{'
      result.addJson("name", name); result.add ','
      result.addJson("value", value); result.add ','
      result.addJson("free", j < f.free.len and f.free[j])
      result.add '}'
    result.add "],"
    result.addJson("machine", f.machine); result.add ','
    result.addJson("steps", f.steps); result.add ','
    result.addJson("stackTrace", f.stackTrace)
    result.add '}'
  result.add "],"
  result.addJson("labeledCases", r.labeledCases); result.add ','
  result.add "\"labels\":["
  for i, st in r.labels:
    if i > 0: result.add ','
    result.add '{'
    result.addJson("name", st.name); result.add ','
    result.addJson("kind", (case st.kind
      of lkClassify: "classify"
      of lkCover: "cover"
      of lkLabel: "label"
      of lkCommand: "command"
      of lkDisabled: "preconditionFalse")); result.add ','
    result.addJson("cases", st.cases); result.add ','
    result.addJson("events", st.events)
    if st.kind == lkCover:
      result.add ','
      result.addJson("required", st.required)
    result.add '}'
  result.add "],"
  result.add "\"targets\":["
  for i, t in r.targets:
    if i > 0: result.add ','
    result.add '{'
    result.addJson("label", t.label); result.add ','
    result.addJson("best", t.best)
    result.add '}'
  result.add "],"
  result.addJson("warnings", r.warnings)
  result.add '}'

proc appendReport*(path: string; r: PropertyResult; durationMs = 0.0) =
  ## Appends `r` to the JSON Lines file `path`, creating it and its directory.
  ## One write per line, so runs of several test programs share the file.
  appendJsonLine(path, toJsonLine(r, durationMs))

# -------------------------------------------------------------------- engine

type
  Run = object
    ## State shared by the phases of one `runProperty` call.
    prop: PropertyProc
    examples: seq[PropertyProc]
    settings: Settings
    src: ChoiceSource
    deadlineNs: int64      # shrinking and re-runs
    started: MonoTime      # the time budget (PF8) counts from before the replays
    caseNumber: int
    failingCases: int
    kept: seq[DbEntry]     # saved entries still worth keeping (R3)

proc hasSignature(failures: openArray[Failure]; s: Signature): bool =
  for f in failures:
    if f.signature == s: return true

proc noteFailure(run: var Run; res: var PropertyResult; r: CaseResult;
                 how: FailureSource; index = -1) =
  inc run.failingCases
  if res.firstFailureAt == 0: res.firstFailureAt = run.caseNumber
  if not res.failures.hasSignature(r.signature):
    res.failures.add Failure(signature: r.signature, choices: run.src.choices,
                             message: r.message, spans: run.src.spans,
                             source: how, exampleIndex: index)

proc saveFailures(run: Run; res: PropertyResult; dbKey: string) =
  ## Saves what failed (reproduced) and what is still being re-checked.
  if dbKey.len == 0: return
  var entries = run.kept
  if res.status == psFailed:
    for f in res.failures:
      if f.source != fsExample and not f.flaky:
        var dup = false
        for e in entries:
          if e.choices == f.choices: dup = true
        if not dup: entries.add DbEntry(passes: 0, choices: f.choices)
  saveEntries(dbKey, entries)

proc replayKnown(run: var Run; res: var PropertyResult; dbKey: string) =
  ## 0. Explicit examples, then saved failures, before any random case.
  let src = run.src
  for i, ex in run.examples:
    src.startReplay([], run.settings.maxSize)
    inc run.caseNumber
    src.recordInputs = true          # rare cases: inputs for the watchdog
    caseStarted(waExample, run.caseNumber)
    let r = execute(ex, src, run.deadlineNs, run.settings.name)
    if r.outcome == ocFail: run.noteFailure(res, r, fsExample, i)
  for e in loadEntries(dbKey):
    src.startReplay(e.choices, run.settings.maxSize)
    inc run.caseNumber
    src.recordInputs = true          # rare cases: inputs for the watchdog
    caseStarted(if e.passes == hungMark: waSavedHang else: waSaved, run.caseNumber)
    let r = execute(run.prop, src, run.deadlineNs, run.settings.name)
    case r.outcome
    of ocFail:
      run.noteFailure(res, r, fsDatabase)
    of ocPass:
      if e.passes + 1 < dbPassesToForget:
        run.kept.add DbEntry(passes: e.passes + 1, choices: e.choices)
    of ocDiscard, ocOverrun, ocGenError:
      discard              # no longer fits the generators: forgotten (RL12)

proc explore(run: var Run; res: var PropertyResult): bool =
  ## 1. Explores `cases` cases (passing or failing), unless too many are
  ## discarded. After a failure, exploration goes on to look for other
  ## distinct bugs (RL5) and stops once `maxFailures` are known.
  ## Returns false when the run ends here (gave up, generator error).
  let settings = run.settings
  let src = run.src
  let maxDiscards = settings.cases * settings.maxDiscardRatio
  let verbose = settings.verbosity >= vVerbose
  # RL8: 1.25 x the deadline while exploring, so a case just over it does not
  # turn into a flaky report; shrinking and re-runs use the deadline itself.
  let exploreLimit = run.deadlineNs + run.deadlineNs div 4
  let started = run.started
  let budgetNs = int64(settings.timeBudget) * 1_000_000
  # Health checks (RL11): distinct inputs, and generation time on 1 case in 8.
  # Up to 64 distinct input hashes in a fixed array: no allocation, and
  # "few distinct inputs" only matters below that.
  var seenHashes: array[64, Hash]
  var nSeen = 0
  var manyDistinct = false
  var timedNs = 0'i64
  var bests: seq[tuple[label: string, score: float, choices: seq[uint64]]]
  var nextTarget = 0
  while res.casesRun + run.failingCases < settings.cases and
        res.failures.len < settings.maxFailures:
    if budgetNs > 0 and (getMonoTime() - started).inNanoseconds > budgetNs:
      # PF8: stop gracefully and say so.
      res.warnings.add "time budget of " & $settings.timeBudget & " ms reached after " &
        $(res.casesRun + run.failingCases) & " of " & $settings.cases & " cases"
      break
    let size = sizeFor(settings, res.casesRun + run.failingCases + res.discarded)
    # Targeted exploration (ADR-0016): once half of the cases ran, every
    # other case starts from a prefix (at least half) of the best case of a
    # `target` name, in turn, and explores from there.
    let attempt = res.casesRun + run.failingCases + res.discarded
    if bests.len > 0 and 2 * attempt >= settings.cases and (attempt and 1) == 1:
      let b = addr bests[nextTarget mod bests.len]
      inc nextTarget
      let n = b.choices.len
      let keep = if n <= 1: n else: n div 2 + int(src.nextRandom() mod uint64(n - n div 2))
      src.startExtend(b.choices, keep, size)
    else:
      src.startRandom(size)
    inc run.caseNumber
    src.recordInputs = verbose
    src.timing = (run.caseNumber and 7) == 0 and hcSlowGeneration notin settings.suppress
    let t0 = if src.timing: getMonoTime() else: MonoTime()
    caseStarted(waExploring, run.caseNumber)
    let r = execute(run.prop, src, exploreLimit, settings.name)
    if src.timing: timedNs += (getMonoTime() - t0).inNanoseconds
    if r.outcome == ocPass and not manyDistinct and hcFewDistinct notin settings.suppress:
      let h = src.choicesHash
      var known = false
      for k in 0 ..< nSeen:
        if seenHashes[k] == h:
          known = true
          break
      if not known:
        if nSeen == seenHashes.len: manyDistinct = true
        else:
          seenHashes[nSeen] = h
          inc nSeen
    if verbose: echoCase(settings.name, run.caseNumber, r.outcome, src)
    case r.outcome
    of ocPass:
      inc res.casesRun
      # Keep the best case per `target` name; copying only on improvement.
      for (label, score) in src.caseTargets:
        var found = false
        for b in bests.mitems:
          if b.label == label:
            found = true
            if score > b.score:
              b.score = score
              b.choices = src.choices
        if not found:
          bests.add (label, score, src.choices)
    of ocDiscard, ocOverrun:
      src.discardLabels()
      inc res.discarded
      if r.filter: inc res.filterDiscards
      if r.outcome == ocOverrun: inc res.overruns
      if res.discarded > maxDiscards:
        res.status = psGaveUp
        res.message = "gave up after " & $res.casesRun & " passing cases: " &
          $res.discarded & " cases discarded (" & $res.filterDiscards &
          " by filters, " & $res.overruns & " too large)"
        if res.filterDiscards * 2 > res.discarded:
          res.message.add ". Most discards come from `filter` or `uniqueSeqs` rejecting " &
            "values: generate valid values directly, or widen the generator."
        return false
    of ocGenError:
      res.status = psGeneratorError
      res.message = "a generator raised: " & r.message
      return false
    of ocFail:
      run.noteFailure(res, r, fsExplored)

  # Health check warnings (RL11).
  let explored = res.casesRun + run.failingCases
  if hcLargeData notin settings.suppress and res.overruns * 10 > explored + res.discarded and
     res.overruns > 0:
    res.warnings.add $res.overruns & " cases needed more than maxChoices (" &
      $settings.maxChoices & ") choices and were skipped: bound collection sizes " &
      "(`seqs(g, maxLen = ...)`) or raise maxChoices"
  if hcFewDistinct notin settings.suppress and res.casesRun >= 50 and not manyDistinct and
     nSeen * 10 < res.casesRun:
    res.warnings.add "only " & $nSeen & " distinct inputs in " & $res.casesRun &
      " passing cases: the input space is small, so a plain loop over it would be exhaustive"
  if hcSlowGeneration notin settings.suppress and timedNs > 50_000_000 and
     src.genNs * 10 > timedNs * 8:
    res.warnings.add "generating inputs takes " & $(src.genNs * 100 div timedNs) &
      "% of the run time: prefer constructive generators to `filter`, or smaller sizes"
  res.labels = src.labelStats
  for b in bests: res.targets.add (b.label, b.score)
  res.labeledCases = res.casesRun + run.failingCases
  res.lengthHist = src.lengthHist
  true

proc shrinkAll(run: var Run; res: var PropertyResult) =
  ## 2. Shrinks every distinct failure (RL4, RL5). Failures found while
  ## shrinking another one are queued and shrunk in turn. Explicit examples
  ## are not shrunk: their values are fixed, they draw no choices.
  let settings = run.settings
  let src = run.src
  let prop = run.prop
  let deadlineNs = run.deadlineNs
  let caseNumber = run.caseNumber
  var failures = move res.failures
  var idx = 0
  while idx < failures.len:
    if failures[idx].source == fsExample:
      inc idx
      continue
    let target = failures[idx].signature
    let probe: Probe = proc(candidate: seq[uint64]; used: var seq[uint64];
                            spans: var seq[Span]): bool =
      src.startReplay(candidate, settings.maxSize)
      caseStarted(waShrinking, caseNumber)
      let r = execute(prop, src, deadlineNs, settings.name)
      if r.outcome != ocFail: return false
      used = src.choices
      spans = src.spans
      if r.signature == target:
        if settings.verbosity >= vDebug:
          echo "  [", settings.name, "] shrink: ", candidate.len, " choices still fail"
        return true
      if failures.len < settings.maxFailures and not failures.hasSignature(r.signature):
        failures.add Failure(signature: r.signature, choices: used, message: r.message,
                             spans: spans)
    var sh = initShrinker(failures[idx].choices, settings.maxShrinks, probe,
                          failures[idx].spans, settings.shrinkTimeBudget)
    sh.lateOf = proc(): seq[Span] = src.lateSpans
    sh.shrink()
    failures[idx].shrinkStopped = sh.timedOut
    failures[idx].choices = sh.best
    failures[idx].shrinkExecutions = sh.executions
    inc idx
  res.failures = move failures

proc rerunMinimal(run: var Run; res: var PropertyResult) =
  ## 3. Re-runs each minimal sequence twice: records inputs and detects
  ## flakiness (RL3). Two runs catch properties that alternate.
  let src = run.src
  var anyReal = false
  for f in res.failures.mitems:
    var reproduced = true
    let body = if f.source == fsExample: run.examples[f.exampleIndex] else: run.prop
    for attempt in 0 .. 1:
      src.startReplay(f.choices, run.settings.maxSize)
      src.recordInputs = attempt == 1
      caseStarted(waRerunning, run.caseNumber)
      let r = execute(body, src, run.deadlineNs, run.settings.name)
      if r.outcome == ocFail and r.signature == f.signature:
        if attempt == 1:
          f.message = r.message
          f.stackTrace = r.stackTrace
      else:
        reproduced = false
    f.inputs = src.inputs
    f.inputSpans = src.inputSpans
    f.steps = src.steps
    f.machine = src.machine
    if reproduced: anyReal = true
    else: f.flaky = true
  res.status = if anyReal: psFailed else: psFlaky

const explainTries = 8
  ## Variations of one input that must all fail for it to be marked free.

proc explainFailures(run: var Run; res: var PropertyResult) =
  ## 4. Explain (S6): for each input of a minimal failure, draws it afresh
  ## `explainTries` times (its simplest value, then random values at sizes
  ## up to `maxSize`), while every other
  ## choice is replayed. When every variation fails with the same signature
  ## (and at least one changed the input), the input is marked free: the
  ## values tried for it do not matter to this failure.
  if not run.settings.explain: return
  let src = run.src
  for f in res.failures.mitems:
    f.free = newSeq[bool](f.inputs.len)
    if f.flaky or f.source == fsExample or f.machine.len > 0: continue
    for k, sp in f.inputSpans:
      if sp.stop <= sp.start or k >= f.free.len: continue
      # Free only if some variation actually changed the input: an input
      # with a single possible value says nothing.
      var allFail = true
      var changed = false
      for t in 0 ..< explainTries:
        # The first variation is the input's simplest value (all zeros: an
        # empty string, 0); the others are random, at sizes up to maxSize.
        src.startReplay(f.choices, run.settings.maxSize * t div (explainTries - 1))
        src.explainInput(sp.ordinal, sp.stop, simplest = t == 0)
        caseStarted(waExplaining, run.caseNumber)
        let r = execute(run.prop, src, run.deadlineNs, run.settings.name)
        if r.outcome != ocFail or r.signature != f.signature:
          allFail = false
          break
        if not changed and src.choices != f.choices: changed = true
      f.free[k] = allFail and changed

proc runProperty*(prop: PropertyProc; settings: Settings; dbKey = "";
                  examples: seq[PropertyProc] = @[]): PropertyResult =
  ## Runs a property and returns its result. Never raises for failures of the
  ## property itself; raises `ValueError` for invalid settings. Explicit
  ## `examples` run first (R4), then the failures saved under `dbKey` in the
  ## failure database (R3, ADR-0014), then random cases.
  validate(settings)
  let rs = if settings.seed != 0: settings.seed else: runSeed()
  writeBreadcrumb(rs)
  result = PropertyResult(name: settings.name, runSeed: rs, verbosity: settings.verbosity)
  let runStarted = getMonoTime()
  defer:
    if settings.report.len > 0:
      appendReport(settings.report, result,
                   (getMonoTime() - runStarted).inNanoseconds.float / 1e6)
  let src = newChoiceSource(deriveSeed(rs, settings.name), settings.maxChoices,
                            settings.edgeBias)
  # RL10: a case that never returns is reported by the watchdog thread.
  let watching = armWatchdog(settings.name, dbKey, rs, settings.hangTimeout, src,
                             "PROPTEST_SEED=" & $rs & " " & getAppFilename(), settings.report)
  defer:
    if watching: disarmWatchdog()
  if not settings.mineConstants: src.useHints([])   # locks the hints empty
  src.maxDepth = settings.maxDepth
  var run = Run(prop: prop, examples: examples, settings: settings, src: src,
                deadlineNs: int64(settings.deadline) * 1_000_000, started: getMonoTime())
  defer: run.saveFailures(result, dbKey)

  run.replayKnown(result, dbKey)
  if not run.explore(result): return
  if result.failures.len == 0:
    result.status = psPassed
    result.checkCoverage()
    return
  run.shrinkAll(result)
  run.rerunMinimal(result)
  run.explainFailures(result)

{.pop.}
