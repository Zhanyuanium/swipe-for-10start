# Lifetime — quiescing both roles before the image is unmapped

> Part of [docs/README.md](README.md). The channel contract is in [ipc.md](ipc.md).

## The rule

Unload joins the owned threads and drains callbacks before releasing resources.
`SendUnloadMessage` uses synchronous `SendMessageW`; hook-frame, module-entry
and teardown acknowledgement waits use `INFINITE`. Drain and destroy retry
while the window is live, until served. Returning on a timeout could leave
window procedures, timers, dispatcher turns or XAML handlers in unmapped code.
A failed proof logs `unload cleanup incomplete reason=...`; releases that
depend on it are skipped.

Both admission readers (`RootAdmissionShared` and `ExecAdmissionShared`) are
try-only, so a reentrant reader cannot block the owner while unload holds
exclusive admission. If a handler is still on the stack, the owner defers the
request and the sender retries before waiting for an ack. No symbol, IPC, log
or callback-signal lock is held across the sends or ack waits. Both roles
retry `UnhookWindowsHookEx` until it succeeds or reports
`ERROR_INVALID_HOOK_HANDLE`. Both hook callbacks decrement the frame count
before signalling the last exit.

The Start rendezvous, executor and HID window procedures ignore `WM_CLOSE`.
The rendezvous and executor `WM_NCDESTROY` handlers clear the published handle
only during owned destruction. The HID pump shuts down on its stop event and
discards `WM_QUIT` in the message loop; it is never dispatched to a WndProc.
An attach on a different UI thread is logged and refused while the Start
rendezvous is still live; XAML registrations belong to the old thread and
the rendezvous destroy message is reserved for unload.

## Start (StartMenuExperienceHost.exe)

1. `Wh_ModBeforeUninit` sets `g_disabled` and `g_unloading` under
   `g_startUIHookLock`, removes the enable-time attach hook, stops the async dismiss
   callback and withdraws the peer (`peerState=0`, `controllerDirection=0`,
   `controllerTouch=0`) before the consumer stops. It signals the HID stop
   event and joins the input thread.
2. The input thread unhooks the cloak WinEvent hook, clears the cloak handle,
   closes its event and the deadline timer, unregisters raw input, releases the
   1 ms timer period, cancels the pending measurement, destroys its window,
   unregisters its fixed class under `&__ImageBase` and exits.
3. `Wh_ModUninit` tries `g_rootAdmissionLock` exclusively. On contention, an
   off-thread unload waits for an active UI turn to publish its rendezvous or
   leave; `PrepareRootElement_Hook` can run native XAML under shared admission.
   Teardown runs on the rendezvous thread, inline if already on that thread.
4. The turn revokes `Loaded`, `SizeChanged`, `LayoutUpdated` and scroller
   `ViewChanged`, resets the composition state and restores resting `Progress`
   and neutral translation. Token removal checks the ABI HRESULT. Since the
   settle batch's Composition `Completed` handler holds a module-entry lease,
   `CompleteUiTeardown` retries its revoke before unload waits for entry count
   zero.
5. An off-thread unload waits for callback counts and drains the UI thread.
   Zero alone does not prove the last lease destructor returned. An inline
   unload checks the counts without sending a drain.
6. The destroy step retries failed XAML revokes on the owner thread, retaining
   the owner and token until removal succeeds. The rendezvous window stays
   live while registrations remain. Once it is destroyed, unregister its class.
7. Release the Explorer process handle even if another cleanup proof failed.
   `ExecProcessProbe` refuses to reopen it once unload starts.

`[[clang::no_destroy]]` protects process termination when uninit is skipped; a
normal unload clears the UI-owned objects during teardown.

## Explorer (explorer.exe)

1. `Wh_ModBeforeUninit` sets `g_disabled` under `g_explorerSymbolLock`, joins
   the election thread, clears `g_execReady`, recomputes `execCapable` and
   signals the worker stop. The election self-join check uses a zero-timeout
   wait and `GetThreadId` on the thread handle. Hooks and the WndProc read
   `g_disabled` and pass; the installer checks it under the same lock.
2. Join the worker and remove the targeted `WH_GETMESSAGE` hook. The launcher
   can install its own hook; a same-process cross-thread removal probe passed.
3. Retry exclusive `g_execAdmissionLock` with `Sleep(1)` until acquired.
   `EnsureExecutorWindow` is its only shared taker and does not wait on the
   unload thread under the lock. Take the window snapshot after acquisition
   (`exec unload admission exclusive`), and hold the lock through the drain,
   owner-thread teardown and destruction, and class unregistration under
   `&__ImageBase`. Release the twinui reference, handles and channel as their
   shutdown proofs allow.

## The host's boundary

Windhawk unloads with one `FreeLibrary` after `Wh_ModUninit` and expects the mod
to remove its callbacks, including window procedures. The mod uses neither an
image pin nor a permanent sleep. Normal-unload acceptance: both hosts keep
running, no mod-owned callback is reachable, and the old DLL is gone from both
module lists.

**Symbol fetch.** Explorer calls `HookSymbols` outside `g_explorerSymbolLock`,
and Start outside `g_startUIHookLock`. A PDB download cannot hold up
`Wh_ModBeforeUninit` at the install lock: it can set `g_disabled` while the
fetch runs, and a late resolver must recheck it before applying hooks. The HID
and executor worker joins have no timeout: `HookSymbols` cannot be cancelled,
and returning before it finishes could leave a worker executing module code.
