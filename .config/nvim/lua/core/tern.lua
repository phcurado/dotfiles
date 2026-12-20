-- `tern ctl` waits on the window. Use the daemon's split tree and focus by ID.
return function(direction)
  local tern, pane = vim.env.TERN_EXE, tonumber(vim.env.TERN_PANE)
  local axis = (direction == "left" or direction == "right") and "Row" or "Column"
  local from, to = "a", "b"
  if direction == "left" or direction == "up" then
    from, to = "b", "a"
  end

  -- Only a split along the travel axis offers a closer neighbor.
  local function neighbor(node, candidate)
    local split = node.Split
    if not split then
      return node.Leaf == pane and candidate or nil
    end
    if split.axis == axis then
      return neighbor(split[from], split[to]) or neighbor(split[to], candidate)
    end
    return neighbor(split.a, candidate) or neighbor(split.b, candidate)
  end

  vim.system({ tern, "ls", "--json" }, { text = true, timeout = 1000 }, vim.schedule_wrap(function(result)
    if result.code ~= 0 then
      vim.notify("Tern pane lookup failed: " .. result.stderr, vim.log.levels.ERROR)
      return
    end
    for _, session in ipairs(vim.json.decode(result.stdout).sessions) do
      for _, tab in ipairs(session.tabs) do
        local target = neighbor(tab.splits)
        if target then
          while target.Split do
            local split = target.Split
            target = split.axis == axis and split[from] or split.a
          end
          vim.system({ tern, "focus", tostring(target.Leaf) }, { timeout = 1000 })
          return
        end
      end
    end
  end))
end
