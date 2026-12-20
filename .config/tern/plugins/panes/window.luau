local function share(node, pane)
	if not node.split then
		return nil
	end
	if node[2].pane == pane then
		return 1 - node.ratio
	end
	return share(node[1], pane) or share(node[2], pane)
end

-- Tern resizes shell splits in cells, not percentages. Measure one cell
-- and account for the new pane width/height when moving the divider again.
local function size(cx, tab, pane, direction, target)
	local before = share(cx.session:layout(tab).root, pane)
	if not before or before <= target then
		return
	end
	cx.layout:resize(pane, direction, 1)
	local after = share(cx.session:layout(tab).root, pane)
	local step = (before - after) * after / before
	if step > 0 then
		cx.layout:resize(pane, direction, (after - target) / step)
	end
end

local function main_pane(cx, focused, panes)
	if focused.pane ~= panes.pi and focused.pane ~= panes.term then
		return focused.pane
	end
	for _, p in ipairs(cx.session:panes()) do
		if p.tab == focused.tab and p.pane ~= panes.pi and p.pane ~= panes.term then
			return p.pane
		end
	end
end

local function toggle(kind, direction, launch)
	return function(cx)
		local focused = cx.session:pane("@focused")
		local tab = focused.tab
		local key = tostring(tab)
		local panes = tern.kv.get(key) or {}
		local main = main_pane(cx, focused, panes)
		if not main then
			return cx:toast("info", "No main pane in this tab")
		end

		local pane = panes[kind] and cx.session:pane(panes[kind])
		if pane and pane.tab == tab then
			assert(cx.layout:park(pane.pane))
			return cx.layout:focus(main)
		elseif pane and pane.parked then
			assert(cx.layout:move(pane.pane, main, direction))
		else
			panes[kind] = assert(cx.layout:split(main, direction, launch))
			tern.kv.set(key, panes)
		end

		-- Move the bottom terminal under main so Pi spans the full height.
		if kind == "pi" and panes.term and cx.session:tab_of(panes.term) == tab then
			cx.layout:move(panes.term, main, "down", { focus = false })
			size(cx, tab, panes.term, "down", 0.30)
		end
		size(cx, tab, panes[kind], direction, kind == "pi" and 0.35 or 0.30)
	end
end

tern.on("tab_closed", function(event)
	tern.kv.set(tostring(event.tab), nil)
end)

local pi = { command = '"$HOME/.local/bin/mise" exec -- pi' }
tern.command({ id = "toggle_pi", title = "Toggle Pi sidebar", run = toggle("pi", "right", pi) })
tern.command({ id = "toggle_term", title = "Toggle bottom terminal", run = toggle("term", "down") })

-- Tern reports the shell command before zsh expands aliases.
local pass_through = { n = true, nvim = true, vim = true, t = true, tmux = true }

for key, direction in pairs({ h = "left", j = "down", k = "up", l = "right" }) do
	tern.command({
		id = direction,
		title = "Focus pane " .. direction,
		run = function(cx)
			local pane = cx.session:pane("@focused")
			if pass_through[pane.program] then
				cx:run(pane.pane, string.char(string.byte(key) - 96))
			else
				cx:action("focus_pane:" .. direction)
			end
		end,
	})
end
