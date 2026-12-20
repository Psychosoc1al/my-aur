# my-aur

Personal Arch Linux `PKGBUILD` mirror and binary `pacman` repository maintained automatically via GitHub Actions (`pkgctl` + `nvchecker` + `makepkg` + `repo-add`).

## Packages

- **`keet-bin`** — Peer-to-Peer encrypted text & video chat (tracked from `https://static.keet.io/downloads/`)
- **`keymapper-bin`** — Cross-platform context-aware key remapper (tracked from `houmain/keymapper` GitHub releases)
- **`rscode-bin`** — Visual Studio Code rebuilt as a native Rust app on GPUI (tracked from `rokartur/rscode` GitHub releases)
- **`v2rayn-aot-bin`** — GUI client for Xray/sing-box/mihomo, Native AOT build (tracked from `2dust/v2rayN` GitHub releases including pre-releases)
- **`xremap-hypr-bin`** — Dynamic key remapper for Hyprland (tracked from `xremap/xremap` GitHub releases)

## Usage

Add the repository to `/etc/pacman.conf`:

```ini
[my-aur]
SigLevel = Optional TrustAll
Server = https://github.com/Psychosoc1al/my-aur/releases/download/repo
```

Then sync and update as usual:

```bash
sudo pacman -Syu
```

`yay`, `pacman`, and `checkupdates` (including `dizziee.system-updates`) will pick up updates automatically.

## Adding a Package

1. Create `packages/<pkgname>/PKGBUILD` and `packages/<pkgname>/.nvchecker.toml`.
2. Push to `main` and trigger the **Update & Build Packages** workflow (or wait for the daily schedule).
