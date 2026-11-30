-- code runner plugin
return {
	{
		"michaelb/sniprun",
		branch = "master",
		build = "sh install.sh",
		cmd = { "SnipRun", "SnipInfo", "SnipReset", "SnipReplMemoryClean", "SnipClose", "SnipLive" },
		config = function()
			require("sniprun").setup({})
		end,
	},
}
