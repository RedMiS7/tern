//! Exercise the SDK example without launching an agent or touching Codex data.
#![cfg(native)]

use mlua::Lua;

fn scenario(code: &str) {
	let lua = Lua::new();
	lua.load(
		r#"
		sent = {}
		tern = {
			ui = {},
			i18n = { locale = function() return "en" end },
			on = function() end,
			pane = { list = function() return { { pane = 1 } } end },
			getenv = function() return "test" end,
			fs = { exists = function() return true end },
			block = { define = function(_, def) block = def end },
			process = { spawn = function(_, opts)
				agent = opts
				return { write = function() end, kill = function() opts.killed = true end }
			end },
			timer = function(_, fn)
				timeout = fn
				return { cancel = function() end }
			end,
			json = {
				encode = function(req) table.insert(sent, req) return "request" end,
				decode = function(msg) return msg end,
			},
		}
		function start()
			return block.init({ pane = 1, render = function() end }, {})
		end
		function reply(result, err)
			agent.stdout({ id = sent[#sent].id, result = result, error = err })
		end
		function ready()
			local state = start()
			reply({ _meta = { jetbrains = { air = { capabilities = { "sessionArchive" } } } } })
			return state
		end
		function key(state, name)
			block.key(state, { name = name })
		end
		a, b = { sessionId = "a" }, { sessionId = "b" }
	"#,
	)
	.exec()
	.unwrap();
	lua.load(include_str!("../../../sdk/plugins/examples/acp-sessions/host.luau"))
		.set_name("acp-sessions/host.luau")
		.exec()
		.unwrap();
	lua.load(code).exec().unwrap();
}

#[test]
fn refuses_delete_only_agents() {
	scenario(
		r#"
		local state = start()
		assert(sent[1].params.clientCapabilities._meta.jetbrains.air.capabilities[1] == "sessionIndex")
		reply({ agentCapabilities = { sessionCapabilities = { delete = {} } } })
		assert(state.error and agent.killed and #sent == 1)
	"#,
	);
}

#[test]
fn batch_deduplicates_pages_and_keeps_failed_rows_selected() {
	scenario(
		r#"
		local state = ready()
		reply({ sessions = { a }, nextCursor = "more" })
		assert(sent[3].params.cursor == "more")
		reply({ sessions = { a, b } })
		key(state, "a")
		key(state, "d")
		key(state, "d")
		assert(#sent == 3)
		block.event(state, { ev = "change", name = "session", value = "a", checked = false })
		key(state, "enter")
		assert(#sent == 3)
		key(state, "a")
		key(state, "d")
		key(state, "enter")
		assert(#sent == 4 and sent[4].method == "_session/archive" and sent[4].params.sessionId == "a")
		key(state, "r")
		assert(#sent == 4)
		reply({})
		assert(sent[5].method == "_session/archive" and sent[5].params.sessionId == "b")
		reply(nil, { message = "busy" })
		assert(sent[6].method == "session/list")
		reply({ sessions = { b } })
		assert(state.selected.b and not state.selected.a and state.failure == "busy")
	"#,
	);
}

#[test]
fn incomplete_refresh_blocks_stale_actions() {
	scenario(
		r#"
		local state = ready()
		reply({ sessions = { a } })
		key(state, "a")
		key(state, "d")
		key(state, "r")
		reply({ sessions = { b }, nextCursor = "more" })
		reply(nil, { message = "offline" })
		assert(state.error and state.sessions[1].sessionId == "a")
		key(state, "d")
		key(state, "enter")
		assert(#sent == 4)
	"#,
	);
}

#[test]
fn lost_reply_stops_batch_and_late_output_cannot_resume_it() {
	scenario(
		r#"
		local state = ready()
		reply({ sessions = { a, b } })
		key(state, "a")
		key(state, "d")
		key(state, "enter")
		local old = agent
		timeout()
		assert(state.error and old.killed and #sent == 3)
		key(state, "r")
		old.stdout({ id = 3, result = {} })
		old.exit({ status = 1 })
		assert(#sent == 4 and sent[4].method == "initialize" and not state.error)
	"#,
	);
}
