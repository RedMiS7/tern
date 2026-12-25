{{#include ../../../sdk/plugins/examples/acp-sessions/README.md}}

## How it works

The window command opens a block on the host. The host starts one
codex-acp child and negotiates the session index during initialization.
Each line of output goes to the pending request only if both the process
and request ID match. This keeps late replies from a previous run out of
the current block.

The block collects pages in a temporary list keyed by session ID and
publishes the rows only after the last page succeeds. Each checkbox
mirrors its change into the selection. Confirmation snapshots the selected
IDs in display order. The block sends one `_session/archive` request per
ID, then reads the list again.

## Source

```toml
{{#include ../../../sdk/plugins/examples/acp-sessions/plugin.toml}}
```

```lua
{{#include ../../../sdk/plugins/examples/acp-sessions/host.luau}}
```

```lua
{{#include ../../../sdk/plugins/examples/acp-sessions/window.luau}}
```

```css
{{#include ../../../sdk/plugins/examples/acp-sessions/sessions.css}}
```
