local mise = dots.command("mise", {
	check = '"$HOME/.local/bin/mise" --version',
	apply = "curl -fsSL https://mise.run | sh",
})

local mise_tools = dots.command("mise tools", {
	check = 'test -z "$(mise ls --current --missing --no-header)"',
	apply = "mise install --yes",
	needs = { mise },
})

dots.command("pi", {
	check = "mise exec -- pi --version >/dev/null 2>&1",
	apply = "mise exec -- npm install -g --ignore-scripts @earendil-works/pi-coding-agent@latest",
	needs = { mise_tools },
})

dots.command("tree-sitter-cli", {
	check = "mise exec -- tree-sitter --version",
	apply = "mise exec -- cargo install --force tree-sitter-cli",
	needs = { mise_tools },
})

dots.command("jj-starship", {
	check = "jj-starship --version",
	apply = "mise exec -- cargo install jj-starship@0.7.1 --locked",
	needs = { mise_tools },
})

dots.command("weather", {
	check = [[
		bin="$HOME/.local/bin/weather"
		[ -x "$bin" ] && "$bin" --version >/dev/null 2>&1
	]],
	apply = "curl -sSL https://raw.githubusercontent.com/phcurado/weather/main/install.sh | sh",
})

dots.command("tern", {
	check = dots.platform.family == "darwin"
		and [[test -x /Applications/Tern.app/Contents/MacOS/tern || test -x "$HOME/Applications/Tern.app/Contents/MacOS/tern"]]
		or [[test -x "$HOME/.local/share/tern/build/tern"]],
	apply = [[installer=$(curl -fsSL https://stencil.so/tern.sh) && sh -c "$installer"]],
})

dots.command("tpane", {
	check = [[
		bin="$HOME/.local/bin/tpane"
		[ -x "$bin" ] && "$bin" --version >/dev/null 2>&1
	]],
	apply = "curl -sSL https://raw.githubusercontent.com/phcurado/tpane/main/install.sh | sh",
})
