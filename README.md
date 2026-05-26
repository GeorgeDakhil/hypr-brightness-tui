# hypr-brightness-tui

A floating TUI panel for adjusting per-monitor brightness from waybar — same UX as the
volume mixer (`wiremix`) that ships with [Omarchy](https://omarchy.org), but for
brightness.

![Brightness panel](docs/screenshot.png)

Click the brightness icon in waybar → a centered, pinned, floating terminal opens
with sliders for every monitor on the system. Scroll on the icon also works as a
quick adjust for the primary monitor.

## How it works

The TUI is just bash + ANSI — no GTK app, no extra runtime. Hyprland's window
rules make it float, center, and pin above all other windows.

For each monitor, the installer picks the best available control mechanism
following this fallback chain:

| # | Mode        | Used when                                           | Mechanism                                              |
|---|-------------|-----------------------------------------------------|--------------------------------------------------------|
| 1 | `backlight` | Laptop panel with `/sys/class/backlight/*`          | `brightnessctl`                                        |
| 2 | `ddc`       | External monitor advertises DDC/CI (`ddcutil detect`) | `ddcutil setvcp 10 N` over i2c                       |
| 3 | `hdr`       | Hyprland reports `colorManagementPreset = hdr`      | `hyprctl keyword monitor … sdrbrightness N`            |
| 4 | `gamma`     | `wl-gammarelay-rs` installed **and** running        | D-Bus `UpdateBrightnessOutput` (per-output CTM, SDR)   |
| 5 | `info`      | None of the above                                   | Read-only; use the monitor's physical controls         |

You can override the auto-detected mode by editing
`~/.config/hypr-brightness-tui/monitors.conf` — the file is plain
`OUTPUT|LABEL|MODE[|EXTRA]` lines.

## Requirements

- [Omarchy](https://omarchy.org) (or any Hyprland + Waybar setup; some helpers
  are Omarchy-specific — see [Non-Omarchy use](#non-omarchy-use)).
- `brightnessctl` — laptop backlight
- `python3` — only used by the installer to patch JSONC safely
- *(optional)* `ddcutil` — for external monitors with DDC/CI
- *(optional)* [`wl-gammarelay-rs`](https://github.com/MaxVerevkin/wl-gammarelay-rs)
  — for monitors that don't support DDC/CI **and** aren't in HDR mode. Available
  on the AUR (`paru -S wl-gammarelay-rs`). Same role that KWin's built-in
  per-output CTM plays in KDE.

## Install

```bash
git clone https://github.com/<you>/hypr-brightness-tui.git
cd hypr-brightness-tui
./install.sh
```

The installer:

1. Verifies dependencies.
2. Copies `brightness-monitor` and `brightness-tui` to `~/.local/bin/`.
3. Detects your monitors via `hyprctl monitors -j`, figures out which support
   DDC/CI via `ddcutil detect`, and writes
   `~/.config/hypr-brightness-tui/monitors.conf`.
4. Injects a `custom/brightness` module into `~/.config/waybar/config.jsonc`,
   plus CSS in `style.css`, between `/* >>> hypr-brightness-tui >>> */` /
   `/* <<< hypr-brightness-tui <<< */` markers (the only comment syntax that
   JSONC and CSS both accept).
5. Adds a Hyprland window rule in `~/.config/hypr/hyprland.lua` so the TUI
   floats, centers, and stays pinned above all windows.
6. Reloads waybar and Hyprland.

### DDC/CI permissions

If any of your monitors is detected as DDC/CI, add your user to the `i2c` group
to avoid `sudo` on every brightness change:

```bash
sudo usermod -aG i2c $USER
```

Then **log out and back in** — group membership is read at session start.

## Uninstall

```bash
./uninstall.sh           # leaves your monitors.conf in place
./uninstall.sh --purge   # also removes ~/.config/hypr-brightness-tui/
```

The uninstaller removes the injected blocks by matching the BEGIN/END markers,
so the rest of your waybar / hyprland config is untouched.

## Customizing monitors

Edit `~/.config/hypr-brightness-tui/monitors.conf`. Format:

```
# OUTPUT|LABEL|MODE[|EXTRA]
eDP-1|Laptop|backlight|amdgpu_bl1
HDMI-A-1|MSI MAG 27CQ6F|ddc|4
DP-1|Samsung Smart Monitor|info
```

- `OUTPUT` — exactly as in `hyprctl monitors` (`eDP-1`, `HDMI-A-1`, …).
- `LABEL` — the friendly name shown in the TUI.
- `MODE` — `backlight`, `ddc`, or `info`.
- `EXTRA`:
  - `backlight` → device name in `/sys/class/backlight` (e.g. `amdgpu_bl1`).
  - `ddc` → i2c bus number (`4`). If omitted, looked up via `ddcutil detect`.
  - `info` → ignored.

Re-run the installer to regenerate the file (delete it first), or just edit it
by hand — changes are picked up on the next TUI launch.

## Language

The TUI runs in **English by default**. Set `HBT_LANG=es` to switch to
Spanish, or `HBT_LANG=auto` to follow your system's `$LANG`. The waybar
module reads the env from your session, so to make it permanent, export it
once from your shell profile or set it in `~/.config/hypr/envs.lua`:

```lua
hl.env("HBT_LANG", "es")
```

Inside the TUI, press `?` for a help screen with all the keys, mode
explanations, and concrete commands for activating monitors stuck on
`info`. Any key closes the help.

## Keybindings (inside the TUI)

| Key                | Action                          |
| ------------------ | ------------------------------- |
| `↑` / `↓`          | Switch monitor                  |
| `←` / `→`          | Adjust ±5%                      |
| `Shift + ←` / `→`  | Adjust ±1% (fine)               |
| `1`–`9`            | Jump to 10%–90%                 |
| `0`                | 100%                            |
| `?`                | Open help (modes, install hints) |
| `q` / `Esc`        | Close                           |

## Non-Omarchy use

The installer assumes Omarchy's `omarchy-launch-or-focus-tui` helper. If you're
on plain Hyprland + Waybar:

- Replace `omarchy-launch-or-focus-tui brightness-tui` with your terminal of
  choice, e.g.:
  ```jsonc
  "on-click": "foot --app-id=org.brightness.tui -e brightness-tui"
  ```
- Add a matching window rule for `app_id` `org.brightness.tui` in
  `hyprland.conf`:
  ```
  windowrulev2 = float, class:^(org\\.brightness\\.tui)$
  windowrulev2 = center, class:^(org\\.brightness\\.tui)$
  windowrulev2 = pin, class:^(org\\.brightness\\.tui)$
  windowrulev2 = size 520 280, class:^(org\\.brightness\\.tui)$
  ```

## Troubleshooting

**The MSI monitor shows `error (¿grupo i2c?)`** — you're not in the `i2c` group
yet, or you added yourself but haven't logged out and back in. Run
`groups | grep -w i2c` to verify.

**The brightness icon is missing from the bar** — make sure
`"custom/brightness"` is listed in `modules-right` in `config.jsonc`. The
installer tries to add it automatically; if your config is unusual, add it
manually next to `pulseaudio`.

**The TUI doesn't center / float** — verify Hyprland picked up the window rule:
```bash
hyprctl configerrors
grep brightness-tui ~/.config/hypr/hyprland.lua
```

**A monitor without DDC/CI shows up as `info`** — the installer didn't find a
software path. Two ways to upgrade it:

- **Enable HDR for that monitor** in `~/.config/hypr/monitors.lua`:
  ```lua
  hl.monitor({ output = "DP-1", ..., cm = "hdr" })
  ```
  Re-run `./install.sh` and it will switch to `hdr` mode (uses Hyprland's
  native `sdrbrightness`). Note: this changes the monitor's color space.

- **Install `wl-gammarelay-rs`**:
  ```bash
  paru -S wl-gammarelay-rs        # or your AUR helper of choice
  # then add to ~/.config/hypr/autostart.lua:
  #   o.launch_on_start("wl-gammarelay-rs")
  ```
  Start it and re-run `./install.sh` — the monitor switches to `gamma` mode.

If you don't want to install anything, leave it as `info` and use the monitor's
physical controls.

## License

[MIT](LICENSE)
