# Lifetime — quiescing both roles before the image is unmapped

> Part of [docs/README.md](README.md). The channel contract is in [ipc.md](ipc.md).

## The rule

Unload stops owned threads and drains callbacks before releasing their
resources. UI messages, admission, drain and callback waits are bounded. A
failed proof logs `unload cleanup incomplete reason=...`; cleanup continues and
skips releases that still depend on that proof.

The Start rendezvous, executor and HID windows ignore `WM_CLOSE`, `WM_DESTROY`
and `WM_QUIT` so another process cannot close them with those messages. The UI
and executor windows use private teardown messages; the HID loop discards
`WM_QUIT` and uses its stop event for shutdown.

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
3. `Wh_ModUninit` takes `g_rootAdmissionLock` exclusively to exclude root
   attachment, then sends a bounded teardown message to the XAML UI thread's
   rendezvous window or runs the teardown inline on that thread.
4. A UI frame on the stack defers teardown to the outermost guard's unwind.
   The guard posts `kUiTeardownMessage`; if the post fails, the unload caller
   retries after a bounded acknowledgement wait.
5. The turn revokes the `Loaded`, `SizeChanged`, `LayoutUpdated` and scroller
   `ViewChanged` handlers, detaches the settle batch, stops the animations,
   restores resting `Progress` and the neutral translation, resets the scroller
   watches and drops the UI-owned references. The token-removal calls check the
   ABI HRESULT that C++/WinRT's `noexcept` overload discards. Failed handler
   removals are logged and retried during teardown.
6. A normal off-thread unload checks callback and registration counts and
   acknowledges an empty UI turn before releasing UI-related resources. Zero
   alone does not prove the last lease destructor returned. An inline unload
   checks the counts without sending a drain. The rendezvous window is
   destroyed on its owner thread and its class unregistered.

`[[clang::no_destroy]]` protects process termination when uninit is skipped; a
normal unload clears the UI-owned objects during teardown.

## Explorer (explorer.exe)

1. `Wh_ModBeforeUninit` sets `g_disabled` under `g_explorerSymbolLock`, clears
   `g_execReady`, recomputes `execCapable` and signals the stop. Hooks and the
   WndProc read `g_disabled` and pass. The installer checks it under the same
   lock before applying hooks.
2. Join the worker, remove the targeted `WH_GETMESSAGE` hook and drain hook
   frames on the launcher thread.
3. The owner thread stops timers and destroys the published window, inline or
   through bounded private messages. An active WndProc or `RunPressOriginal`
   frame defers teardown until its outermost guard unwinds. If its post fails,
   the guard stops the timers inline. Once the window is gone, unregister its
   class under `&__ImageBase` and release the twinui reference, handles and
   channel as their shutdown proofs allow.

## The host's boundary

Windhawk unloads with one `FreeLibrary` after `Wh_ModUninit` and expects the mod
to remove its callbacks, including window procedures. Retaining the image would
leave stale globals on re-enable and could leave callbacks calling Windhawk
after teardown. Normal-unload acceptance: both hosts keep running, no mod-owned
callback is reachable, and the old DLL is gone from both module lists.

**Symbol fetch.** Explorer calls `HookSymbols` outside `g_explorerSymbolLock`,
and Start outside `g_startUIHookLock`. A PDB download cannot hold up
`Wh_ModBeforeUninit` at the install lock: it can set `g_disabled` while the
fetch runs, and a late resolver must recheck it before applying hooks. The HID
and executor worker joins are unbounded: `HookSymbols` cannot be cancelled, and
returning before it does could leave a worker executing module code.
