# ACP Sessions

Open **Batch archive Codex sessions…** from the palette to list unarchived
Codex sessions across projects on the pane host. The command focuses the
existing block if one is open. Finish any active work before archiving.

## Install

Install Node.js on the host and set up Codex in Tern. The plugin looks for
Tern’s managed codex-acp package. To override it, set `TERN_CODEX_ACP` to
the absolute path of its `dist/index.js` in the host environment.

```sh
tern plugin install github.com/stencil-hq/tern/sdk/plugins/examples/acp-sessions
```

## Archive sessions

Check rows individually or use **All** (`a`) to select the entire list,
including rows off screen. **Clear** (`c`) clears the selection. Click
**Archive** and confirm the count, or press `d` followed by Enter.
Escape, a selection change or a refresh (`r`) cancels confirmation.

The block inherits the host’s `CODEX_HOME`. To use a different profile,
pass `--codex-home /absolute/path` as block arguments. The plugin uses
the codex-acp session index and requires the `sessionArchive` extension
(tested with 2.17.0). It never falls back to `session/delete`.

Requests run one at a time. A failed archive stays selected if the session
is still listed. Closing the block stops further requests. A request already
sent may still complete. After a disconnect or timeout, refresh and check
the remaining sessions before starting another batch.
