return {
  {
    "nvim-treesitter/nvim-treesitter",
    lazy = false,
    build = ":TSUpdate",
    config = function()
      require("nvim-treesitter").install({
        "lua",
        "elixir",
        "heex",
        "json",
        "javascript",
        "typescript",
        "html",
        "css",
        "markdown",
        "markdown_inline",
        "bash",
        "dockerfile",
        "gitignore",
        "regex",
        "terraform",
        "templ",
        "tsx",
        "python",
        "toml",
        "yaml",
        "gotmpl",
        "helm",
        "go",
        "rust",
        "gleam",
        "sql",
        "hcl",
      })

      vim.api.nvim_create_autocmd("FileType", {
        pattern = {
          "lua",
          "elixir",
          "heex",
          "json",
          "javascript",
          "javascriptreact",
          "typescript",
          "html",
          "css",
          "markdown",
          "bash",
          "dockerfile",
          "gitignore",
          "regex",
          "terraform",
          "templ",
          "typescriptreact",
          "python",
          "toml",
          "yaml",
          "helm",
          "go",
          "rust",
          "gleam",
          "sql",
          "hcl",
        },
        callback = function(args)
          if vim.api.nvim_buf_line_count(args.buf) > 50000 then
            return
          end
          pcall(vim.treesitter.start, args.buf)
        end,
      })
    end,
  },
}
