return {
	"nvim-lualine/lualine.nvim",
	dependencies = { "nvim-tree/nvim-web-devicons" },
	config = function()
		require("lualine").setup({
			options = {
				disabled_filetypes = {
					"NvimTree",
				},
				-- icons_enabled = true,
				component_separators = { left = "|", right = "|" },
			},
			sections = {
				lualine_c = {
					{
						function()
							if not vim.g.pi_review_pending then return "" end
							local key = vim.env.REX_BLOCK and "Ctrl-a r" or "Space ar"
							return "Pi review · " .. key
						end,
						color = "DiagnosticInfo",
					},
					{
						"filename",
						path = 4,
						symbols = {
							modified = " ●",
							alternate_file = "#",
							directory = "",
						},
					},
				},
			},
		})
	end,
}
