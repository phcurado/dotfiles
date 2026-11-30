local common_packages = require("dots.packages")

local packages = {
	"1password",
	"1password-cli",
	"bluetui",
	"brave-bin",
	"cava",
	"cliphist",
	"ddcutil",
	"discord",
	"docker",
	"docker-compose",
	"ghostty",
	"github-cli",
	"grim",
	"gpu-screen-recorder",
	"inotify-tools",
	"jujutsu",
	"luciole",
	"neovim-nightly-bin",
	"networkmanager",
	"niri",
	"noctalia",
	"obsidian",
	"playerctl",
	"polkit-kde-agent",
	"postgresql",
	"power-profiles-daemon",
	"qt5-wayland",
	"qt6-wayland",
	"sddm",
	"slurp",
	"spotify-launcher",
	"tailscale",
	"twingate",
	"ttf-0xproto-nerd",
	"unzip",
	"wl-clipboard",
	"wlsunset",
	"wtype",
	"xdg-desktop-portal-gnome",
	"xdg-desktop-portal-gtk",
	"xwayland-satellite",
}

local groups = {
	"docker",
	"wheel",
}

local systemd_services = {
	"bluetooth.service",
	"docker.service",
	"NetworkManager.service",
}

dots.symlink("~/.face", ".face")
dots.symlink("~/.config/niri", ".config/niri")
dots.symlink("~/.config/noctalia", ".config/noctalia")
dots.symlink("~/.config/wallpapers", ".config/wallpapers")

dots.systemd.install({
	"systemd/automatic-timezone.service",
	"systemd/automatic-timezone.timer",
})

dots.pacman.install({
	"base-devel",
	"git",
})

dots.paru.enable({ method = "pacman" })

dots.paru.install(common_packages)
dots.paru.install(packages)

dots.command("sops age key", {
	check = "scripts/sops-age-key check",
	apply = "scripts/sops-age-key apply",
	needs = { "package:paru:1password-cli" },
})

dots.group.create(groups)
dots.user.add_to_groups(groups)

dots.systemd.enable(systemd_services)
dots.systemd.start(systemd_services)
dots.systemd.enable({ "automatic-timezone.timer" })
dots.systemd.start({ "automatic-timezone.timer" })
