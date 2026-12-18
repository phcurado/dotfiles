return {
  {
    "mason-org/mason.nvim",
    config = function()
      require("mason").setup()
    end,
  },
  {
    "WhoIsSethDaniel/mason-tool-installer.nvim",
    config = function()
      require("mason-tool-installer").setup({
        ensure_installed = {
          "markdownlint",
          "shfmt",
          "stylua",
          "tflint",
          "templ",
        },
        auto_update = true,
      })
    end,
  },
  {
    "mason-org/mason-lspconfig.nvim",
    dependencies = { "neovim/nvim-lspconfig" },
    config = function()
      require("mason-lspconfig").setup({
        ensure_installed = {
          "lua_ls",
          "elixirls",
          "rust_analyzer",
          "ts_ls",
          "cssls",
          "tailwindcss",
          "tofu_ls",
          "bashls",
          "basedpyright",
          "ruff",
          "gopls",
          "helm_ls",
          "postgres_lsp",
          "dbt",
        },

        automatic_installation = true,
        automatic_enable = {
          exclude = {
            "elixirls",
            "lua_ls",
          },
        },
      })

      -- luals
      vim.lsp.config("lua_ls", {
        cmd = { "lua-language-server" },
        filetypes = { "lua" },
        root_markers = { { ".luarc.json", ".luarc.jsonc" }, ".git" },
        settings = {
          Lua = {
            runtime = {
              version = "LuaJIT",
            },
          },
        },
      })

      vim.lsp.config("dprint", {
        filetypes = {
          "javascript",
          "javascriptreact",
          "typescript",
          "typescriptreact",
          "json",
          "jsonc",
          "css",
          "scss",
          "less",
          "html",
          "astro",
          "markdown",
          "mdx",
          "toml",
          "sql",
          "yaml",
        },
        root_markers = { "dprint.json", ".dprint.json", "dprint.jsonc", ".dprint.jsonc", ".git" },
        init_options = { useGlobalConfig = true },
      })

      -- elixir
      vim.lsp.config("elixirls", {
        cmd = { "elixir-ls" },
        root_markers = { "mix.exs", ".git" },
        filetypes = { "elixir", "eelixir", "heex" },
      })

      -- global
      vim.lsp.config("*", {
        -- capabilities = capabilities,
        root_markers = { ".git" },
      })

      vim.lsp.enable({ "lua_ls", "stylua", "elixirls", "gleam", "templ", "dprint" })
    end,
  },
}
