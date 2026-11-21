# Documentation

| Document | What it answers |
|---|---|
| [SPEC.md](SPEC.md) | What the library must do: goals, requirements with IDs, differentiators, evidence policy |
| [CONFIGURATION.md](CONFIGURATION.md) | Every setting, environment variable and build option: recipes, costs, what a replay needs |
| [STABILITY.md](STABILITY.md) | What stays the same between versions (seeds, values, counterexamples), what may change, and how changes are announced |
| [TROUBLESHOOTING.md](TROUBLESHOOTING.md) | Something looks wrong: from the message you see to its cause and fix |
| [STATEFUL.md](STATEFUL.md) | Tutorial: testing a circuit breaker against a model with `stateMachine` |
| [GENERATORS.md](GENERATORS.md) | Derived generators for your types, when to write `arbitrary`, combinators, the shrinking rule |
| [PATTERNS.md](PATTERNS.md) | What to check: round trip, oracle, invariants, idempotence, metamorphic, never crashes, boundaries, coverage |
| [ARCHITECTURE.md](ARCHITECTURE.md) | Modules, life of a property, tests and benchmarks, glossary, determinism contract |
| [decisions/](decisions/README.md) | Why the main technical choices were made (ADRs) |
| [TRACEABILITY.md](TRACEABILITY.md) | Status of every requirement and the test or benchmark that proves it |
| [API reference](https://kaio-souza.github.io/nim-proptest/) | Every exported symbol, generated from the source by `nim doc` |
| [CHANGELOG](../CHANGELOG.md) | What changed in each version, including generation changes |
