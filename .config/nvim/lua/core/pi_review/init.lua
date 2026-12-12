local api = vim.api
local uv = vim.uv

local active = {}
local state_dir = vim.fs.joinpath(vim.env.XDG_STATE_HOME or vim.fn.expand("~/.local/state"), "step-review")
local rex_zoomed_by_us = false
local rex_scope = (vim.env.PI_REVIEW_SCOPE and vim.env.PI_REVIEW_SCOPE ~= "") and vim.env.PI_REVIEW_SCOPE or nil

local function rex_bin()
  return vim.env.REX_BIN_DIR and (vim.env.REX_BIN_DIR .. "/rex") or "rex"
end

local function init_rex_scope(on_ready)
  if rex_scope or not vim.env.REX_BLOCK or vim.env.REX_BLOCK == "" then return end
  pcall(vim.system, { rex_bin(), "whoami", "--json" }, { text = true }, vim.schedule_wrap(function(res)
    if res.code ~= 0 or not res.stdout then return end
    local ok, info = pcall(vim.json.decode, res.stdout)
    if ok and type(info) == "table" and type(info.window_id) == "string" and info.window_id ~= "" then
      rex_scope = info.window_id
      if on_ready then on_ready() end
    end
  end))
end

local function rex_trigger_name()
  local block = vim.env.REX_BLOCK
  if not block or block == "" then return nil end
  return "open." .. block:gsub("[^%w%-_]", "_")
end

local function rex_set_zoom(enable)
  local block = vim.env.REX_BLOCK
  if not block or block == "" then return end
  if enable then
    rex_zoomed_by_us = true
  else
    if not rex_zoomed_by_us then return end
    rex_zoomed_by_us = false
  end
  local args = vim.json.encode({ block_id = block, zoom = enable })
  pcall(vim.system, { rex_bin(), "api", "call", "-s", block, "session.zoom_block", args })
end

-- Inside Rex, pair by the shared tab scope (and optional Pi pane cwd from Ctrl-a r).
-- Outside Rex, match Pi's working directory (including Neovim opened in a subdirectory).
local function pending(hint_cwd)
  local scopes = {}
  if rex_scope then table.insert(scopes, rex_scope) end
  if hint_cwd and hint_cwd ~= "" then
    table.insert(scopes, uv.fs_realpath(hint_cwd) or hint_cwd)
  end
  local cwd = uv.fs_realpath(vim.fn.getcwd()) or vim.fn.getcwd()
  table.insert(scopes, cwd)
  for parent in vim.fs.parents(cwd) do table.insert(scopes, parent) end
  for _, scope in ipairs(scopes) do
    local prefix = vim.fn.sha256(scope):sub(1, 16) .. "-"
    local paths = vim.fn.globpath(state_dir, prefix .. "*.sock", false, true)
    if #paths > 0 then return paths end
  end
  return {}
end

local function refresh(hint_cwd)
  local paths = pending(hint_cwd)
  local ready = #paths > 0
  if vim.g.pi_review_pending ~= ready or vim.g.pi_review_count ~= #paths then
    vim.g.pi_review_pending = ready
    vim.g.pi_review_count = #paths
    if vim.v.vim_did_enter == 1 then vim.cmd.redrawstatus() end
  end
  return paths
end

local connect, open_review

connect = function(path, from_rex, hint_cwd)
  if not path then return end
  if active[path] then
    if from_rex then rex_zoomed_by_us = true else rex_set_zoom(true) end
    if api.nvim_tabpage_is_valid(active[path].tab) then
      api.nvim_set_current_tabpage(active[path].tab)
      return
    end
    active[path] = nil
  end

  local pipe = assert(uv.new_pipe(false))
  local buf_str = ""
  local sent, detached = false, false
  local session = nil

  local function close_pipe()
    if not pipe:is_closing() then
      pcall(pipe.read_stop, pipe)
      pipe:close()
    end
  end

  local function send_json(obj, cb)
    if pipe:is_closing() then return false end
    pipe:write(vim.json.encode(obj) .. "\n", cb)
    return true
  end

  local transport = {
    decide = function(reply, saved_draft)
      active[path] = nil
      if not reply then
        detached = true
        if saved_draft and not pipe:is_closing() then
          return send_json({ action = "draft", draft = saved_draft }, close_pipe)
        end
        return close_pipe()
      end
      if pipe:is_closing() then
        return vim.notify("Review expired. Nothing applied.", vim.log.levels.WARN)
      end
      sent = true
      send_json(reply, close_pipe)
    end,
    ask = function(req)
      send_json(vim.tbl_extend("force", { action = "ask" }, req))
    end,
    ask_cancel = function(id)
      send_json({ action = "ask_cancel", id = id })
    end,
  }

  local function handle_message(msg)
    if msg.type == "proposal" or (not msg.type and msg.files) then
      if from_rex then rex_zoomed_by_us = true else rex_set_zoom(true) end
      session = require("step_review").open(msg, transport, {
        on_leave = function() rex_set_zoom(false) end,
      })
      active[path] = session
    elseif session and session.on_event then
      session.on_event(msg)
    end
  end

  local function receive(err, data)
    if err or not data then
      close_pipe()
      if not sent and not detached then
        local existing = active[path]
        active[path] = nil
        if existing then existing.close() end
        if err then vim.notify(err, vim.log.levels.WARN) end
      end
      return
    end
    buf_str = buf_str .. data
    while true do
      local nl = buf_str:find("\n", 1, true)
      if not nl then break end
      local line = buf_str:sub(1, nl - 1)
      buf_str = buf_str:sub(nl + 1)
      if line ~= "" then
        local ok, msg = pcall(vim.json.decode, line)
        if ok and type(msg) == "table" then handle_message(msg) end
      end
    end
  end

  pipe:connect(path, vim.schedule_wrap(function(err)
    if err then
      close_pipe()
      if err == "ECONNREFUSED" or err == "ENOENT" then
        pcall(uv.fs_unlink, path)
        return open_review(from_rex, hint_cwd)
      end
      if from_rex then rex_set_zoom(false) end
      return vim.notify(err, vim.log.levels.WARN)
    end
    pipe:read_start(vim.schedule_wrap(receive))
  end))
end

open_review = function(from_rex, hint_cwd)
  if from_rex then
    rex_zoomed_by_us = true
    pcall(vim.cmd.stopinsert)
  end
  local paths = refresh(hint_cwd)
  if #paths == 0 then
    if from_rex then rex_set_zoom(false) end
    return api.nvim_echo({ { "No pending Pi edits for this project.", "Comment" } }, false, {})
  end
  if #paths == 1 then return connect(paths[1], from_rex, hint_cwd) end
  vim.ui.select(paths, {
    prompt = "Review session",
    format_item = function(p) return "Pi process " .. (p:match("%-(%d+)[^/]*%.sock$") or p) end,
  }, function(choice)
    if not choice then
      if from_rex then rex_set_zoom(false) end
      return
    end
    connect(choice, from_rex, hint_cwd)
  end)
end

local function check_trigger()
  local name = rex_trigger_name()
  if not name then return end
  local trigger = vim.fs.joinpath(state_dir, name)
  if uv.fs_stat(trigger) then
    local ok_read, lines = pcall(vim.fn.readfile, trigger)
    pcall(uv.fs_unlink, trigger)
    local hint = ok_read and lines[1] and vim.trim(lines[1]) or nil
    if hint == "" or hint == "1" then hint = nil end
    open_review(true, hint)
  end
end

vim.fn.mkdir(state_dir, "p", 448)
local watcher = assert(uv.new_fs_event())
watcher:start(state_dir, {}, vim.schedule_wrap(function()
  refresh()
  check_trigger()
end))
refresh()
check_trigger()
init_rex_scope(function() refresh(); check_trigger() end)
api.nvim_create_autocmd({ "VimEnter", "DirChanged", "TabEnter", "FocusGained" }, {
  callback = function()
    refresh()
    check_trigger()
  end,
})
api.nvim_create_autocmd("VimLeavePre", {
  callback = function()
    watcher:close()
    local name = rex_trigger_name()
    if name then pcall(uv.fs_unlink, vim.fs.joinpath(state_dir, name)) end
  end,
})

return function() open_review(false) end
