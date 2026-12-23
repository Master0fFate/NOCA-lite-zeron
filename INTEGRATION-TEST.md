# NOCA Lite 1.0.0 verification

## What ran

| Environment | Result |
| --- | --- |
| Official Zeron 0.3.39 desktop and engine, Linux x86-64 | Loaded a signed plugin in an isolated profile. Opened the native page, side panel, setup guide, settings, review, all four tabs and an expanded screenshot. Checked both light and dark appearance. |
| Zeron export and installation | Zeron exported a signed file. An independent profile verified the signature and installed the test export as an unknown author with permissions pending. |
| Zeron MCP with a simulated NOCA executable | Enumerated and invoked all eleven plugin tools. Checked discovery and selection, status, active-session conflict, reviewed interruption and start, browser inspection and click, terminal working directory and command, desktop capture and click, result collection, denial, duplicate prevention and expiry. |
| Approval and observation | The test runner received zero commands before approval and one after a single click. An expired click and a denied command produced no dispatch. An ambiguous reply produced Outcome unknown. After actions triggered a capture. The agent-accessible PNG opened successfully and matched the original fixture byte for byte. |
| Official NVIDIA NOCA CLI | Checked version 0.0.1 (9f8e546) and command help. Cross-checked Lite and controller schemas with upstream source. |
| Automated checks | Luau client, runtime and UI model suites passed. Five Python helper tests passed. Checked syntax of Luau modules and SDK identity. |

**Scope.** The desktop, plugin services, command invocation, MCP transport and signing tools were real. The Zeron tests used a separate executable named `noca` in the test profile with predictable synthetic data. It returned controller responses without executing target commands. Screenshots show this data, including an illustrative test command and test count. The packaged plugin contains no fallback simulator. The source fixtures live under `tests`. A live NOCA gateway, credentials and linked target were unavailable. Real controller behavior, target authentication and non-Linux operator environments still need the checks below.

## Repeat the offline tests

Use standalone Luau and Python 3 on Linux or macOS. Run from the extracted source directory. If your extractor drops executable permissions, restore the executable bit on `bin/noca-lite-image` in the **source copy**.

```sh
luau tests/client.test.luau
luau tests/runtime.test.luau
luau tests/model.test.luau
python3 tests/image_test.py
luau-analyze lib/*.luau tests/client.test.luau tests/runtime.test.luau tests/fixtures/controller.luau ui/coordinates.luau
```

The tests inject an argument-array runner, JSON fixture decoder, clock and UI stand-ins. They exercise real client, validation, policy, runtime, coordinate and window-model modules. Coverage includes invalid JSON and routes, no CLI, unsupported versions, malformed results, HTTP errors despite successful exit, dispatch failures, timeout handling, credential masking, exact review comparison, stale target and session detection, browser references, asynchronous operations, retention and restart. The Python suite checks PNG integrity, private modes, expiry, symlink rejection and malformed data. It uses isolated temporary folders. Zeron supplies the GUI globals and `@ds` modules at runtime.

## Live NOCA checklist

Use only a disposable or explicitly authorized sandbox and target. Review the target's visible desktop, browser data, shell permissions and files first. A capture creates a NOCA artifact. A reviewed command runs on the target with the controller user's privileges.

1. **Preflight.** Check `noca version`, `noca gateway status` and `noca --output json sandbox list`. Confirm the sandbox with `noca --output json sandbox info lite-1` and inspect `noca --output json sandbox tools lite-1`. Substitute the actual sandbox ID here and below. Verify a native Lite interface, expected target and enabled controllers.
2. **Install.** Follow the README in a current desktop profile, including the PNG helper for agent vision. Open the sidebar and session panel. Verify the default Manual preference, sandbox selection, link, controllers and last-success time. Resize the panel and change themes. Check that unavailable routes are disabled.
3. **Start.** If the sandbox is idle, request a session. Deny first and check that no session started. Request again, approve once and compare the ID with `noca --output json task session status lite-1 --limit 50`. With a running session, try another start via the agent. Expect `session_running` and no forced replacement.
4. **Read.** Have a local agent call `noca_lite__noca_discover` and `noca_lite__noca_terminal_read` with the selected IDs and `action="cwd"`. Compare with the Terminal tab. Use Activity to inspect metadata.
5. **Observe.** Capture in Desktop. Compare the dimensions and open the expanded preview. Confirm a point maps to the correct source pixels and margins are ignored. Call `noca_lite__noca_desktop_view`, open its returned `image_path` locally and identify a visible detail. Allow 30 seconds to pass. The stale observation must no longer accept a click. Verify temporary PNG cleanup after the expiry task.
6. **Approve.** Submit a harmless command such as `pwd` on a POSIX target through `noca_lite__noca_terminal_execute`. Verify the target, command and timeout in the card. Check `noca_lite__noca_action_status` with its returned ID. Expect pending. Submit a second action and expect busy. Deny and confirm the original request is denied. Submit a new request and approve it once. Verify one result and one command in the NOCA log. Confirm **After actions** captures again if enabled.
7. **Desktop input.** Use a fresh capture of an empty test document. Request a harmless pointer move or click inside the document. Approve only after verifying the location. Confirm exactly one effect and that the previous observation is invalidated.
8. **Browser.** Choose a test-only browser session, or approve creation. Navigate to a trusted test page with a form. Inspect title, URL, indices and tab IDs. Try a nonexistent element through the agent and expect rejection. Review a valid click or non-sensitive input. Inspect again. Exercise refresh, back, open, switch and close on test tabs only. Close any browser session created for this test.
9. **Files and operations.** Check that a chosen temporary test path does not exist. Review a short UTF-8 write there. Read it back. Check a background command's operation ID, status and cancellation where supported. Verify stdout and stderr separately when supplied, or combined controller output for NOCA 0.0.1. Remove test files through your normal authorized cleanup process.
10. **Failure and restart.** With no change executing, let a review expire with the window closed. Reopen it and confirm no dispatch. Restart the service, refresh and check session reconciliation. Do not retry an uncertain change until you have inspected the target and NOCA history. Use the offline suite for deliberate timeout and corrupt-response injection.
11. **End.** End only the session created for this test. Approve the interruption once and confirm the status is `interrupted`. The sandbox and registration must remain intact. Restore Manual capture if desired.
