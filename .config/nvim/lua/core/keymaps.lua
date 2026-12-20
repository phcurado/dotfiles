-- define common options
local opts = {
  noremap = true, -- non-recursive
  silent = true, -- do not show message
}

-- Go to middle and center
vim.keymap.set("n", "<C-d>", "<C-d>zz", opts)
vim.keymap.set("n", "<C-u>", "<C-u>zz", opts)

-- split windows
vim.keymap.set("n", "<leader>sv", ":vs<CR>")
vim.keymap.set("n", "<leader>sh", ":split<CR>")

-- Move between splits, then into the next terminal pane at the edge.
for key, direction in pairs({ h = "Left", j = "Down", k = "Up", l = "Right" }) do
  vim.keymap.set("n", "<C-" .. key .. ">", function()
    if vim.env.TMUX and not vim.env.REX_BLOCK then
      return vim.cmd("TmuxNavigate" .. direction)
    end

    local win = vim.api.nvim_get_current_win()
    vim.cmd("wincmd " .. key)
    if win ~= vim.api.nvim_get_current_win() then
      return
    end

    if vim.env.REX_BLOCK then
      local rex = vim.env.REX_BIN_DIR and (vim.env.REX_BIN_DIR .. "/rex") or "rex"
      vim.system({ rex, "focus", direction:lower() })
    elseif vim.env.TERN_PANE then
      require("core.tern")(direction:lower())
    end
  end, opts)
end

-- Buffer changes
vim.keymap.set("n", "]b", ":bnext<cr>", opts)
vim.keymap.set("n", "[b", ":bprevious<cr>", opts)

-- Nice to have
vim.keymap.set("n", "<leader>w", ":w<CR>", opts) -- Quick save
vim.keymap.set("n", "<Esc>", function()
  vim.cmd.nohlsearch()
  vim.api.nvim_buf_clear_namespace(0, vim.api.nvim_create_namespace("nvim.multicursor"), 0, -1)
end, { desc = "Clear search highlights and multicursors" })
vim.keymap.set("n", "q:", "<Nop>", opts) -- Disable accidental command-line window

-- Vim plugins keymaps

-- undotree (built-in 0.12)
vim.keymap.set("n", "<leader>u", ":Undotree<CR>", opts)

-- Extra commands

-- vim.keymap.set("n", "<leader>cp", ":let @+=@%<cr>", opts)

-- quickfix list
vim.keymap.set("n", "<leader>qr", ":call setqflist([])<CR> ", { noremap = true, desc = "Clean quickfix list" })
vim.keymap.set("n", "<leader>qo", ":copen<CR>", { noremap = true, desc = "Open quickfix list" })
vim.keymap.set("n", "<leader>qc", ":cclose<CR>", { noremap = true, desc = "Close quickfix list" })
vim.keymap.set("n", "<leader>qn", ":cnext<CR>", { noremap = true, desc = "Next quickfix list" })
vim.keymap.set("n", "<leader>qp", ":cprev<CR>", { noremap = true, desc = "Prev quickfix list" })
