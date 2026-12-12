local api = vim.api
local diff = require("step_review.diff")
local make_sidebar = require("step_review.sidebar")
local ui = require("step_review.ui")

local M = {}

local function selection()
  local line = vim.fn.line(".")
  if not vim.fn.mode():match("[vV\22]") then return line, line end
  local anchor = vim.fn.line("v")
  vim.cmd("normal! \27")
  return math.min(line, anchor), math.max(line, anchor)
end

local function display_path(path)
  if not path or path == "" then return "" end
  if path:sub(1, 1) ~= "/" then return path end
  local cwd = vim.uv.fs_realpath(vim.fn.getcwd()) or vim.fn.getcwd()
  if cwd ~= "" and path:sub(1, #cwd + 1) == cwd .. "/" then
    return path:sub(#cwd + 2)
  end
  local home = vim.env.HOME or vim.fn.expand("~")
  if home ~= "" and path:sub(1, #home + 1) == home .. "/" then
    return "~/" .. path:sub(#home + 2)
  end
  return path:gsub("^/+", "")
end

local function make_entry(raw, verdict, edited_content)
  return {
    path = raw.path,
    reason = raw.reason or "",
    original = raw.original,
    proposed = raw.proposed,
    verdict = verdict,
    edited_content = edited_content,
  }
end

function M.open(review, transport, opts)
  opts = opts or {}
  local origin = api.nvim_get_current_tabpage()
  local saved = (type(review.draft) == "table" and review.draft) or opts.saved_draft
  local verdicts = saved and type(saved.verdicts) == "table" and saved.verdicts or {}
  local edits = saved and type(saved.edits) == "table" and saved.edits or {}

  local files, notes = {}, {}
  for _, raw in ipairs(review.files or {}) do
    table.insert(files, make_entry(raw, verdicts[raw.path], edits[raw.path]))
  end
  local saved_idx = saved and files[saved.index] and saved.index
  for _, n in ipairs(saved and type(saved.notes) == "table" and saved.notes or {}) do
    table.insert(notes, vim.deepcopy(n))
  end
  local state = { files = files, index = saved_idx, turn_done = review.turnDone ~= false }

  local tab, group, engine, sidebar, ask
  local finished, ready_done, keys_installed = false, false, false

  local function counts()
    local app, dis, pend = 0, 0, 0
    for _, f in ipairs(state.files) do
      if f.verdict == "approved" then app = app + 1
      elseif f.verdict == "disapproved" then dis = dis + 1
      else pend = pend + 1 end
    end
    return app, dis, pend
  end

  local function ordered_files()
    if sidebar then return sidebar.file_order() end
    local out = {}
    for i = 1, #state.files do out[i] = i end
    return out
  end

  local function pos_in_order(order, idx)
    for pos, i in ipairs(order) do if i == idx then return pos end end
    return 1
  end

  local function current_side()
    local s = engine and engine.get_session() or nil
    if s and s.original and api.nvim_get_current_buf() == s.original.bufnr and s.original.bufnr ~= s.modified.bufnr then
      return "original"
    end
    return "proposal"
  end

  local function render_winbars()
    if not tab or not api.nvim_tabpage_is_valid(tab) or api.nvim_get_current_tabpage() ~= tab then return end
    local s, f = engine.get_session(), state.files[state.index]
    if not s or not f then return end

    local esc = display_path(f.path):gsub("%%", "%%%%")
    local has_left = s.original and s.original.winid and api.nvim_win_is_valid(s.original.winid) and s.original.winid ~= (s.modified and s.modified.winid)
    if has_left then vim.wo[s.original.winid].winbar = " ORIGINAL · " .. esc .. " " end

    if s.modified and s.modified.winid and api.nvim_win_is_valid(s.modified.winid) then
      local tag = f.verdict == "approved" and "APPROVED ✓"
        or (f.verdict == "disapproved" and "DISAPPROVED ✗"
          or (diff.is_new(f) and "UNREVIEWED · NEW" or "UNREVIEWED"))
      local order = ordered_files()
      local pos = #state.files > 1 and (" (%d/%d)"):format(pos_in_order(order, state.index), #state.files) or ""
      local ed = engine.is_edited(f) and " [edited]" or ""
      local cc = ui.comment_count(notes, f.path)
      local ctag = cc > 0 and (" 💬" .. cc) or ""
      vim.wo[s.modified.winid].winbar = (" %s · %%<%s%s%s%s %%=Space r menu "):format(tag, esc, pos, ed, ctag)
    end
  end

  local function render_bars(sync_cursor)
    if api.nvim_get_current_tabpage() ~= tab then return end
    render_winbars()
    if sidebar.is_open() then sidebar.render(sync_cursor) end
  end

  local function export_draft()
    local v, e = {}, {}
    for _, f in ipairs(state.files) do
      if f.verdict then v[f.path] = f.verdict end
      if engine and engine.is_edited(f) then e[f.path] = engine.contents(f) end
    end
    return { verdicts = v, index = state.index, notes = ui.export_comments(notes), edits = next(e) and e or nil }
  end

  local function close_session(reply)
    if finished then return end
    finished = true
    local draft = not reply and export_draft() or nil
    if ask then ask.dismiss() end
    if sidebar then sidebar.destroy() end
    transport.decide(reply, draft)
    if opts.on_leave then opts.on_leave(true) end
    if tab and api.nvim_tabpage_is_valid(tab) then pcall(vim.cmd, api.nvim_tabpage_get_number(tab) .. "tabclose") end
    if api.nvim_tabpage_is_valid(origin) then pcall(api.nvim_set_current_tabpage, origin) end
  end

  local function select_file(idx, focus_diff, sync_cursor)
    if idx == state.index then
      if focus_diff ~= false then engine.focus_modified() end
      return
    end
    state.index = math.max(1, math.min(idx, #state.files))
    if sidebar then sidebar.reveal(state.index) end
    local prev = api.nvim_get_current_win()
    if focus_diff ~= false then engine.focus_modified() end
    engine.show_file(state.files[state.index], true, focus_diff ~= false)
    engine.arrange()
    if sidebar then sidebar.pin_width() end
    engine.reapply_keys()
    render_bars(sync_cursor)
    if focus_diff == false and sidebar and sidebar.is_open() and api.nvim_win_is_valid(prev) then
      api.nvim_set_current_win(prev)
    elseif focus_diff ~= false then
      engine.focus_modified()
    end
  end

  local function file_nav(delta)
    local order = ordered_files()
    if #order > 1 then
      local pos = pos_in_order(order, state.index)
      select_file(order[((pos - 1 + delta) % #order) + 1], true, true)
    end
  end

  local function mark(verdict)
    local f = state.files[state.index]
    if not f then return end
    local in_sb = sidebar and api.nvim_get_current_buf() == sidebar.buf
    if f.verdict == verdict then f.verdict = nil; return render_bars() end
    f.verdict = verdict
    local order = ordered_files()
    local pos = pos_in_order(order, state.index)
    for off = 1, #order do
      local i = order[((pos - 1 + off) % #order) + 1]
      if not state.files[i].verdict then return select_file(i, not in_sb, true) end
    end
    render_bars()
  end

  local function approve_all()
    for _, f in ipairs(state.files) do if not f.verdict then f.verdict = "approved" end end
    render_bars()
  end

  local function submit()
    ui.open_submit(state.files, notes, function(extra_note)
      local approved, disapproved = {}, {}
      for i, f in ipairs(state.files) do
        if f.verdict == "approved" then table.insert(approved, { index = i - 1, content = engine.contents(f) })
        elseif f.verdict == "disapproved" then table.insert(disapproved, i - 1) end
      end
      local fb = {}
      if #notes > 0 then table.insert(fb, ui.format_feedback(notes)) end
      if extra_note and vim.trim(extra_note) ~= "" then table.insert(fb, vim.trim(extra_note)) end
      close_session({ action = "submit", approved = approved, disapproved = disapproved, feedback = #fb > 0 and table.concat(fb, "\n\n") or nil })
    end, display_path)
  end

  local function ask_context()
    local f = state.files[state.index]
    if not f then return nil end
    local first, last = selection()
    local s = current_side()
    return { buf = api.nvim_get_current_buf(), file = f.path, side = s, first = first, last = last, excerpt = engine.context(f, s, first, last) }
  end

  local function add_comment()
    local f = state.files[state.index]
    if not f then return end
    if sidebar and api.nvim_get_current_buf() == sidebar.buf then engine.focus_modified() end
    local first, last = selection()
    ui.edit_comment(notes, f.path, current_side(), first, last, { on_change = render_bars })
  end

  ask = ui.create_ask(transport, function(info, q)
    if info and info.file then
      ui.edit_comment(notes, info.file, info.side, info.first, info.last, { buf = info.buf, prefill = { q }, on_change = render_bars })
    end
  end)

  local function show_menu()
    local f, app, dis, pend = state.files[state.index], counts()
    ui.open_menu({
      filename = f and vim.fs.basename(f.path) or "review",
      total = #state.files, approved = app, disapproved = dis, pending = pend, comments = #notes,
      approve = function() mark("approved") end,
      disapprove = function() mark("disapproved") end,
      approve_all = approve_all, comment = add_comment, submit = submit,
      ask = function() if sidebar and api.nvim_get_current_buf() == sidebar.buf then engine.focus_modified() end; ask.pick(ask_context) end,
      cancel = function() close_session({ action = "cancel" }) end,
      hide = function() close_session(nil) end,
    })
  end

  sidebar = make_sidebar(state, {
    counts = counts,
    display_path = display_path,
    file_stats = function(f) return engine.file_stats(f) end,
    comment_count = function(p) return ui.comment_count(notes, p) end,
    select = select_file, file_nav = file_nav,
    arrange = function() if engine then engine.arrange() end end,
    focus_diff = function() if engine then engine.focus_modified() end end,
    approve = function() mark("approved") end,
    disapprove = function() mark("disapproved") end,
    approve_all = approve_all, submit = submit, comment = add_comment,
    ask = function() engine.focus_modified(); ask.pick(ask_context) end,
    cancel = function() close_session({ action = "cancel" }) end,
    hide = function() close_session(nil) end,
    menu = show_menu,
  })

  local function jump_hunk(dir)
    local f = state.files[state.index]
    if f and diff.is_new(f) then return file_nav(dir) end
    local s, line, on_orig = engine.get_session(), vim.fn.line("."), current_side() ~= "proposal"
    for _, ch in ipairs(s and s.changes or {}) do
      local st = on_orig and ch.original.start_line or ch.modified.start_line
      if (dir > 0 and st > line) or (dir < 0 and st < line) then return dir > 0 and engine.next_hunk() or engine.prev_hunk() end
    end
    if #state.files > 1 then file_nav(dir) elseif dir > 0 then engine.next_hunk() else engine.prev_hunk() end
  end

  local function install_keys()
    if keys_installed or not engine or not engine.get_session() then return end
    keys_installed = true
    local map = engine.set_keymap
    map("n", "]f", function() file_nav(1) end)
    map("n", "[f", function() file_nav(-1) end)
    map("n", "]c", function() jump_hunk(1) end)
    map("n", "[c", function() jump_hunk(-1) end)
    map("n", "<leader>b", sidebar.toggle)
    map("n", "<leader>e", sidebar.focus)
    map("n", "<Tab>", sidebar.focus)
    map("n", "<leader>r", show_menu)
    map({ "n", "x" }, "<leader>c", add_comment)
    map({ "n", "x" }, "<leader>p", function() ask.pick(ask_context) end)
    map("n", "<leader>a", function() mark("approved") end)
    map("n", "<leader>d", function() mark("disapproved") end)
    map("n", "<leader>A", approve_all)
    map("n", "<leader>s", submit)
    map("n", "<leader>q", function() close_session({ action = "cancel" }) end)
    map("n", "q", function() close_session(nil) end)
  end

  local function on_ready(ready_tab)
    if ready_done then return end
    ready_done = true
    tab = ready_tab
    -- CodeDiff clears both winbars on entry. Restore them without rebuilding the sidebar.
    api.nvim_create_autocmd({ "WinEnter", "BufEnter", "BufWinEnter" }, {
      group = group,
      callback = function(ev) if ev.buf ~= sidebar.buf then render_winbars() end end,
    })
    install_keys()
    local cur = state.files[state.index]
    if diff.is_new(cur) then engine.show_file(cur, false) else engine.lock_original() end
    if vim.o.columns >= 100 then sidebar.open() end
    engine.focus_modified()
    engine.reapply_keys()
    render_bars(true)
  end

  state.index = saved_idx or ordered_files()[1]
  engine = diff.create_session(state.files, {
    start_index = state.index,
    on_ready = function(t) if engine then on_ready(t) else vim.schedule(function() on_ready(t) end) end end,
    on_buf_loaded = function(f, is_prop, b) ui.attach_comments(notes, f.path, is_prop, b) end,
  })
  tab = engine.tab
  group = api.nvim_create_augroup("StepReviewTab" .. tab, { clear = true })

  api.nvim_create_autocmd({ "TabEnter", "TextChanged", "TextChangedI", "InsertLeave" }, {
    group = group, callback = function(ev) if not sidebar or ev.buf ~= sidebar.buf then render_bars() end end,
  })
  api.nvim_create_autocmd("VimResized", {
    group = group, callback = function() if api.nvim_get_current_tabpage() == tab and sidebar.is_open() then sidebar.pin_width(); sidebar.render() end end,
  })
  api.nvim_create_autocmd("User", {
    group = group, pattern = "CodeDiffRender",
    callback = function(ev) if ev.data and ev.data.tabpage == tab then install_keys(); if sidebar then sidebar.pin_width() end; engine.reapply_keys(); render_bars() end end,
  })
  api.nvim_create_autocmd("User", {
    group = group, pattern = "CodeDiffClose",
    callback = function(ev)
      if not ev.data or ev.data.tabpage ~= tab then return end
      pcall(api.nvim_del_augroup_by_id, group)
      if ask then ask.dismiss() end
      if sidebar then sidebar.destroy() end
      if not finished then finished = true; transport.decide(nil, export_draft()); if opts.on_leave then opts.on_leave(true) end end
      vim.schedule(engine.cleanup)
    end,
  })

  if engine.get_session() then on_ready(tab) end
  return {
    tab = tab,
    close = function() close_session(nil) end,
    on_event = function(ev)
      if ev.type == "file_added" and ev.file then
        local entry = make_entry(ev.file)
        table.insert(state.files, entry)
        engine.register({ entry })
        render_bars()
      elseif ev.type == "file_updated" and ev.file and type(ev.index) == "number" then
        local t = state.files[ev.index + 1]
        if t then t.verdict = nil; engine.update_file(t, ev.file.proposed, ev.file.reason); if state.index == ev.index + 1 then engine.refresh() end; render_bars() end
      elseif ev.type == "turn_done" then
        state.turn_done = true
        render_bars()
      else
        ask.on_event(ev)
      end
    end,
  }
end

return M
