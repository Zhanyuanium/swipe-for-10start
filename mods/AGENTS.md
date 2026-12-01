# mods/
> L2 | Parent: ../AGENTS.md

## Members

swipe-for-10start.wh.cpp (0.9.3): the shipping mod. One image, installed once, loaded into `StartMenuExperienceHost.exe` (namespace `start`) and `explorer.exe` (namespace `bridge`); `@architecture amd64` excludes ARM64 and `Wh_ModInit` guards against non-x86-64 builds before choosing a role. Settings: `AnimationStyle` (`Windows 11` / `Windows 10` damping), `GestureStartSpeedPercent` (0-300), `CommitDistancePercent` (1-50, default 10, one value on every axis), `DiagnosticTrace` (default false), all read into atomics at init and on change.
swipe_ipc_shared.h: the channel. One section of 240 bytes and five events, every record a seqlock with its own counter, every offset a `static_assert`, magic `0x53333053`.
start-menu-touch-gesture-probe.wh.cpp: the early gesture-source experiment; refuses new hooks from `BeforeUninit` and keeps its handles when the scan thread does not join.
msgprobe.wh.cpp: pointer messages and `GetPointerInfo` ownership; writes `msgprobe.log` under `Wh_GetModStoragePath` and joins its poller.
inputprobe.wh.cpp: the Raw Input dump into `inputprobe.log`; never enable it beside the shipping mod (one sink per usage per process). Its subclasses detach on their owner threads, and a chain with a later subclass is reported, not restored over.

## Contracts

- **The split.** The controller (`start`) owns the raw HID decode, the panel's
  `Progress`, every settle, the close record, the gates and the peer liveness.
  The executor (`bridge`) owns the launcher read, the one toggle dispatch and the
  non-touch triggers. The shell owns every visual transition; neither half writes
  launcher state.
- **Launcher read.** `XamlLauncher::s_pLauncher` is resolved
  by symbol (outer object); `+hotkeyOffset` (`+0x18` on reference) is the
  `IXamlLauncher`; `[+stateOffset]` (`+0x160`) is the `IXamlLauncherState`,
  ready when `> 0x10000` (constructor sentinel `0x100`). `LauncherFromOuter`
  checks four launcher entries, and `OwnStateOf` safely reads the state pointer
  and checks both visibility entries. Each bounded vtable scan caches only the
  last verified pointer. `OwnIsVisible` rereads the verified slot before calling.
- **Runtime layout verification.** `InstallExplorerHooks` first resolves all
  15 `twinui.pcshell.dll` symbols address-only, outside the install lock.
  `Wh_Disasm` cross-checks `stateOffset` (`Dismiss` and `IsVisible`) and
  `hotkeyOffset` (`outerStateOffset == hotkeyOffset + stateOffset`); it
  pattern-matches `shellOpenFlagOffset` and `internalStateOffset`. The patterns
  require x86 disassembly. Only a verified layout gets the 11 hooks under the
  lock. Safe live reads check `flag <= 1` and `internal <= 31` every time.
  A failed read, range check or live vtable check revokes the layout and
  capability, restoring the shell path.
- **One symbol attempt.** `HookSymbols` runs on the executor worker, never in a
  hook, once per module per install; a false result is terminal
  (`attempts=1`). The Start root hook (`StartUI::App::PrepareRootElement`) is
  resolved after a wait of up to 120 s for `StartUI_.dll`, outside
  `g_startUIHookLock`.
- **The executor thread.** A hidden message-only window, class
  `WindhawkSwipeFor10Start.Executor`, on the recorded launcher thread — the
  thread that runs `OnHotkeyInvoke` and the shell's `ShowStartView`, never the
  taskbar thread (a `ShowStartView` there fail-fasts `0xC0000409` at
  `twinui+0x1BB010`). Never call the launcher from a hook frame; post to that
  window. `ERROR_CLASS_ALREADY_EXISTS` is a failure.
- **The gate.** Peer (`alive`, tick younger than 600 ms), recorded thread, a
  thread a launcher entry proved, a window this activation created there, a
  started worker, the verified layout and the primitive. A Hide never adopts a
  thread; `ShowStartView`/`Dismiss` never adopt and never prove. A `Show`
  proposes its thread through a targeted `WH_GETMESSAGE` hook, provisionally.
- **Press admission.** A four-entry FIFO on the launcher thread; one published
  press per ack (1000 ms bound). `intentTaken` is the consumer's claim, written
  before the copy; the ack is the release. A claim is released only by its ack, a
  changed `peerEpoch`, or a peer whose state is gone; a stale heartbeat releases
  an unclaimed record only, under the abort-and-replay rule.
- **Press latch and gate.** A hide in flight, or a `Dismiss` our executor
  entered, latches the press; the landing serves it. Every published open arms
  the open-generation gate, which holds the next close for at most 900 ms.
- **Command outcomes.** A dispatch at or past `due + 400 ms` is `expired` and
  never calls the launcher. `hr=0` is `executed`; only the 300 ms probe's
  `confirmed` (hidden) is a hide, and `unconfirmed`/`unknown` is a repair.
- **The close record.** `TakeCloseOwnership` accepts it before the settle's
  first frame and publishes `closing`; `CloseInFlight` reads its phase, never a
  tick; the 800 ms repair bound releases the direction and leaves the command
  naming a hide that may still land.
- **Caller classification.** A thread-local set by a wrapper around each proven
  caller, not a return-address match: `DismissStartAndCortana` ordinary,
  `DismissSynchronouslyWithoutTransition` lock, `ActiveZBandChangedForMonitor`
  click-away. A ClickAway scope with any other method is external.
- **Trace.** One `TraceLog` wrapper calls `Wh_Log` and appends the same line to
  `<mod storage>\renderer.log` or `\bridge.log` only while `DiagnosticTrace` is
  on. Cap 20,000 lines; the cut uses its own `FILE_WRITE_DATA` handle and the
  line goes through a `FILE_APPEND_DATA` handle (both bits writes at offset 0).
  One `WriteFile` per line; formatting truncates (`_TRUNCATE`).
- **Unload proofs.** `BeforeUninit` withdraws availability and signals the stop.
  Workers join before owner-thread teardown; `HookSymbols` cannot be cancelled.
  Shared admission is try-only. The bridge waits for exclusive admission and
  holds it through drain, destroy and class unregister. Start tries once and
  can wait for rendezvous publication before teardown. Sends, acks, callback
  waits, drain and destroy have no timeout. Both roles retry hook removal, and
  hook counters drop before signalling. Start retries the Composition
  `Completed` revoke before waiting on leases and failed XAML revokes before
  destroying its window. Private windows ignore `WM_CLOSE`; the rendezvous and
  executor accept `WM_NCDESTROY` only during their own `DestroyWindow`. See
  [lifecycle.md](../docs/lifecycle.md).
- **Channel validation.** The executor accepts show 1/11/16 with flags under
  `0x8|0x4`, dismiss 1/6 with no flags, cancel 0/0; anything else is refused,
  never clamped. The producer checks the same vocabulary and passes an
  unsupported combination to the shell.

## Laws

Complete membership · one line per file · parent link · technical terms first.
A behaviour sentence names its probe or its log line.

[PROTOCOL]: Update this header on change, then check AGENTS.md
