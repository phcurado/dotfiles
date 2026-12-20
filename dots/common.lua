dots.user.shell("zsh")

local ssh_key = dots.ssh.keypair("default", {
	path = "~/.ssh/id_ed25519",
	passphrase = false,
})

dots.output("ssh_public_key", {
	value = ssh_key.public_key,
})

dots.output("ssh_fingerprint", {
	value = ssh_key.fingerprint,
})

dots.docker.compose("searxng", {
	file = ".config/searxng/docker-compose.yml",
})

dots.symlink("~/.config", ".config", {
	ignore = {
		"borders/**",
		"niri/**",
		"noctalia/**",
		"omniwm/**",
		"rex/**",
		"sketchybar/**",
		"sops/**",
		"tern/**",
		"wallpapers/**",
		"zsh/.antidote/**",
	},
})

-- Tern stores sessions beside its settings, so link only the managed files.
for _, file in ipairs({ "settings.json", "themes/catppuccin-frappe.json", "plugins/panes" }) do
	local path = ".config/tern/" .. file
	dots.symlink("~/" .. path, path)
	if dots.platform.family == "darwin" then
		dots.symlink("~/Library/Application Support/Tern/" .. file, path)
	end
end

dots.symlink("~/.config/zsh/.antidote/antidote.zsh", ".config/zsh/.antidote/antidote.zsh")
dots.symlink("~/.zshrc", ".zshrc")
dots.symlink("~/.zsh_plugins.txt", ".zsh_plugins.txt")
dots.symlink("~/.gitconfig", ".gitconfig")

dots.symlink("~/.local/share", ".local/share")

dots.symlink("~/.pi/agent", ".pi/agent", {
	ignore = {
		"auth.json",
		"mcp-auth.json",
		"sessions/**",
		"tmp/**",
		"cache/**",
	},
})

dots.fonts.install()
