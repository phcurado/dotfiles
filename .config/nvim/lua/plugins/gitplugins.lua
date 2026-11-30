return {
  {
    "lewis6991/gitsigns.nvim",
    config = function()
      require("gitsigns").setup({
        current_line_blame = true,
        -- Don't refresh every buffer on each .git change (jj/atlas/agents cause fork storms)
        watch_gitdir = { enable = false },
      })
    end,
  },
  {
    "NeogitOrg/neogit",
    dependencies = {
      "nvim-lua/plenary.nvim",
      "esmuellert/codediff.nvim",
      "m00qek/baleia.nvim",
      "folke/snacks.nvim",
    },
    keys = {
      { "<leader>gg", ":lua require('neogit').open()<CR>", desc = "Open Neogit" },
    },
    config = function()
      require("neogit").setup({
        disable_signs = true,
      })
    end,
  },
  {
    "esmuellert/codediff.nvim",
    cmd = "CodeDiff",
    opts = {
      diff = {
        cycle_hunks_across_files = true,
      },
      explorer = {
        view_mode = "tree",
        auto_open_on_cursor = true,
        line_stats = { enabled = true },
      },
    },
  },
  {
    "rafikdraoui/jj-diffconflicts",
    cmd = "JJDiffConflicts",
  },
  {
    "nicolasgb/jj.nvim",
    branch = "main",
    config = function()
      vim.keymap.set("n", "<leader>jj", ":J<CR>", { noremap = true, desc = "Open JJ" })

      require("jj").setup({
        diff = {
          backend = "codediff",
        },
      })
    end,
  },
  {
    "julienvincent/hunk.nvim",
    cmd = { "DiffEditor" },
    config = function()
      require("hunk").setup()
    end,
  },
}
