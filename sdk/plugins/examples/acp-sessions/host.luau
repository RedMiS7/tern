-- Codex ACP sessions. One request at a time, including during a batch.
local ui = tern.ui
local function tr(en: string, zh: string): string
	return if tern.i18n.locale():sub(1, 2) == "zh" then zh else en
end

type SessionRow = { sessionId: string, cwd: string?, title: string, updatedAt: string? }
type State = {
	cx: BlockCx,
	child: Child?,
	nextId: number,
	pending: ((any, string?) -> ())?,
	timer: TimerHandle?,
	sessions: { SessionRow },
	selected: { [string]: boolean },
	confirming: boolean,
	loading: boolean,
	progress: { done: number, total: number }?,
	error: string?,
	message: string?,
	failure: string?,
	codexHome: string?,
}

local running: { [number]: State } = {}

local function clear_request(state: State)
	state.pending = nil
	if state.timer then
		state.timer:cancel()
		state.timer = nil
	end
end

local function disconnect(state: State)
	clear_request(state)
	local child = state.child
	state.child = nil
	if child then
		pcall(function() child:kill() end)
	end
end

local function retire(state: State)
	if running[state.cx.pane] == state then
		running[state.cx.pane] = nil
	end
	disconnect(state)
end

local function alive(state: State): boolean
	if running[state.cx.pane] ~= state then
		return false
	end
	for _, p in tern.pane.list() do
		if p.pane == state.cx.pane then
			return true
		end
	end
	retire(state)
	return false
end

-- Seconds since the epoch of an ISO 8601 UTC time, by days-from-civil.
local function epoch(iso: string?): number?
	if not iso then
		return nil
	end
	local y, m, d, hh, mm, ss = string.match(iso, "^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
	if not (y and m and d and hh and mm and ss) then
		return nil
	end
	local year, month, day = tonumber(y) :: number, tonumber(m) :: number, tonumber(d) :: number
	if month <= 2 then
		year -= 1
	end
	local era = year // 400
	local yoe = year - era * 400
	local doy = (153 * (if month > 2 then month - 3 else month + 9) + 2) // 5 + day - 1
	local doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
	local days = era * 146097 + doe - 719468
	return days * 86400 + (tonumber(hh) :: number) * 3600 + (tonumber(mm) :: number) * 60 + (tonumber(ss) :: number)
end

local function age(iso: string?): string
	local t = epoch(iso)
	if not t then
		return ""
	end
	return tern.i18n.ago(t)
end

local function short_cwd(cwd: string?): string
	if not cwd or cwd == "" then
		return ""
	end
	local home = tern.getenv("HOME")
	if home and #home > 0 and (cwd == home or cwd:sub(1, #home + 1) == home .. "/") then
		cwd = "~" .. string.sub(cwd, #home + 1)
	end
	local parts = {}
	for part in string.gmatch(cwd, "[^/]+") do
		table.insert(parts, part)
	end
	if #parts > 3 then
		return "…/" .. parts[#parts - 2] .. "/" .. parts[#parts - 1] .. "/" .. parts[#parts]
	end
	return cwd
end

local function find_codex_acp(): string?
	local direct = tern.getenv("TERN_CODEX_ACP")
	if direct and direct ~= "" then
		return if tern.fs.exists(direct) then direct else nil
	end
	local home = tern.getenv("HOME") or ""
	local config = tern.getenv("TERN_CONFIG_DIR")
	local candidates: { string } = {}
	if config and config ~= "" then
		table.insert(candidates, config .. "/agents/codex/node_modules/@agentclientprotocol/codex-acp/dist/index.js")
	end
	table.insert(candidates, home .. "/Library/Application Support/Tern/agents/codex/node_modules/@agentclientprotocol/codex-acp/dist/index.js")
	table.insert(candidates, home .. "/.local/share/Tern/agents/codex/node_modules/@agentclientprotocol/codex-acp/dist/index.js")
	table.insert(candidates, home .. "/.config/Tern/agents/codex/node_modules/@agentclientprotocol/codex-acp/dist/index.js")
	for _, p in candidates do
		if p ~= "" and tern.fs.exists(p) then
			return p
		end
	end
	return nil
end

-- A lost reply can mean the archive already happened. Stop and require a
-- fresh list before accepting another batch, without retrying the write.
local function fail(state: State, why: string)
	disconnect(state)
	state.loading = false
	state.confirming = false
	if state.progress then
		state.message = nil
		state.progress = nil
		why = tr("Batch interrupted. Refresh to check results. ", "归档中断，请刷新核对结果。") .. why
	end
	state.error = why
	state.cx:render()
end

local function request(state: State, method: string, params: any, cb: (any, string?) -> ())
	state.nextId += 1
	local id = state.nextId
	state.pending = cb
	state.timer = tern.timer(30000, function()
		if state.nextId == id and state.pending and alive(state) then
			fail(state, method .. tr(" timed out", " 超时"))
		end
	end)
	local ok, err = pcall(function()
		state.child:write(tern.json.encode({ jsonrpc = "2.0", id = id, method = method, params = params }) .. "\n")
	end)
	if not ok then
		fail(state, tostring(err))
	end
end

local function on_line(state: State, line: string)
	local ok, msg = pcall(tern.json.decode, line)
	if not ok or type(msg) ~= "table" or msg.id == nil then
		return
	end
	if msg.method then
		state.child:write(tern.json.encode({
			jsonrpc = "2.0", id = msg.id, error = { code = -32601, message = "Unsupported request" },
		}) .. "\n")
		return
	end
	local cb = state.pending
	if not cb or msg.id ~= state.nextId then
		return
	end
	clear_request(state)
	if type(msg.error) == "table" then
		cb(nil, tostring(msg.error.message or msg.error.code or "Request failed"))
	elseif type(msg.result) == "table" and msg.error == nil then
		cb(msg.result, nil)
	else
		fail(state, tr("Invalid response from codex-acp", "codex-acp 响应无效"))
	end
end

local function list_sessions(state: State)
	local rows: { SessionRow } = {}
	local seen: { [string]: boolean } = {}
	local cursors: { [string]: boolean } = {}
	local function page(cursor: string?)
		request(state, "session/list", { cursor = cursor }, function(res, err)
			if err or type(res.sessions) ~= "table" then
				fail(state, err or tr("Invalid session list", "会话列表无效"))
				return
			end
			for _, s in res.sessions do
				if type(s) ~= "table" or type(s.sessionId) ~= "string" or s.sessionId == "" then
					fail(state, tr("Invalid session ID", "会话 ID 无效"))
					return
				end
				if not seen[s.sessionId] then
					seen[s.sessionId] = true
					table.insert(rows, {
						sessionId = s.sessionId,
						cwd = if type(s.cwd) == "string" then s.cwd else nil,
						title = if type(s.title) == "string" and s.title ~= "" then s.title else tr("Untitled", "未命名"),
						updatedAt = if type(s.updatedAt) == "string" then s.updatedAt else nil,
					})
				end
			end
			local nextCursor = res.nextCursor
			if nextCursor ~= nil and nextCursor ~= "" then
				if type(nextCursor) ~= "string" or cursors[nextCursor] then
					fail(state, tr("Invalid session cursor", "会话分页游标无效"))
					return
				end
				cursors[nextCursor] = true
				page(nextCursor)
				return
			end
			for id in state.selected do
				if not seen[id] then
					state.selected[id] = nil
				end
			end
			state.sessions = rows
			state.loading = false
			state.cx:render()
		end)
	end
	page(nil)
end

local function refresh(state: State)
	if state.codexHome == "" then
		state.error = tr("Missing --codex-home path", "缺少 --codex-home 路径")
		return
	end
	state.confirming = false
	state.error = nil
	state.loading = true
	if state.child then
		list_sessions(state)
		return
	end
	local path = find_codex_acp()
	if not path then
		state.loading = false
		state.error = tr("Set up Codex in Tern or set TERN_CODEX_ACP.", "请先在 Tern 中安装 Codex 或设置 TERN_CODEX_ACP。")
		return
	end

	local child
	local ok, err = pcall(function()
		child = tern.process.spawn({ "node", path }, {
			env = if state.codexHome then { CODEX_HOME = state.codexHome } else nil,
			stdout = function(line: string)
				if state.child == child and alive(state) then
					on_line(state, line)
				end
			end,
			exit = function(res: any)
				if state.child == child and alive(state) then
					state.child = nil
					fail(state, tr("codex-acp exited ", "codex-acp 已退出 ") .. tostring(res.status))
				end
			end,
		})
	end)
	if not ok then
		state.loading = false
		state.error = tostring(err)
		return
	end
	state.child = child
	-- With sessionIndex negotiated, session/delete can permanently remove
	-- a thread. Only use the explicit archive extension.
	request(state, "initialize", {
		protocolVersion = 1,
		clientCapabilities = {
			_meta = { jetbrains = { air = { version = 1, capabilities = { "sessionIndex" } } } },
		},
		clientInfo = { name = "tern-acp-sessions", version = "0.1.0" },
	}, function(res, initErr)
		local meta = res and res._meta
		local jb = type(meta) == "table" and meta.jetbrains
		local air = type(jb) == "table" and jb.air
		local caps = type(air) == "table" and air.capabilities
		if type(caps) ~= "table" or not table.find(caps, "sessionArchive") then
			fail(state, initErr or tr("Update codex-acp for archive support.", "请升级 codex-acp 以支持归档。"))
			return
		end
		list_sessions(state)
	end)
end

local function selected_ids(state: State): { string }
	local ids: { string } = {}
	for _, s in state.sessions do
		if state.selected[s.sessionId] then
			table.insert(ids, s.sessionId)
		end
	end
	return ids
end

local function archive(state: State, ids: { string })
	local progress = { done = 0, total = #ids }
	state.progress = progress
	state.confirming = false
	local failed = 0
	local function step()
		local id = ids[progress.done + 1]
		if not id then
			state.progress = nil
			state.message = tr("Archived ", "已归档 ") .. (progress.done - failed)
			if failed > 0 then
				state.message ..= tr(", failed ", "，失败 ") .. failed
			end
			refresh(state)
			state.cx:render()
			return
		end
		request(state, "_session/archive", { sessionId = id }, function(_, err)
			progress.done += 1
			if err then
				failed += 1
				state.failure = state.failure or err
			else
				state.selected[id] = nil
			end
			step()
			state.cx:render()
		end)
	end
	step()
end

local function act(state: State, action: string)
	if state.loading or state.progress then
		return
	end
	state.message = nil
	state.failure = nil
	if action == "refresh" then
		refresh(state)
	elseif action == "archive" and not state.error then
		local ids = selected_ids(state)
		if #ids == 0 then
			return
		end
		if state.confirming then
			archive(state, ids)
		else
			state.confirming = true
		end
	else
		state.confirming = false
		if action == "clear" then
			state.selected = {}
		elseif action == "select_all" and not state.error then
			for _, s in state.sessions do
				state.selected[s.sessionId] = true
			end
		end
	end
end

local function row_view(s: SessionRow, selected: boolean, busy: boolean): Node
	local meta = short_cwd(s.cwd)
	local when = age(s.updatedAt)
	if when ~= "" then
		if meta ~= "" then
			meta ..= " · " .. when
		else
			meta = when
		end
	end
	local label: { Node | string } = {
		ui.el("input", {
			type = "checkbox",
			name = "session",
			value = s.sessionId,
			checked = selected,
			disabled = busy,
		}),
		ui.el("span", { class = "ttl", text = s.title }),
	}
	if meta ~= "" then
		table.insert(label, ui.el("span", { class = "meta", text = meta }))
	end
	local node = ui.el("label", { class = "opt", key = s.sessionId }, label)
	return node
end

tern.block.define("sessions", {
	font = "sans",

	init = function(cx: BlockCx, args: { string }, _saved: any): State
		local previous = running[cx.pane]
		if previous then
			retire(previous)
		end
		local state: State = {
			cx = cx, nextId = 0, sessions = {}, selected = {}, confirming = false, loading = false,
		}
		for i, arg in args do
			if arg == "--codex-home" then
				state.codexHome = args[i + 1] or ""
			elseif arg:sub(1, 13) == "--codex-home=" then
				state.codexHome = arg:sub(14)
			end
		end
		running[cx.pane] = state
		refresh(state)
		return state
	end,

	unmount = retire,

	title = function(state: State): string
		return tr("Codex Sessions", "Codex 会话") .. " (" .. #state.sessions .. ")"
	end,

	view = function(state: State, _cx: BlockCx): BlockView
		local main: { Node } = {}
		local count = #selected_ids(state)
		local progress = state.progress
		local busy = state.loading or progress ~= nil
		local locked = busy or state.error ~= nil
		if #state.sessions > 0 then
			local rows: { Node } = {}
			for _, s in state.sessions do
				table.insert(rows, row_view(s, state.selected[s.sessionId] == true, locked))
			end
			table.insert(main, ui.el("form", { class = "sessions" }, rows))
		elseif not locked then
			table.insert(main, ui.text({ ui.span(tr("No unarchived sessions.", "没有可归档的会话。"), "muted") }))
		end

		local dock: { Node } = {}
		if state.error then
			table.insert(dock, ui.text({ ui.span(state.error, "warning") }))
		elseif progress then
			table.insert(dock, ui.progress(progress.done / progress.total, tr("Archiving ", "正在归档 ") .. progress.done .. "/" .. progress.total))
		elseif state.loading then
			table.insert(dock, ui.progress(nil, tr("Loading sessions…", "正在加载会话…")))
		elseif state.confirming then
			table.insert(dock, ui.text({ ui.span(tr("Enter to confirm · Esc to cancel", "回车确认 · Esc 取消"), "muted") }))
		elseif state.message then
			local message = state.message .. (if state.failure then " · " .. state.failure else "")
			table.insert(dock, ui.text({ ui.span(message, if state.failure then "warning" else "success") }))
		end
		local label = if state.confirming then tr("Confirm archive", "确认归档") else tr("Archive", "归档所选")
		if count > 0 then
			label ..= " (" .. count .. ")"
		end
		table.insert(dock, ui.row({
			ui.button(label, {
				variant = if state.confirming then "danger" else "primary",
				disabled = locked or count == 0,
				actions = { click = "archive" },
			}),
			ui.button(tr("Refresh", "刷新"), { disabled = busy, actions = { click = "refresh" } }),
			ui.button(tr("All", "全选"), { variant = "quiet", disabled = locked or #state.sessions == 0, actions = { click = "select_all" } }),
			ui.button(tr("Clear", "清空"), { variant = "quiet", disabled = busy or count == 0, actions = { click = "clear" } }),
		}))
		return { main = ui.col(main), dock = ui.col(dock) }
	end,

	key = function(state: State, key: Key): boolean
		if key.ctrl or key.alt or key.meta then
			return false
		end
		local k = key.text or key.name
		if k == "d" then
			-- A held key must never confirm its own request.
			if not state.confirming then
				act(state, "archive")
			end
		elseif state.confirming and key.name == "enter" then
			act(state, "archive")
		elseif state.confirming and key.name == "escape" then
			state.confirming = false
		elseif k == "r" then
			act(state, "refresh")
		elseif k == "a" then
			act(state, "select_all")
		elseif k == "c" then
			act(state, "clear")
		else
			return false
		end
		return true
	end,

	event = function(state: State, ev: UiEvent)
		if ev.ev == "action" and ev.act then
			act(state, ev.act)
		elseif ev.ev == "change" and ev.name == "session" and type(ev.value) == "string" then
			if not state.loading and not state.progress and not state.error then
				state.confirming = false
				state.selected[ev.value] = if ev.checked then true else nil
			end
		end
	end,
})

tern.on("unload", function()
	for _, state in running do
		retire(state)
	end
end)
