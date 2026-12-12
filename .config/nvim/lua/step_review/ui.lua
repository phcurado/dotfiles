local api = vim.api
local ns_comments = api.nvim_create_namespace("step_review_comments")
local ns_ui = api.nvim_create_namespace("step_review_ui")

local M = {}

-- Shared floating window primitive (auto-closes on WinLeave so no popup can linger across diffs)
local function float(title, lines, opts)
  opts = opts or {}
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = opts.editable or false

  local width = math.min(opts.width or 68, math.max(24, vim.o.columns - 6))
  local height = math.max(1, math.min(opts.height or #lines, math.max(3, vim.o.lines - 6)))
  local cfg = {
    relative = opts.relative or (opts.editable and "cursor" or "editor"),
    width = width, height = height, style = "minimal", border = "rounded",
    title = title and (" " .. title .. " ") or nil, title_pos = "left",
    footer = opts.footer and (" " .. opts.footer .. " ") or nil, footer_pos = opts.footer and "right" or nil,
    zindex = 60,
  }
  if cfg.relative == "cursor" then
    cfg.row, cfg.col = 1, 0
  else
    cfg.row = math.max(1, math.floor((vim.o.lines - height) / 2) - 1)
    cfg.col = math.max(0, math.floor((vim.o.columns - width) / 2))
  end

  local win = api.nvim_open_win(buf, true, cfg)
  vim.wo[win].wrap, vim.wo[win].linebreak = true, true
  local function close()
    if opts.editable then pcall(vim.cmd.stopinsert) end
    if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
  end
  if not opts.no_default_close then
    vim.keymap.set("n", "<Esc>", close, { buffer = buf, silent = true })
    vim.keymap.set("n", "q", close, { buffer = buf, silent = true })
  end
  api.nvim_create_autocmd("WinLeave", {
    buffer = buf,
    once = true,
    callback = function()
      vim.schedule(opts.on_leave or close)
    end,
  })
  return buf, win, close
end

-- Inline comments (aligned end-of-line virt_text + gutter sign, never shifts side-by-side diffs)
local function note_range(note)
  if note.buf and api.nvim_buf_is_valid(note.buf) and note.id then
    local pos = api.nvim_buf_get_extmark_by_id(note.buf, ns_comments, note.id, { details = true })
    if pos and pos[1] then return pos[1] + 1, math.max(pos[1] + 1, (pos[3] and pos[3].end_row) or (pos[1] + 1)) end
  end
  return note.first or 1, note.last or 1
end

local function comment_preview(lines)
  local first = ""
  for _, l in ipairs(lines or {}) do
    local t = vim.trim(l)
    if t ~= "" then first = t; break end
  end
  if #first > 48 then first = first:sub(1, 47) .. "…" end
  if #lines > 1 then first = first .. (" (+%d)"):format(#lines - 1) end
  return "  💬 " .. first
end

local function mark_note(note, first, last)
  if not note.buf or not api.nvim_buf_is_valid(note.buf) then return end
  local lc = api.nvim_buf_line_count(note.buf)
  local srow = math.max(0, math.min(first - 1, lc - 1))
  note.id = api.nvim_buf_set_extmark(note.buf, ns_comments, srow, 0, {
    id = note.id,
    end_row = math.max(srow + 1, math.min(last, lc)),
    end_col = 0,
    virt_text = { { comment_preview(note.lines), "DiagnosticInfo" } },
    virt_text_pos = "eol",
    sign_text = "💬",
    sign_hl_group = "DiagnosticInfo",
  })
end

function M.edit_comment(notes, path, side, first, last, opts)
  opts = opts or {}
  local source = opts.buf or api.nvim_get_current_buf()
  local idx, start, finish
  for i, n in ipairs(notes) do
    if n.buf == source or (not n.buf and n.path == path and n.side == side) then
      local a, b = note_range(n)
      if a <= first and first <= b then idx, start, finish = i, a, b break end
    end
  end
  local note = notes[idx] or { buf = source, path = path, side = side, first = first, last = last }
  note.buf = source
  local initial = note.lines or opts.prefill or {}

  local closed = false
  local buf, close

  local function save()
    if not buf or not api.nvim_buf_is_valid(buf) then return end
    vim.bo[buf].modified = false
    local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
    if vim.trim(table.concat(lines, "\n")) == "" then
      if idx then
        if api.nvim_buf_is_valid(source) and note.id then pcall(api.nvim_buf_del_extmark, source, ns_comments, note.id) end
        table.remove(notes, idx)
        idx, note.id = nil, nil
      end
    else
      note.lines, note.first, note.last = lines, start or first, finish or last
      mark_note(note, note.first, note.last)
      if not idx then table.insert(notes, note); idx = #notes end
    end
    if opts.on_change then opts.on_change() end
  end

  local function done(do_save)
    if closed then return end
    closed = true
    if do_save then save() end
    close()
  end

  local loc = first == last and ("%s:%d"):format(vim.fs.basename(path), first) or ("%s:%d-%d"):format(vim.fs.basename(path), first, last)
  buf, _, close = float("Comment · " .. loc, initial, {
    editable = true, height = math.max(4, #initial + 2), width = 64,
    footer = ":w / <C-s> / <CR> save · <C-c> discard",
    no_default_close = true,
    on_leave = function() done(true) end,
  })
  api.nvim_buf_set_name(buf, "review-comment://" .. buf)
  vim.bo[buf].buftype, vim.bo[buf].modified = "acwrite", false

  api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buf,
    callback = function()
      save()
      vim.schedule(function() done(false) end)
    end,
  })
  for _, k in ipairs({ "<CR>", "q" }) do vim.keymap.set("n", k, function() done(true) end, { buffer = buf, silent = true }) end
  vim.keymap.set({ "n", "i" }, "<C-s>", function() done(true) end, { buffer = buf, silent = true })
  vim.keymap.set({ "n", "i" }, "<C-c>", function() done(false) end, { buffer = buf, silent = true })
  vim.cmd.startinsert({ bang = true })
end

function M.export_comments(notes)
  local out = {}
  for _, n in ipairs(notes) do
    local a, b = note_range(n)
    table.insert(out, { path = n.path, side = n.side, first = a, last = b, lines = vim.deepcopy(n.lines) })
  end
  return out
end

function M.attach_comments(notes, path, is_prop, buf)
  local side = is_prop and "proposal" or "original"
  for _, n in ipairs(notes) do
    if n.path == path and n.side == side and (not n.buf or not api.nvim_buf_is_valid(n.buf)) then
      n.buf, n.id = buf, nil
      mark_note(n, n.first, n.last)
    end
  end
end

function M.comment_count(notes, path)
  local n = 0
  for _, item in ipairs(notes) do if item.path == path then n = n + 1 end end
  return n
end

function M.format_feedback(notes)
  local out = {}
  for _, n in ipairs(notes) do
    local a, b = note_range(n)
    local loc = a == b and ("%s:%d (%s)"):format(n.path, a, n.side) or ("%s:%d-%d (%s)"):format(n.path, a, b, n.side)
    table.insert(out, loc .. "\n" .. table.concat(n.lines, "\n"))
  end
  return table.concat(out, "\n\n")
end

-- Interactive Action Menu (<Space>r / ?)
function M.open_menu(ctx)
  local items = {
    { "a", "Approve this file", "mark ✓ & jump to next", ctx.approve },
    { "d", "Disapprove this file", "mark ✗ & jump to next", ctx.disapprove },
  }
  if ctx.pending > 0 and ctx.total > 1 then
    table.insert(items, { "A", ("Approve all (%d left)"):format(ctx.pending), "mark all pending ✓", ctx.approve_all })
  end
  vim.list_extend(items, {
    { "c", "Comment on line", "add inline feedback for Pi", ctx.comment },
    { "S", "Submit review", ("%d ✓ · %d ✗ · %d notes"):format(ctx.approved, ctx.disapproved, ctx.comments), ctx.submit },
    { "p", "Ask Pi about code", "why / simplify / impact / custom", ctx.ask },
    { "x", "Discard review", "reject everything without applying", ctx.cancel },
    { "h", "Close tab", "reopen anytime with Ctrl-a r", ctx.hide },
  })

  local lines = {}
  for _, it in ipairs(items) do
    table.insert(lines, ("  %s   %s%s%s"):format(it[1], it[2], string.rep(" ", math.max(1, 23 - #it[2])), it[3]))
  end
  table.insert(lines, "")
  table.insert(lines, "  CodeDiff: g? help · gc compact · t inline/split · ]c/[c hunk · Space b")

  local buf, win, close = float(("Review · %s"):format(ctx.filename), lines, { width = 74, height = #lines, footer = "key or <CR> · q close" })
  for i = 1, #items do
    api.nvim_buf_set_extmark(buf, ns_ui, i - 1, 2, { end_col = 3, hl_group = "Special" })
    api.nvim_buf_set_extmark(buf, ns_ui, i - 1, 6, { end_col = 29, hl_group = "Title" })
    api.nvim_buf_set_extmark(buf, ns_ui, i - 1, 29, { end_col = #lines[i], hl_group = "Comment" })
  end
  api.nvim_buf_set_extmark(buf, ns_ui, #lines - 1, 0, { line_hl_group = "Comment" })
  api.nvim_win_set_cursor(win, { 1, 0 })

  local function run(it) if it then close(); vim.schedule(it[4]) end end
  for _, it in ipairs(items) do vim.keymap.set("n", it[1], function() run(it) end, { buffer = buf, silent = true, nowait = true }) end
  vim.keymap.set("n", "<CR>", function() run(items[vim.fn.line(".")]) end, { buffer = buf, silent = true })
  vim.keymap.set("n", "<leader>r", close, { buffer = buf, silent = true })
  vim.keymap.set("n", "?", close, { buffer = buf, silent = true })
end

-- Submit Review Modal (<Space>s / S)
function M.open_submit(files, notes, on_submit, format_path)
  local fmt = format_path or function(p) return p end
  local app, rej, pend = {}, {}, {}
  for _, f in ipairs(files) do
    local p = fmt(f.path)
    if f.verdict == "approved" then table.insert(app, p)
    elseif f.verdict == "disapproved" then table.insert(rej, p)
    else table.insert(pend, p) end
  end

  local lines, hls = {}, {}
  local function add(t, h) table.insert(lines, t); if h then hls[#lines] = h end end
  local function section(icon, label, list, hl, suffix)
    if #list == 0 then return end
    add(("  %s %s (%d)%s"):format(icon, label, #list, suffix or ""), hl)
    for _, p in ipairs(list) do add("      " .. p, "Normal") end
  end
  section("✓", "Approved", app, "CodeDiffStatusAdded")
  section("✗", "Rejected", rej, "CodeDiffStatusDeleted")
  section("○", "Pending", pend, "DiagnosticWarn", "  (not applied)")
  if #notes > 0 then add(("  💬 Comments: %d inline comment(s)"):format(#notes), "DiagnosticInfo") end
  if #app == 0 and #rej == 0 and #notes == 0 then add("  No files marked yet.", "Comment") end

  local can_send = #app > 0 or #rej > 0 or #notes > 0
  local btns = {}
  if can_send then table.insert(btns, "[Enter] Submit") end
  if #pend > 0 then table.insert(btns, "[a] Approve pending & submit") end
  table.insert(btns, "[n] Add note & submit")
  table.insert(btns, "[q] Back")
  add("")
  add("  " .. table.concat(btns, "   "), "Comment")

  local buf, _, close = float("Submit Review", lines, { width = 76, height = #lines, footer = "Esc / q back" })
  for r, h in pairs(hls) do api.nvim_buf_set_extmark(buf, ns_ui, r - 1, 0, { line_hl_group = h }) end

  local function finish(approve_pending, note)
    close()
    if approve_pending then for _, f in ipairs(files) do if not f.verdict then f.verdict = "approved" end end end
    vim.schedule(function() on_submit(note) end)
  end
  vim.keymap.set("n", "<CR>", function() finish(not can_send) end, { buffer = buf, silent = true })
  vim.keymap.set("n", "s", function() finish(not can_send) end, { buffer = buf, silent = true })
  if #pend > 0 then vim.keymap.set("n", "a", function() finish(true) end, { buffer = buf, silent = true }) end
  vim.keymap.set("n", "n", function()
    local msg = vim.trim(vim.fn.input("Review note: "))
    if msg ~= "" then finish(false, msg) end
  end, { buffer = buf, silent = true })
end

-- Live Streaming Ask Pi (<Space>p / p)
local ASK_CHOICES = {
  { "1", "Why is this needed?", "Why is this change needed?" },
  { "2", "Can this be simpler?", "Can this be simpler while preserving behavior?" },
  { "3", "What does this affect?", "Which callers or dependencies does this affect?" },
  { "4", "Custom question…", nil },
}

function M.create_ask(transport, on_promote)
  local req_id, active = 0, nil

  local function dismiss()
    if not active then return end
    local cur = active
    active = nil
    if cur.streaming and transport.ask_cancel then transport.ask_cancel(cur.id) end
    cur.close()
  end

  local function render(text, footer)
    if not active or not api.nvim_buf_is_valid(active.buf) then return end
    vim.bo[active.buf].modifiable = true
    api.nvim_buf_set_lines(active.buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
    vim.bo[active.buf].modifiable = false
    if api.nvim_win_is_valid(active.win) then
      local w = math.max(10, api.nvim_win_get_width(active.win) - 2)
      local h = 0
      for _, l in ipairs(api.nvim_buf_get_lines(active.buf, 0, -1, false)) do h = h + math.max(1, math.ceil(math.max(1, vim.fn.strdisplaywidth(l)) / w)) end
      api.nvim_win_set_height(active.win, math.max(2, math.min(h, 14)))
      if footer then api.nvim_win_set_config(active.win, { footer = " " .. footer .. " ", footer_pos = "right" }) end
    end
  end

  local function run_ask(info, question)
    local q = question or vim.trim(vim.fn.input("Ask Pi: "))
    if q == "" then return end
    dismiss()
    req_id = req_id + 1
    local id = req_id
    local buf, win, close = float(("Pi · %s:%d"):format(vim.fs.basename(info.file), info.first), { "Thinking…" }, {
      relative = "cursor", width = 72, height = 2, footer = "streaming… · q stop",
      no_default_close = true, on_leave = dismiss,
    })
    active = { id = id, buf = buf, win = win, close = close, info = info, question = q, text = "", streaming = true }
    for _, k in ipairs({ "q", "<Esc>" }) do vim.keymap.set("n", k, dismiss, { buffer = buf, silent = true }) end
    vim.keymap.set("n", "c", function() if not active then return end; local i, qq = active.info, active.question; dismiss(); on_promote(i, qq) end, { buffer = buf, silent = true })
    vim.keymap.set("n", "p", function() if not active then return end; local i = active.info; dismiss(); run_ask(i, nil) end, { buffer = buf, silent = true })
    transport.ask({ id = id, file = info.file, side = info.side, first = info.first, last = info.last, question = q, excerpt = info.excerpt })
  end

  return {
    dismiss = dismiss,
    pick = function(ctx_fn)
      local info = ctx_fn()
      if not info then return end
      local lines = {}
      for _, c in ipairs(ASK_CHOICES) do table.insert(lines, ("  %s   %s"):format(c[1], c[2])) end
      local buf, win, close = float(("Ask Pi · %s:%d"):format(vim.fs.basename(info.file), info.first), lines, {
        relative = "cursor", width = 42, height = #lines, footer = "1-4 or <CR> · q close",
      })
      for i = 1, #ASK_CHOICES do api.nvim_buf_set_extmark(buf, ns_ui, i - 1, 2, { end_col = 3, hl_group = "Special" }) end
      api.nvim_win_set_cursor(win, { 1, 0 })
      local function choose(c) if c then close(); vim.schedule(function() run_ask(info, c[3]) end) end end
      for _, c in ipairs(ASK_CHOICES) do vim.keymap.set("n", c[1], function() choose(c) end, { buffer = buf, silent = true, nowait = true }) end
      vim.keymap.set("n", "<CR>", function() choose(ASK_CHOICES[vim.fn.line(".")]) end, { buffer = buf, silent = true })
    end,
    on_event = function(ev)
      if not active or ev.id ~= active.id then return end
      if ev.type == "answer_delta" then active.text = active.text .. (ev.delta or ""); render(active.text, "streaming… · q stop")
      elseif ev.type == "answer_done" then active.streaming = false; render(vim.trim(active.text) ~= "" and vim.trim(active.text) or "(No answer)", "c comment · p follow-up · q close")
      elseif ev.type == "answer_error" then active.streaming = false; render("Error: " .. (ev.error or "unknown"), "q close") end
    end,
  }
end

return M
