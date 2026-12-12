local api = vim.api
local M = {}

-- Sole adapter touching codediff.nvim. Keeps all internal buffer/snapshot/stat
-- metadata private to the session without mutating file entry records.

local function split_lines(text)
  if not text or text == "" then return { "" } end
  return vim.split(text:gsub("\r\n", "\n"):gsub("\n$", ""), "\n", { plain = true })
end

local function set_lines_clean(buf, text, editable)
  local bo = vim.bo[buf]
  local ul = bo.undolevels
  bo.modifiable = true
  bo.undolevels = -1
  api.nvim_buf_set_lines(buf, 0, -1, false, split_lines(text))
  bo.undolevels = ul
  bo.modified = false
  bo.modifiable = editable
end

function M.is_new(file)
  return file.original == nil or file.original == vim.NIL
end

function M.create_session(files, opts)
  opts = opts or {}
  local cd = require("codediff")
  local view = require("codediff.ui.view")
  local path_mod = require("codediff.core.path")

  local root = vim.fn.tempname()
  vim.fn.mkdir(root, "p", 448)
  root = assert(vim.uv.fs_realpath(root))
  local group = api.nvim_create_augroup("StepReviewCD" .. vim.fn.fnamemodify(root, ":t"), { clear = true })
  local meta, registry, seq = {}, {}, 0

  local function write_disk(abs_path, text)
    vim.fn.mkdir(vim.fs.dirname(abs_path), "p", 448)
    if vim.fn.writefile(vim.split((text or ""):gsub("\r\n", "\n"), "\n", { plain = true }), abs_path, "b") ~= 0 then
      error("Cannot prepare snapshot: " .. abs_path)
    end
  end

  local function register(list)
    for _, file in ipairs(list) do
      if not meta[file] then
        seq = seq + 1
        local safe = file.path:gsub("^/+", ""):gsub("%.%.", "__")
        local dir = ("%s/%d"):format(root, seq)
        local m = { orig = dir .. "/orig/" .. safe, prop = dir .. "/prop/" .. safe }
        meta[file] = m
        write_disk(m.orig, M.is_new(file) and "" or file.original)
        write_disk(m.prop, file.edited_content or file.proposed)
        registry[m.orig] = { file = file, prop = false }
        registry[m.prop] = { file = file, prop = true }
      end
    end
  end

  local function contents(file)
    local m = meta[file]
    if not m or not m.buf or not api.nvim_buf_is_valid(m.buf) then return file.edited_content or file.proposed end
    if not m.restored_edit and api.nvim_buf_get_changedtick(m.buf) == m.tick then return file.proposed end
    local lines = api.nvim_buf_get_lines(m.buf, 0, -1, false)
    local eol = file.proposed:find("\r\n", 1, true) and "\r\n" or "\n"
    local text = table.concat(lines, eol)
    if text ~= "" and file.proposed:sub(-1) == "\n" then text = text .. eol end
    return text
  end

  local function is_edited(file)
    local m = meta[file]
    if not m or not m.buf or not api.nvim_buf_is_valid(m.buf) then
      return file.edited_content ~= nil and file.edited_content ~= file.proposed
    end
    return (m.restored_edit or api.nvim_buf_get_changedtick(m.buf) ~= m.tick) and contents(file) ~= file.proposed
  end

  local function file_stats(file)
    local m = meta[file] or {}
    local tick = (m.buf and api.nvim_buf_is_valid(m.buf)) and api.nvim_buf_get_changedtick(m.buf) or -1
    if m.stats and m.stats_tick == tick then return m.stats end

    local ins, del = 0, 0
    if M.is_new(file) then
      local text = contents(file)
      ins = text == "" and 0 or #split_lines(text)
    else
      local orig = (type(file.original) == "string" and file.original or ""):gsub("\r\n", "\n")
      local prop = contents(file):gsub("\r\n", "\n")
      for _, h in ipairs(vim.text.diff(orig, prop, { result_type = "indices", algorithm = "histogram" })) do
        del, ins = del + h[2], ins + h[4]
      end
    end
    m.stats = { insertions = ins, deletions = del, is_new = M.is_new(file) }
    m.stats_tick = tick
    return m.stats
  end

  local function context(file, side, first, last)
    local m = meta[file] or {}
    local function excerpt(buf, start, count)
      if not buf or not api.nvim_buf_is_valid(buf) then return "" end
      local off = count == 0 and start or start - 1
      return table.concat(api.nvim_buf_get_lines(buf, math.max(0, off - 4), off + count + 4, false), "\n")
    end
    if not m.base or not api.nvim_buf_is_valid(m.base) or not m.buf or not api.nvim_buf_is_valid(m.buf) then
      return excerpt(m.buf, first, last - first + 1)
    end
    local orig = table.concat(api.nvim_buf_get_lines(m.base, 0, -1, false), "\n")
    local prop = table.concat(api.nvim_buf_get_lines(m.buf, 0, -1, false), "\n")
    local idx = side == "proposal" and 3 or 1
    for _, h in ipairs(vim.text.diff(orig, prop, { result_type = "indices", algorithm = "histogram" })) do
      local start = h[idx] + (h[idx + 1] == 0 and 1 or 0)
      if first >= start and last < start + math.max(1, h[idx + 1]) then
        return "Before:\n" .. excerpt(m.base, h[1], h[2]) .. "\nAfter:\n" .. excerpt(m.buf, h[3], h[4])
      end
    end
    return excerpt(side == "proposal" and m.buf or m.base, first, last - first + 1)
  end

  api.nvim_create_autocmd("BufReadCmd", {
    group = group,
    pattern = vim.fn.fnameescape(root) .. "/*",
    callback = function(ev)
      local entry = registry[api.nvim_buf_get_name(ev.buf)]
      if not entry then return end
      local file = entry.file
      local m = meta[file]
      local bo = vim.bo[ev.buf]
      bo.swapfile, bo.undofile, bo.modeline, bo.buflisted, bo.bufhidden = false, false, false, false, "hide"
      set_lines_clean(ev.buf, entry.prop and (file.edited_content or file.proposed) or (M.is_new(file) and "" or file.original), entry.prop)

      local ft = vim.filetype.match({ filename = file.path })
      if ft and ft ~= "" then
        bo.filetype = ft
        pcall(vim.treesitter.start, ev.buf, vim.treesitter.language.get_lang(ft) or ft)
      end

      if entry.prop then
        m.buf, m.tick = ev.buf, api.nvim_buf_get_changedtick(ev.buf)
        m.restored_edit = file.edited_content ~= nil and file.edited_content ~= file.proposed
        api.nvim_create_autocmd("BufWriteCmd", { group = group, buffer = ev.buf, callback = function() vim.bo[ev.buf].modified = false end })
      else
        m.base = ev.buf
      end
      if opts.on_buf_loaded then opts.on_buf_loaded(file, entry.prop, ev.buf) end
    end,
  })

  register(files)
  local first = files[opts.start_index or 1]
  local first_m = meta[first]
  local origin, tab, ready_fired = api.nvim_get_current_tabpage(), nil, false
  local function fire_ready()
    if ready_fired then return end
    ready_fired = true
    tab = tab or api.nvim_get_current_tabpage()
    if opts.on_ready then opts.on_ready(tab) end
  end

  view.create({
    panel = nil, git_root = nil,
    original = path_mod.make_ref(first_m.orig, nil),
    modified = path_mod.make_ref(first_m.prop, nil),
  }, vim.filetype.match({ filename = first.path }) or "", fire_ready)

  tab = api.nvim_get_current_tabpage()
  if tab == origin then
    api.nvim_del_augroup_by_id(group)
    vim.fn.delete(root, "rf")
    error("CodeDiff did not open a review tab")
  end

  local function get_session() return cd.get_session(tab) end

  local function lock_original()
    local s = get_session()
    if s and s.original and s.original.bufnr and api.nvim_buf_is_valid(s.original.bufnr) and s.original.bufnr ~= s.modified.bufnr then
      vim.bo[s.original.bufnr].modifiable = false
    end
  end

  local function focus_modified()
    local s = get_session()
    if s and s.modified and s.modified.winid and api.nvim_win_is_valid(s.modified.winid) then
      api.nvim_set_current_win(s.modified.winid)
    end
  end

  local function show_file(file, jump, focus)
    local m = meta[file]
    if M.is_new(file) then
      view.show(tab, { panel = nil, git_root = nil, single_side = "modified", modified = path_mod.make_ref(m.prop, nil), modified_revision = "WORKING" }, false)
    else
      view.show(tab, { panel = nil, git_root = nil, original = path_mod.make_ref(m.orig, nil), modified = path_mod.make_ref(m.prop, nil) }, jump ~= false)
    end
    lock_original()
    if focus ~= false then focus_modified() end
  end

  if get_session() then fire_ready() end

  return {
    tab = tab,
    get_session = get_session,
    register = register,
    show_file = show_file,
    lock_original = lock_original,
    focus_modified = focus_modified,
    contents = contents,
    is_edited = is_edited,
    file_stats = file_stats,
    context = context,
    update_file = function(file, proposed, reason)
      local m = meta[file]
      file.proposed, file.edited_content = proposed, nil
      if reason then file.reason = reason end
      if m then
        m.stats, m.restored_edit = nil, nil
        if m.prop then write_disk(m.prop, proposed) end
        if m.buf and api.nvim_buf_is_valid(m.buf) then
          set_lines_clean(m.buf, proposed, true)
          m.tick = api.nvim_buf_get_changedtick(m.buf)
        end
      end
    end,
    refresh = function() cd.refresh(tab) end,
    next_hunk = cd.next_hunk,
    prev_hunk = cd.prev_hunk,
    set_keymap = function(mode, lhs, rhs) cd.set_keymap(tab, mode, lhs, rhs) end,
    reapply_keys = function() pcall(require("codediff.ui.lifecycle.keymaps").reapply_custom_tab_keymaps, tab) end,
    arrange = function() pcall(require("codediff.ui.layout").arrange, tab) end,
    cleanup = function()
      pcall(api.nvim_del_augroup_by_id, group)
      for _, m in pairs(meta) do
        for _, k in ipairs({ "base", "buf" }) do
          if m[k] and api.nvim_buf_is_valid(m[k]) then pcall(api.nvim_buf_delete, m[k], { force = true }) end
        end
      end
      meta, registry = {}, {}
      vim.fn.delete(root, "rf")
    end,
  }
end

return M
