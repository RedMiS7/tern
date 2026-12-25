--!strict
-- The window half: a palette command that opens the ACP Sessions block.

local KIND = "acp-sessions.sessions"

local function open_sessions(cx: WindowCx)
	for _, pane in cx.session:panes() do
		if pane.block == KIND then
			cx.layout:focus(pane.pane)
			return
		end
	end
	if cx:new_block(KIND, nil, "beside") == nil then
		cx:toast("error", "ACP Sessions is not loaded on this host", "Reload the plugin and try again.")
	end
end

tern.command({
	id = "open",
	title = "Batch archive Codex sessions…",
	description = "List Codex ACP sessions and archive them one by one",
	icon = "stack",
	run = open_sessions,
})
