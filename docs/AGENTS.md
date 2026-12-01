# docs/
> L2 | Parent: ../AGENTS.md

Technical documentation. The user-facing quick start is `../README.md` /
`../README.zh-CN.md`. `docs/re/` is evidence, not documentation.

README.md: the verified environment, the map of this tree, and the one shipping mod.
architecture.md: the two-phase hook install, the launcher layout and vtable checks, the executor thread and the crash it avoids, the gate, the press queue, the command outcomes, and the measured open/close timings.
input.md: why Raw Input, the falsified sources, report decode and measured HID axis ranges, contact identity, release detection, and what wakes the input thread.
gesture.md: the `Progress` model, the dismiss/reveal/grab sessions, the 24 DIP open claim, the close record and its endings, and the gates.
animation.md: the settle spring and its duration plan, the start-speed seam, the close shape, the coast, and interruption.
geometry.md: the snapshot and its lock, the trail and band, the axis probe, the deferred apply, and the scroll survey.
ipc.md: the 240-byte channel, every record, the admission vocabulary, expiry, executor capability and process liveness, and the handshake.
lifecycle.md: the unload order of both roles, admission and owner-thread teardown, callback drain and the host's boundary.
testing.md: the build gate, the tools, the smoke rows, the manual checks, and the artifacts.
limits.md: measured limits, ARM64, symbol fetch, hook coexistence, unload and liveness gaps, the hardware still owed, and the unmeasured layouts.
store.md: the generated submission file and output cleanup, the collection's source constraints, and the checks before the PR.
development.md: the local build, the elevated install, the two target compile checks, and the store build.
re/: reverse-engineering records of this build's shell: close-decisions.md (launcher state machine and call chains), own-state-spec.md (decision-entry contract), onset-args.md (why the open presentation cannot be parametrised), own-execution.md (launcher singleton and thread affinity). A Windows update invalidates them; the mods' own probes notice.

## Laws

Every claim names its probe or its log line. A behaviour the code no longer has
gets no page.

[PROTOCOL]: Update this header on change, then check AGENTS.md
