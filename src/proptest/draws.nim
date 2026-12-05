## Values drawn while the body runs (C8) and generated functions (C9).
##
## Both draw from the case's `ChoiceSource` after the inputs: their choices
## are recorded like any other, so they shrink and replay with the case.

import choices, gen, assertions

{.push stackTrace: off, lineTrace: off.}

# ------------------------------------------------------------ recorded inputs

proc recordInput*[T](src: ChoiceSource; name: string; x: T;
                     mark: tuple[ordinal, start: int]; stop: int) =
  ## Records an input for the report, with the choices that made it (the
  ## explain phase varies them, S6). Called only when `src.recordInputs`.
  mixin show
  src.inputs.add (name, show(x))
  src.inputSpans.add (mark.ordinal, mark.start, stop)
  when T is proc and compiles(rawEnv(x)):
    # A generated function prints the calls it answered: known after the case.
    let render = src.renderOf(rawEnv(x))
    if render != nil:
      src.inputs[^1].value = render()
      src.addLateInput(render)

# ------------------------------------------------------------- in-body draws

type
  Draws* = object
    ## Draws values while the body runs (C8): `forAll(n in ints(0, 9),
    ## data in Draws)`, then `data.draw(ints(0, n))`. Each value is a choice
    ## of the case: it shrinks and replays with the inputs, and the report
    ## lists it as `draw 1`, `draw 2`... (or by the name given).
    src: ChoiceSource

proc arbitrary*(src: ChoiceSource; t: typedesc[Draws]): Draws =
  ## `data in Draws`: no choice; values come from `draw` in the body.
  Draws(src: src)

proc draws*(): Gen[Draws] =
  ## The generator behind `data in Draws`, as a value.
  newGen(proc(src: ChoiceSource): Draws = Draws(src: src))

proc recordInput*(src: ChoiceSource; name: string; x: Draws;
                  mark: tuple[ordinal, start: int]; stop: int) =
  ## The `Draws` variable itself is not printed: its draws are.
  discard

proc drawNow[T, G](d: Draws; g: G; name: string): T =
  let src = d.src
  if src.isNil:
    raise newException(ValueError, "draw: this Draws value is not from a forAll case")
  let mark = src.beginInput()
  # A generator that raises is a generator error, even inside the body (RL6).
  let phase = src.phase
  src.phase = cpGenerate
  result = src.drawFrom(g)
  src.phase = phase
  let stop = src.endInput(mark)
  inc src.drawCount
  if src.recordInputs:
    src.recordInput(if name.len > 0: name else: "draw " & $src.drawCount,
                    result, mark, stop)

proc draw*[T](d: Draws; g: Gen[T]; name = ""): T =
  ## A value from `g`, drawn now. `name` labels it in the report.
  drawNow[T, Gen[T]](d, g, name)

proc draw*[T](d: Draws; t: typedesc[T]; name = ""): T =
  ## A value of type `T` (its type-inferred generator), drawn now.
  drawNow[T, TypeGen[T]](d, TypeGen[T](), name)

# --------------------------------------------------------- generated functions

type
  FuncMemo[A, B] = ref object
    args: seq[A]
    results: seq[B]

proc renderMemo[A, B](memo: FuncMemo[A, B]): string =
  mixin show
  if memo.args.len == 0: return "{} (never called)"
  result = "{"
  for i in 0 ..< memo.args.len:
    if i > 0: result.add ", "
    when A is tuple:
      var parts = ""
      for f in memo.args[i].fields:
        if parts.len > 0: parts.add ", "
        parts.add show(f)
      result.add "(" & parts & ")"
    else:
      result.add show(memo.args[i])
    result.add ": " & show(memo.results[i])
  result.add "}"

proc renderer[A, B](memo: FuncMemo[A, B]): proc(): string {.closure.} =
  ## In a proc of its own: closures made in one scope share one environment,
  ## and this one must not hold the choice source, which holds it (a cycle
  ## that ARC never frees).
  result = proc(): string = renderMemo(memo)

proc answer[A, B](src: ChoiceSource; memo: FuncMemo[A, B]; results: Gen[B]; x: A): B =
  ## The result for `x`: the same as before for an argument already seen,
  ## otherwise drawn now from `results` (and remembered).
  for i in 0 ..< memo.args.len:
    if memo.args[i] == x: return memo.results[i]
  let phase = src.phase
  src.phase = cpGenerate
  let start = src.choiceCount
  result = results.generate(src)
  src.addLateSpan(start, src.choiceCount)
  src.phase = phase
  memo.args.add x
  memo.results.add result

proc funcs*[A, B](arg: typedesc[A]; results: Gen[B]): Gen[proc(x: A): B {.closure.}] =
  ## Functions from `A` to `B` (C9): pure (the same argument gives the same
  ## result) and lazy (each new argument draws its result from `results`
  ## when it is first passed). The report prints the calls the property
  ## made, `{argument: result, ...}`; results shrink toward the simplest
  ## value of `results`. Call the function only during its case.
  newGen(proc(src: ChoiceSource): proc(x: A): B {.closure.} =
    let memo = FuncMemo[A, B]()
    result = proc(x: A): B = answer(src, memo, results, x)
    if src.recordInputs:
      src.registerFunc(rawEnv(result), renderer(memo)))

proc funcs*[A, B](arg: typedesc[A]; res: typedesc[B]): Gen[proc(x: A): B {.closure.}] =
  ## Functions from `A` to `B`, results from the type-inferred generator of `B`.
  funcs(A, gen(B))

proc funcs*[A1, A2, B](arg1: typedesc[A1]; arg2: typedesc[A2];
                       results: Gen[B]): Gen[proc(x: A1; y: A2): B {.closure.}] =
  ## Functions of two arguments, as `funcs(A, results)`.
  newGen(proc(src: ChoiceSource): proc(x: A1; y: A2): B {.closure.} =
    let memo = FuncMemo[(A1, A2), B]()
    result = proc(x: A1; y: A2): B = answer(src, memo, results, (x, y))
    if src.recordInputs:
      src.registerFunc(rawEnv(result), renderer(memo)))

proc funcs*[A1, A2, B](arg1: typedesc[A1]; arg2: typedesc[A2];
                       res: typedesc[B]): Gen[proc(x: A1; y: A2): B {.closure.}] =
  ## Functions of two arguments, results from the type-inferred generator of `B`.
  funcs(A1, A2, gen(B))

{.pop.}
