# ADR-0018: Input spans: draws in the body, generated functions, explain

- Status: Accepted
- Date: 2026-12-04
- Requirements: C8, C9, S6 (new); builds on ADR-0001

## Context

Three features that mature PBT libraries have were missing, and all three rest on the same fact: which choices of a case made which input.

- **Values that depend on the body** (Hypothesis's `data.draw`): a valid index of a list the body built. With inputs only, the property has to generate an index blindly and `assume` it fits, which discards most cases.
- **Functions as inputs** (QuickCheck's `Fun`, fast-check's `func`): callbacks, comparators, the `f` of a `map`. A function cannot be printed, so a failure needs to show the calls that mattered.
- **Explain** (Hypothesis's explain phase): a minimal counterexample still has a value for every input, including inputs that play no part in the failure. The reader cannot tell which.

## Decision

- **Input spans.** Each input begins and ends with `beginInput`/`endInput` on the choice source: the `forAll` macro emits them around each variable, and `Draws.draw` around each draw. When inputs are recorded (re-runs of a minimal case), each one stores its ordinal and its choices `start ..< stop`. Recording costs nothing while exploring.
- **Draws** (`data in Draws`). `Draws` wraps the case's choice source, generated with no choice; `data.draw(g, name)` draws from `g` inside an input span, with the phase set to "generate" so a raising generator is a generator error (RL6). Draws are ordinary choices: shrinking, replay and the failure database need no change. Unnamed draws are reported as `draw 1`, `draw 2`... A `Draws` value is not printed. A macro rewrite of a bare `draw(...)` was rejected: it would capture any user proc named `draw`.
- **Functions** (`funcs`). A generated function draws no choice when created. On each argument not seen before it draws a result from its generator, with the phase set to "generate", and remembers it, so it is pure. Results shrink like any choice. When inputs are recorded the function registers a renderer keyed by its closure environment (`rawEnv`); the recorded input is re-rendered after the case has run (`finishInputs`), so the report shows the calls the property made: `{argument: result}`.
- **Explain**, a fourth phase after the re-runs. For each input with a non-empty span, the minimal case is replayed 8 times with that input drawn afresh: `beginInput` of that ordinal switches the source to random proposals, and `endInput` switches back to replay with an offset, so the choices after the input are read from where they were in the original case, whatever length the new value took. The first variation reads only zeros for that input (offset past the end of the candidate), which is its simplest value: an empty string, 0. The other 7 are random, at sizes up to `maxSize`. Random proposals at size 0 alone did not guarantee it: edge bias can still propose a non-empty string, and `s = "aa"` was marked free although `""` passes. The input is marked free when every variation fails with the same signature and at least one changed the choices (an input with one possible value says nothing). Only for explored and saved failures: explicit examples draw no choices, state machines report steps, not inputs.

## Consequences

- Reports separate what matters from what does not. Free inputs are a sample, not a proof: the text says "other values tried fail too", not "any value".
- Explain costs up to 8 executions per input of each failure, after shrinking; `explain = false` turns it off. It uses the property's PRNG after exploration and shrinking, so the counterexample and everything generated before it are unchanged: the golden snapshot is identical with `explain = false` and only gained a section.
- The replay offset adds one subtraction to the draw hot path; the allocation and execution gates are unchanged.
- Functions keep a reference to the choice source: calling one after its case draws into another case. Documented.
- `forAll` inside a generic proc still does not expand (Nim binds `x in g` to `contains(g, x)` before the macro runs); unchanged by this ADR.

## Evidence

- `tests/t_draws.nim`: a draw bounded by an input shrinks to the exact boundary on 20 seeds; draws replay from the seed; generator errors and filters inside draws; functions shrink to the calls of the check, find a bug that needs a specific answer, two-argument functions; explain marks unused inputs free on 20 seeds, leaves inputs that matter together unmarked, tries small values (`""` makes a string input matter), skips inputs with a single value, explains draws, `explain = false`, JSON `free`.
- `tests/golden/snapshot.txt`: new section "explain, draws, funcs"; every other section unchanged.

## Shrinking generated functions

A generated function draws the result for a new argument when it is first called, so that result lies after the choices of the argument. Deleting the argument alone (an element of a list) shifts its result onto the next new argument, and the case usually passes: `{1: 0, 0: 51}, @[1, 0, 0]` stayed as the minimum instead of `{0: 51}, @[0, 0]`. `answer` records the choices of each lazily drawn result as a late span (`addLateSpan`), and a fallback pass, `deleteWithLate`, deletes a chunk of 1 or 2 choices before a late span together with that span. A second fallback pass, `minimizeDuplicates`, lowers every copy of a repeated choice value at once (`@[n, n]` with one function result for both). Cost: 169 → 223 executions on the function reference bug, and 1 more execution on three reference bugs of `b_shrink` where the duplicate pass finds nothing. The reported counterexamples of the golden snapshot are unchanged; its shrink candidates changed.
