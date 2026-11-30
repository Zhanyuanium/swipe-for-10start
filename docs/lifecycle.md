# Lifetime — quiescing both roles before the image is unmapped

> Part of [docs/README.md](README.md). The channel contract is in [ipc.md](ipc.md).

## The rule

On a normal unload, each role proves that no thread or reachable callback
remains before Windhawk unmaps the image. A bounded wait is not a proof. If a
proof fails, `BlockUnload` or `BlockBridgeUnload` pins the image with
`GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
GET_MODULE_HANDLE_EX_FLAG_PIN, ...)`, logs `unload cleanup aborted` with the
reason and pin result, and returns. A successful pin keeps the image mapped
until the host exits; Windhawk's unload thread is free to continue.

## Start (StartMenuExperienceHost.exe)

1. `Wh_ModBeforeUninit` sets `g_disabled` and `g_unloading` under
   `g_startUIHookLock`, removes the enable-time attach hook, stops the async dismiss
   callback and withdraws the peer (`peerState=0`, `controllerDirection=0`,
   `controllerTouch=0`) before the consumer stops. It signals the stop, posts
   `WM_QUIT` as a second signal, and joins the input thread `INFINITE` — never on
   that thread.
2. The input thread unhooks the cloak WinEvent hook, clears the cloak handle,
   closes its event and the deadline timer, unregisters raw input, releases the
   1 ms timer period, cancels the pending measurement, destroys its window,
   unregisters its fixed class under `&__ImageBase` and exits. A failed unregister
   other than `ERROR_CLASS_DOES_NOT_EXIST` pins the image.
3. `Wh_ModUninit` sends one synchronous teardown to the module's own hidden
   message-only window on the XAML UI thread, or runs it inline when the unload
   already is that thread. `PrepareRootElement` is admitted by
   `g_rootAdmissionLock` (shared on entry, re-checked before the first
   registration); `RoleUninit` takes the same lock exclusive before choosing the
   teardown and holds it through the turn.
4. A XAML handler on the stack defers the turn: the last UI-depth guard posts
   `kUiDeferredTeardownMessage`, and the loop serves it only after that handler and
   its C++/WinRT thunk returned. The unload waits for the acknowledgement, and
   every dispatcher turn carries the same guard.
5. The turn revokes the `Loaded`, `SizeChanged`, `LayoutUpdated` and scroller
   `ViewChanged` handlers, detaches the settle batch, stops the animations,
   restores resting `Progress` and the neutral translation, resets the scroller
   watches and drops the UI-owned references.
6. Then the UI-turn count and the registration count must be zero and one empty
   drain must acknowledge: a missed drain pins (`ui drain not acknowledged`),
   because zero alone does not prove the last lease destructor returned. A
   windowless root after a lease was ever used also pins. The rendezvous window is
   destroyed, its class unregistered, and only then are the IPC view and handles
   closed.
   An inline unload needs no drain: it runs on that UI thread and cannot dispatch
   another turn before it returns.

`[[clang::no_destroy]]` protects process termination when uninit is skipped; a
normal unload still clears every one of those objects.

## Explorer (explorer.exe)

1. `Wh_ModBeforeUninit` sets `g_disabled` under `g_explorerSymbolLock`, clears
   `g_execReady`, recomputes `execCapable` and signals the stop. Hooks and the
   WndProc read `g_disabled` and pass. The installer checks it under the same
   lock before applying hooks.
2. The posting worker is joined before the window teardown. The join stops
   posting; the window lives on the launcher thread, created by the targeted
   `WH_GETMESSAGE` hook or a Win/Start-button entry.
3. The published HWND is destroyed synchronously on its owner thread, directly or
   with `SendMessage(kExecTeardownMessage)`; a handler that lands on a WndProc or
   `RunPressOriginal` frame defers to that frame's outermost unwind, and the unload
   waits for the acknowledgement. The class is unregistered under the same
   `&__ImageBase` only after the window is gone, then the twinui loader reference,
   the handles and the channel close.

## The host's boundary

The installed engine disables hooks, calls `Wh_ModUninit`, waits on thread call
stacks, removes hooks and frees the library. It does not promise that a hung
original returned and does not revoke a WndProc. If teardown cannot be proved,
the pin prevents unsafe unmapping. Normal-unload acceptance: both hosts keep
running, no mod-owned callback is reachable, and the old DLL is gone from both
module lists.

**Symbol fetch.** Explorer calls `HookSymbols` outside `g_explorerSymbolLock`,
and Start outside `g_startUIHookLock`. A PDB download cannot hold up
`Wh_ModBeforeUninit` at the install lock: it can set `g_disabled` while the
fetch runs, and a late resolver must recheck it before applying hooks. An
uncancellable fetch can still delay a worker join.
