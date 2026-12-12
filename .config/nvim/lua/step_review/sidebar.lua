local api = vim.api

local ns = api.nvim_create_namespace("step_review_sidebar")
local ok_icons, devicons = pcall(require, "nvim-web-devicons")

local function dw(s) return vim.fn.strdisplaywidth(s or "") end

local function clip(text, max_w)
  if max_w <= 0 then return "" end
  if dw(text) <= max_w then return text end
  local out, w = "", 0
  for i = 0, vim.fn.strchars(text) - 1 do
    local ch = vim.fn.strcharpart(text, i, 1)
    if w + dw(ch) > max_w - 1 then return out .. "…" end
    out, w = out .. ch, w + dw(ch)
  end
  return out
end

local function clip_left(text, max_w)
  if max_w <= 0 then return "" end
  if dw(text) <= max_w then return text end
  local n = vim.fn.strchars(text)
  local out, w = "", 0
  for i = n - 1, 0, -1 do
    local ch = vim.fn.strcharpart(text, i, 1)
    if w + dw(ch) > max_w - 1 then return "…" .. out end
    out, w = ch .. out, w + dw(ch)
  end
  return out
end

local function pad_row(left, right, max_w)
  local rw, lw = 0, 0
  for _, s in ipairs(right) do rw = rw + dw(s[1]) end
  for _, s in ipairs(left) do lw = lw + dw(s[1]) end
  local budget = math.max(0, max_w - rw - (rw > 0 and 1 or 0))
  if lw > budget then
    local overflow = lw - budget
    for i = #left, 1, -1 do
      if overflow <= 0 then break end
      local w = dw(left[i][1])
      local fitted = clip(left[i][1], math.max(0, w - overflow))
      overflow = overflow - (w - dw(fitted))
      left[i][1] = fitted
    end
  end
  local segs, final_lw = {}, 0
  for _, s in ipairs(left) do
    if s[1] ~= "" then table.insert(segs, s); final_lw = final_lw + dw(s[1]) end
  end
  if rw > 0 then
    table.insert(segs, { string.rep(" ", math.max(1, max_w - final_lw - rw)), nil })
    for _, s in ipairs(right) do if s[1] ~= "" then table.insert(segs, s) end end
  end
  local text = {}
  for _, s in ipairs(segs) do table.insert(text, s[1]) end
  return table.concat(text), segs
end

local function wrap(text, max_w)
  local out = {}
  for para in vim.gsplit(text or "", "\n", { plain = true }) do
    local line = ""
    for word in para:gmatch("%S+") do
      if line ~= "" and dw(line .. " " .. word) > max_w then table.insert(out, line); line = word
      else line = line == "" and word or (line .. " " .. word) end
    end
    if line ~= "" then table.insert(out, line) end
  end
  return out
end

local function icon_for(path)
  if ok_icons then
    local ic, hl = devicons.get_icon(vim.fs.basename(path), vim.fn.fnamemodify(path, ":e"), { default = true })
    if ic then return ic .. " ", hl or "Normal" end
  end
  return "󰈔 ", "Normal"
end

-- Build a compacted folder tree (matching codediff.nvim's tree explorer).
-- Returns: flatten(collapsed), full_order (ignoring collapsed), ancestors[file_idx].
local function build_tree(files, fmt_path)
  local root = {}
  for i, f in ipairs(files) do
    local parts = vim.split(fmt_path(f.path), "/", { plain = true })
    local cur = root
    for p = 1, #parts - 1 do
      if parts[p] ~= "" then
        local key = "/" .. parts[p]
        if not cur[key] then cur[key] = { is_dir = true, name = parts[p], children = {} } end
        cur = cur[key].children
      end
    end
    local name = parts[#parts]
    cur[name] = { is_dir = false, name = name, index = i, file = f }
  end

  local function compact(node)
    for _, k in ipairs(vim.tbl_keys(node)) do
      local item = node[k]
      if item and item.is_dir then
        compact(item.children)
        local keys = vim.tbl_keys(item.children)
        if #keys == 1 and item.children[keys[1]].is_dir then
          local child = item.children[keys[1]]
          local merged = { is_dir = true, name = item.name .. "/" .. child.name, children = child.children }
          node[k] = nil
          node["/" .. merged.name] = merged
        end
      end
    end
  end
  compact(root)

  local full_order, ancestors = {}, {}
  local function walk_all(node, parent_path, chain)
    local keys = vim.tbl_keys(node)
    table.sort(keys, function(a, b)
      if node[a].is_dir ~= node[b].is_dir then return node[a].is_dir end
      return node[a].name < node[b].name
    end)
    for _, k in ipairs(keys) do
      local item = node[k]
      if item.is_dir then
        local dir_path = parent_path ~= "" and (parent_path .. "/" .. item.name) or item.name
        local next_chain = vim.list_extend(vim.deepcopy(chain), { dir_path })
        walk_all(item.children, dir_path, next_chain)
      else
        table.insert(full_order, item.index)
        ancestors[item.index] = chain
      end
    end
  end
  walk_all(root, "", {})

  local function flatten(node, parent_path, guides, collapsed, out)
    local keys = vim.tbl_keys(node)
    table.sort(keys, function(a, b)
      if node[a].is_dir ~= node[b].is_dir then return node[a].is_dir end
      return node[a].name < node[b].name
    end)
    for i, k in ipairs(keys) do
      local item = node[k]
      local last = i == #keys
      local next_guides = vim.list_extend(vim.deepcopy(guides), { last })
      if item.is_dir then
        local dir_path = parent_path ~= "" and (parent_path .. "/" .. item.name) or item.name
        local is_collapsed = collapsed[dir_path] == true
        table.insert(out, { is_dir = true, name = item.name, dir_path = dir_path, collapsed = is_collapsed, guides = next_guides })
        if not is_collapsed then flatten(item.children, dir_path, next_guides, collapsed, out) end
      else
        table.insert(out, { is_dir = false, name = item.name, index = item.index, file = item.file, guides = next_guides })
      end
    end
  end

  return {
    flatten = function(collapsed)
      local out = {}
      flatten(root, "", {}, collapsed, out)
      return out
    end,
    order = full_order,
    ancestors = ancestors,
  }
end

local function indent_prefix(guides)
  local parts = { " " }
  for i = 1, #guides - 1 do table.insert(parts, guides[i] and "  " or "│ ") end
  if #guides > 0 then table.insert(parts, guides[#guides] and "└ " or "├ ") end
  return table.concat(parts)
end

-- CodeDiff-style tree sidebar with explicit pending/approved/rejected states, +/- stats, and Why.
return function(state, actions)
  local buf = api.nvim_create_buf(false, true)
  local bo = vim.bo[buf]
  bo.buftype, bo.bufhidden, bo.swapfile, bo.buflisted, bo.modifiable, bo.filetype = "nofile", "hide", false, false, false, "step-review-sidebar"
  pcall(api.nvim_buf_set_name, buf, "pi-review://sidebar-" .. buf)

  local fmt_path = actions.display_path or function(p) return p end
  local win, width, row_meta, collapsed, tree_mode, suppress_cursor = nil, 40, {}, {}, true, false
  local cached_tree, cached_count = nil, -1

  local function get_tree()
    if not cached_tree or cached_count ~= #state.files then
      cached_tree = build_tree(state.files, fmt_path)
      cached_count = #state.files
    end
    return cached_tree
  end

  local function is_open() return win ~= nil and api.nvim_win_is_valid(win) end
  local function pin_width()
    if is_open() then pcall(api.nvim_win_set_width, win, math.min(width, math.max(26, math.floor(vim.o.columns * 0.32)))) end
  end

  local function render(sync_cursor)
    if not api.nvim_buf_is_valid(buf) then return end
    local max_w = is_open() and math.max(24, api.nvim_win_get_width(win)) or width
    local rows, active_row = {}, nil
    row_meta = {}

    local function push(left, right, selected, meta)
      local text, segs = pad_row(left, right or {}, max_w)
      table.insert(rows, { text = text, segs = segs, selected = selected })
      if meta then row_meta[#rows] = meta end
      return #rows
    end
    local function line(text, hl) table.insert(rows, { text = text, segs = hl and { { text, hl } } or {} }) end

    local app, dis, pend = actions.counts()
    if pend == 0 and #state.files > 0 then
      local l = { { " Ready · ", "Title" }, { app .. " ✓", "CodeDiffStatusAdded" } }
      if dis > 0 then table.insert(l, { "  " .. dis .. " ✗", "CodeDiffStatusDeleted" }) end
      push(l, { { "S submit ", "DiagnosticInfo" } })
    else
      local r = {}
      if app > 0 then table.insert(r, { app .. "✓ ", "CodeDiffStatusAdded" }) end
      if dis > 0 then table.insert(r, { dis .. "✗ ", "CodeDiffStatusDeleted" }) end
      push({ { (" %d unreviewed"):format(pend), "Title" } }, r)
    end
    line("")

    local function file_right(f, st)
      local v = f.verdict or "pending"
      local sym, shl = "○", "DiagnosticWarn"
      if v == "approved" then sym, shl = "✓", "CodeDiffStatusAdded"
      elseif v == "disapproved" then sym, shl = "✗", "CodeDiffStatusDeleted" end
      local right = {}
      local cc = actions.comment_count(f.path)
      if cc > 0 then table.insert(right, { "💬" .. cc .. " ", "DiagnosticInfo" }) end
      if st.insertions > 0 then table.insert(right, { "+" .. st.insertions .. " ", "CodeDiffExplorerStatInsertions" }) end
      if st.deletions > 0 then table.insert(right, { "-" .. st.deletions .. " ", "CodeDiffExplorerStatDeletions" }) end
      table.insert(right, { sym .. " ", shl })
      return right, v
    end

    if tree_mode then
      for _, it in ipairs(get_tree().flatten(collapsed)) do
        local pre = indent_prefix(it.guides)
        if it.is_dir then
          local icon = it.collapsed and "󰉋 " or "󰝰 "
          local label = clip_left(it.name, math.max(8, max_w - dw(pre) - dw(icon) - 1))
          push({ { pre, "NeoTreeIndentMarker" }, { icon, "Directory" }, { label, "Directory" } }, nil, false, { dir_path = it.dir_path })
        else
          local f, active = it.file, it.index == state.index
          local st = actions.file_stats(f)
          local ic, ihl = icon_for(f.path)
          local right, v = file_right(f, st)
          local nhl = active and "Title" or (v == "approved" and "Comment" or (v == "disapproved" and "CodeDiffStatusDeleted" or "Normal"))
          local left = { { pre, "NeoTreeIndentMarker" }, { ic, ihl }, { it.name, nhl } }
          if st.is_new then table.insert(left, { " (new)", "CodeDiffStatusAdded" }) end
          local r = push(left, right, active, { file_idx = it.index })
          if active then active_row = r end
        end
      end
    else
      for i, f in ipairs(state.files) do
        local active = i == state.index
        local st = actions.file_stats(f)
        local ic, ihl = icon_for(f.path)
        local right, v = file_right(f, st)
        local nhl = active and "Title" or (v == "approved" and "Comment" or (v == "disapproved" and "CodeDiffStatusDeleted" or "Normal"))
        local dp = fmt_path(f.path)
        local left = { { active and " ▸" or "  ", active and "DiagnosticInfo" or "Comment" }, { ic, ihl }, { vim.fs.basename(dp), nhl } }
        local dir = vim.fs.dirname(dp)
        if dir and dir ~= "" and dir ~= "." then table.insert(left, { " " .. dir, "ExplorerDirectorySmall" }) end
        local r = push(left, right, active, { file_idx = i })
        if active then active_row = r end
      end
    end

    if not state.turn_done then line(""); line(" ⋯ Pi streaming edits…", "DiagnosticInfo") end

    local cur = state.files[state.index]
    local reason = cur and vim.trim(cur.reason or "") or ""
    line("")
    line(" " .. string.rep("─", math.max(8, max_w - 2)), "Comment")
    if reason ~= "" then
      line(" Why", "CodeDiffExplorerTreeGroup")
      for _, l in ipairs(wrap(reason, math.max(16, max_w - 2))) do line(" " .. l, "Comment") end
      line("")
    end
    line(" a approve · d disapprove · A all", "Comment")
    line(" c comment · p ask · S submit", "DiagnosticInfo")
    line(" i tree/list · Enter diff · ? menu", "ExplorerDirectorySmall")

    local lines = {}
    for _, r in ipairs(rows) do table.insert(lines, r.text) end
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false

    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    for row, r in ipairs(rows) do
      if r.selected then api.nvim_buf_set_extmark(buf, ns, row - 1, 0, { line_hl_group = "CodeDiffExplorerSelected" }) end
      local col = 0
      for _, seg in ipairs(r.segs) do
        if #seg[1] > 0 and seg[2] then api.nvim_buf_set_extmark(buf, ns, row - 1, col, { end_col = col + #seg[1], hl_group = seg[2] }) end
        col = col + #seg[1]
      end
    end

    if active_row and is_open() and (sync_cursor or api.nvim_get_current_win() ~= win) then
      suppress_cursor = true
      pcall(api.nvim_win_set_cursor, win, { active_row, 0 })
      suppress_cursor = false
    end
  end

  local function open()
    if is_open() then return end
    local prev = api.nvim_get_current_win()
    vim.cmd(("topleft %dvsplit"):format(math.min(width, math.max(26, math.floor(vim.o.columns * 0.28)))))
    win = api.nvim_get_current_win()
    api.nvim_win_set_buf(win, buf)
    local wo = vim.wo[win]
    wo.number, wo.relativenumber, wo.signcolumn, wo.foldcolumn = false, false, "no", "0"
    wo.wrap, wo.cursorline, wo.winfixwidth, wo.statuscolumn, wo.list, wo.spell = false, true, true, "", false, false
    wo.winbar = " Review %=Enter diff · ? menu "
    actions.arrange()
    pin_width()
    render()
    if api.nvim_win_is_valid(prev) then api.nvim_set_current_win(prev) end
  end

  local function close()
    if not is_open() then return end
    width = api.nvim_win_get_width(win)
    pcall(api.nvim_win_close, win, true)
    win = nil
    actions.arrange()
  end

  local group = api.nvim_create_augroup("StepReviewSidebar" .. buf, { clear = true })
  api.nvim_create_autocmd("CursorMoved", {
    group = group, buffer = buf,
    callback = function()
      if suppress_cursor or not is_open() or api.nvim_get_current_win() ~= win then return end
      local m = row_meta[vim.fn.line(".")]
      if m and m.file_idx and m.file_idx ~= state.index then actions.select(m.file_idx, false) end
    end,
  })

  local function toggle() if is_open() then close() else open() end end
  local function focus() if not is_open() then open() end; if is_open() then api.nvim_set_current_win(win) end end
  local function map(lhs, fn) vim.keymap.set("n", lhs, fn, { buffer = buf, silent = true, nowait = true }) end

  map("<CR>", function()
    local m = row_meta[vim.fn.line(".")]
    if m and m.dir_path then
      collapsed[m.dir_path] = not collapsed[m.dir_path]
      render()
    elseif m and m.file_idx then
      actions.select(m.file_idx, true)
    else
      actions.focus_diff()
    end
  end)
  for lhs, fn in pairs({
    i = function() tree_mode = not tree_mode; render(true) end,
    a = actions.approve, ["<leader>a"] = actions.approve,
    d = actions.disapprove, ["<leader>d"] = actions.disapprove,
    A = actions.approve_all, ["<leader>A"] = actions.approve_all,
    S = actions.submit, ["<leader>s"] = actions.submit,
    c = actions.comment, ["<leader>c"] = actions.comment,
    p = actions.ask, ["<leader>p"] = actions.ask,
    x = actions.cancel, ["<leader>q"] = actions.cancel,
    ["?"] = actions.menu, ["<leader>r"] = actions.menu,
    q = actions.hide,
    ["<leader>b"] = toggle, ["<leader>e"] = actions.focus_diff, ["<Tab>"] = actions.focus_diff,
    ["]f"] = function() actions.file_nav(1) end, ["[f"] = function() actions.file_nav(-1) end,
  }) do map(lhs, fn) end

  return {
    buf = buf, open = open, close = close, toggle = toggle, focus = focus,
    is_open = is_open, render = render, pin_width = pin_width,
    file_order = function()
      if tree_mode then return get_tree().order end
      local out = {}
      for i = 1, #state.files do out[i] = i end
      return out
    end,
    reveal = function(file_idx)
      if not tree_mode then return end
      for _, dir_path in ipairs(get_tree().ancestors[file_idx] or {}) do collapsed[dir_path] = nil end
    end,
    destroy = function()
      pcall(api.nvim_del_augroup_by_id, group)
      close()
      if api.nvim_buf_is_valid(buf) then pcall(api.nvim_buf_delete, buf, { force = true }) end
    end,
  }
end
