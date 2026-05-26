#!/usr/bin/env bash
# hypr-brightness-tui — instalador idempotente.
#
#   bash install.sh
#
# Hace:
#   1. Verifica dependencias (brightnessctl, ddcutil opcional).
#   2. Copia bin/{brightness-monitor,brightness-tui} a ~/.local/bin/.
#   3. Auto-detecta monitores con `hyprctl monitors -j` y genera
#      ~/.config/hypr-brightness-tui/monitors.conf clasificando cada uno como
#      backlight / ddc / info.
#   4. Inyecta un módulo `custom/brightness` en ~/.config/waybar/config.jsonc
#      (entre marcadores BEGIN/END para que uninstall.sh lo borre limpio).
#   5. Inyecta su selector CSS en ~/.config/waybar/style.css.
#   6. Inyecta una window rule en ~/.config/hypr/hyprland.lua para que el TUI
#      se abra centrado, flotante y pinned.
#   7. Reinicia waybar y recarga Hyprland.

set -euo pipefail

# -------- paths --------
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN_DIR="${HOME}/.local/bin"
CFG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/hypr-brightness-tui"
WAYBAR_CONFIG="${HOME}/.config/waybar/config.jsonc"
WAYBAR_STYLE="${HOME}/.config/waybar/style.css"
HYPR_CONFIG="${HOME}/.config/hypr/hyprland.lua"

# Block markers — must be valid comments in each target file format.
# JSONC and CSS both accept /* ... */; Lua uses --.
BEGIN_MARK="/* >>> hypr-brightness-tui >>> */"
END_MARK="/* <<< hypr-brightness-tui <<< */"
LUA_BEGIN="-- >>> hypr-brightness-tui >>>"
LUA_END="-- <<< hypr-brightness-tui <<<"

# -------- colors and helpers --------
# Use $'...' so escapes become real bytes that survive %s interpolation.
C_RESET=$'\e[0m'
C_DIM=$'\e[2m'
C_BOLD=$'\e[1m'
C_CYAN=$'\e[36m'
C_YELLOW=$'\e[33m'
C_GREEN=$'\e[32m'
C_RED=$'\e[31m'
C_MAGENTA_BOLD=$'\e[1;35m'
C_GREEN_BOLD=$'\e[1;32m'

# All progress output goes to stderr so stdout stays clean for redirects.
log()    { printf '%s==>%s %s\n' "$C_CYAN" "$C_RESET" "$*" >&2; }
info()   { printf '    %s• %s%s\n' "$C_DIM" "$*" "$C_RESET" >&2; }
hilite() { printf '    %s→%s %s\n' "$C_CYAN" "$C_RESET" "$*" >&2; }
warn()   { printf '%s!! %s%s\n' "$C_YELLOW" "$*" "$C_RESET" >&2; }
die()    { printf '%sxx %s%s\n' "$C_RED" "$*" "$C_RESET" >&2; exit 1; }
header() { printf '\n%s── %s ──%s\n' "$C_MAGENTA_BOLD" "$*" "$C_RESET" >&2; }

need() { command -v "$1" >/dev/null 2>&1 || die "missing dependency: $1"; }
have() { command -v "$1" >/dev/null 2>&1; }

# Print a one-line version for a binary. Tools that print "usage: ..." on
# --version get re-tried with their native `version` subcommand (hyprctl, etc).
version_of() {
  local cmd=$1 v
  v=$("$cmd" --version 2>/dev/null | head -n1)
  if [[ -z "$v" || "$v" =~ ^[Uu]sage ]]; then
    v=$("$cmd" version 2>/dev/null | head -n1)
  fi
  if [[ -z "$v" ]]; then
    v=$("$cmd" -v 2>/dev/null | head -n1)
  fi
  echo "${v:-(unknown)}"
}

remove_block() {
  local file=$1 begin=$2 end=$3 before after
  [[ -f "$file" ]] || return 0
  if grep -qF -- "$begin" "$file"; then
    before=$(wc -l < "$file")
    # awk's index() does literal string matching — avoids the trap of sed
    # interpreting * (or any other regex meta) inside markers like /* >>> ... */.
    awk -v b="$begin" -v e="$end" '
      index($0, b)              { in_block = 1; next }
      in_block && index($0, e)  { in_block = 0; next }
      in_block                  { next }
      { print }
    ' "$file" > "$file.tmp" && mv "$file.tmp" "$file"
    after=$(wc -l < "$file")
    info "removed previous block from $file ($((before - after)) lines)"
  fi
}

append_block() {
  local file=$1 begin=$2 end=$3 content=$4 before after
  mkdir -p "$(dirname "$file")"
  before=$([[ -f "$file" ]] && wc -l < "$file" || echo 0)
  remove_block "$file" "$begin" "$end"
  {
    echo
    echo "$begin"
    printf '%s\n' "$content"
    echo "$end"
  } >> "$file"
  after=$(wc -l < "$file")
  hilite "appended $((after - before)) lines to $file"
}

header "1. Checking dependencies"
need hyprctl;       info "hyprctl       $(version_of hyprctl       | sed 's/^Hyprland //')"
need waybar;        info "waybar        $(version_of waybar)"
need brightnessctl; info "brightnessctl $(version_of brightnessctl | head -c 60)"
need python3;       info "python3       $(python3 --version 2>&1 | sed 's/^Python //')"

if have ddcutil; then
  info "ddcutil       $(version_of ddcutil | head -c 60)"
else
  warn "ddcutil       (not installed — DDC/CI monitors will fall back to gamma/info)"
fi

if have wl-gammarelay-rs; then
  info "wl-gammarelay-rs $(version_of wl-gammarelay-rs | head -c 60)"
else
  warn "wl-gammarelay-rs (not installed — non-HDR external monitors without DDC/CI won't be controllable)"
fi

if have omarchy-launch-or-focus-tui; then
  info "omarchy-launch-or-focus-tui  (found)"
else
  warn "omarchy-launch-or-focus-tui  (not found — TUI window rule won't auto-apply)"
fi

# True when wl-gammarelay-rs is reachable on the user D-Bus session.
HAS_GAMMARELAY_RUNNING=0
if have wl-gammarelay-rs && busctl --user list 2>/dev/null | grep -q '^rs\.wl-gammarelay'; then
  HAS_GAMMARELAY_RUNNING=1
  info "wl-gammarelay-rs daemon: ${C_GREEN}running${C_RESET} on D-Bus"
elif have wl-gammarelay-rs; then
  info "wl-gammarelay-rs daemon: ${C_YELLOW}not running${C_RESET} (will skip gamma mode)"
fi

header "2. Installing binaries to $BIN_DIR"
mkdir -p "$BIN_DIR"
for b in brightness-monitor brightness-status brightness-tui; do
  install -m 0755 "$REPO_DIR/bin/$b" "$BIN_DIR/$b"
  info "$b → $BIN_DIR/$b"
done

header "3. Detecting monitors"
mkdir -p "$CFG_DIR"
MON_CONFIG="$CFG_DIR/monitors.conf"

# Discover available backlight devices once.
declare -a BACKLIGHTS=()
default_bl=""
for d in /sys/class/backlight/amdgpu_bl* /sys/class/backlight/intel_backlight /sys/class/backlight/acpi_video*; do
  [[ -e "$d" ]] && BACKLIGHTS+=("$(basename "$d")")
done
if (( ${#BACKLIGHTS[@]} > 0 )); then
  default_bl="${BACKLIGHTS[0]}"
  info "backlight devices: ${BACKLIGHTS[*]}  (default: $default_bl)"
else
  info "backlight devices: (none found in /sys/class/backlight)"
fi

# Build DRM-connector → i2c-bus map from `ddcutil detect` once.
declare -A DDC_BUS_BY_OUTPUT=()
if have ddcutil; then
  while IFS= read -r line; do
    if [[ "$line" =~ ^Display\ [0-9] ]]; then
      cur_bus=""; cur_conn=""; valid=1
    elif [[ "$line" =~ ^Invalid\ display ]]; then
      valid=0
    elif [[ "$line" =~ I2C\ bus:\ +/dev/i2c-([0-9]+) ]]; then
      cur_bus="${BASH_REMATCH[1]}"
    elif [[ "$line" =~ DRM_connector:\ +card[0-9]+-(.+)$ ]]; then
      cur_conn="${BASH_REMATCH[1]}"
      if (( valid )) && [[ -n "$cur_bus" && -n "$cur_conn" ]]; then
        DDC_BUS_BY_OUTPUT[$cur_conn]=$cur_bus
      fi
    fi
  done < <(sudo -n ddcutil detect 2>/dev/null || ddcutil detect 2>/dev/null || true)

  if (( ${#DDC_BUS_BY_OUTPUT[@]} > 0 )); then
    info "DDC/CI detected for:"
    for k in "${!DDC_BUS_BY_OUTPUT[@]}"; do
      info "    $k  →  /dev/i2c-${DDC_BUS_BY_OUTPUT[$k]}"
    done
  else
    info "DDC/CI: no responding monitors"
  fi
fi

# Show what hyprctl reports per monitor.
info "hyprctl monitors:"
hyprctl monitors -j | python3 -c '
import json, sys
for m in json.load(sys.stdin):
    name = m.get("name", "")
    desc = m.get("description", "") or "(no description)"
    cm   = m.get("colorManagementPreset", "") or "auto"
    sdr  = m.get("sdrBrightness")
    res  = "{}x{}@{:.0f}".format(m.get("width",0), m.get("height",0), m.get("refreshRate",0))
    print(f"    {name:10}  {res:14}  cm={cm:6}  sdrBrightness={sdr}  {desc}")
'

if [[ -f "$MON_CONFIG" ]]; then
  hilite "preserving existing $MON_CONFIG (delete it to regenerate)"
else
  header "4. Classifying monitors"
  {
    echo "# Auto-generated by hypr-brightness-tui install.sh"
    echo "# Format: OUTPUT|LABEL|MODE[|EXTRA]"
    echo "# See config/monitors.conf.example in the repo for the full spec."
    echo
    while IFS=$'\t' read -r name desc cm_preset; do
      label="${desc:-$name}"
      # Resolution order: backlight → ddc → hdr → gamma → info
      if [[ "$name" =~ ^eDP ]] && [[ -n "$default_bl" ]]; then
        info "$name → ${C_CYAN}backlight${C_RESET}  (matched eDP* and found /sys/class/backlight/$default_bl)"
        echo "${name}|${label}|backlight|${default_bl}"
      elif [[ -n "${DDC_BUS_BY_OUTPUT[$name]:-}" ]]; then
        info "$name → ${C_CYAN}ddc${C_RESET}  (DDC/CI responds on bus ${DDC_BUS_BY_OUTPUT[$name]})"
        echo "${name}|${label}|ddc|${DDC_BUS_BY_OUTPUT[$name]}"
      elif [[ "$cm_preset" == "hdr" || "$cm_preset" == "hdredid" ]]; then
        info "$name → ${C_CYAN}hdr${C_RESET}  (colorManagementPreset=$cm_preset)"
        echo "${name}|${label}|hdr"
      elif (( HAS_GAMMARELAY_RUNNING )); then
        info "$name → ${C_CYAN}gamma${C_RESET}  (wl-gammarelay-rs is running on D-Bus)"
        echo "${name}|${label}|gamma"
      else
        info "$name → ${C_YELLOW}info${C_RESET}  (no backlight, no DDC/CI, cm=$cm_preset, wl-gammarelay-rs not running)"
        echo "${name}|${label}|info"
      fi
    done < <(hyprctl monitors -j | python3 -c '
import json, sys
for m in json.load(sys.stdin):
    name = m.get("name", "")
    desc = m.get("description", "") or ""
    cm   = m.get("colorManagementPreset", "") or ""
    print(f"{name}\t{desc}\t{cm}")
')
  } > "$MON_CONFIG"
  hilite "wrote $MON_CONFIG"
fi

header "5. Patching configs"

# Module definition. Trivial — all the logic lives in brightness-status / brightness-monitor.
# The leading comma is added by the Python patcher only if needed.
read -r -d '' WAYBAR_MOD <<'JSON' || true
"custom/brightness": {
    "exec": "brightness-status",
    "return-type": "json",
    "interval": 10,
    "signal": 11,
    "tooltip": true,
    "on-click": "omarchy-launch-or-focus-tui brightness-tui",
    "on-scroll-up":   "brightness-monitor up   $(awk -F'|' '!/^#/ && NF { print $1; exit }' \"${XDG_CONFIG_HOME:-$HOME/.config}/hypr-brightness-tui/monitors.conf\")",
    "on-scroll-down": "brightness-monitor down $(awk -F'|' '!/^#/ && NF { print $1; exit }' \"${XDG_CONFIG_HOME:-$HOME/.config}/hypr-brightness-tui/monitors.conf\")"
  }
JSON

log "waybar config: $WAYBAR_CONFIG"
if [[ -f "$WAYBAR_CONFIG" ]]; then
  before=$(wc -l < "$WAYBAR_CONFIG")
  python3 - "$WAYBAR_CONFIG" "$BEGIN_MARK" "$END_MARK" "$WAYBAR_MOD" <<'PY'
import re, sys, pathlib
path, begin, end, block = sys.argv[1:5]
text = pathlib.Path(path).read_text()
# Strip any previous block (including a leading comma we may have inserted).
text = re.sub(r",?\s*" + re.escape(begin) + r".*?" + re.escape(end) + r"\n?", "", text, flags=re.S)
# Insert before the last "}" of the top-level object.
idx = text.rstrip().rfind("}")
if idx == -1:
    sys.exit("malformed waybar config")
# Decide if we need a leading comma. Iteratively strip trailing whitespace
# and /* ... */ block comments so we look at the last *real* JSON character.
# Without this, another module's "/* <<< marker <<< */" right before us
# would fool the heuristic into skipping the comma.
prefix = text[:idx]
while True:
    stripped = prefix.rstrip()
    if stripped.endswith("*/"):
        cstart = stripped.rfind("/*")
        if cstart != -1:
            prefix = stripped[:cstart]
            continue
    prefix = stripped
    break
needs_comma = prefix.endswith(("}", "]", '"')) or (prefix and prefix[-1].isdigit())
sep = ",\n" if needs_comma else "\n"
insertion = f"{sep}  {begin}\n  {block}\n  {end}\n"
new = text[:idx] + insertion + text[idx:]
pathlib.Path(path).write_text(new)
PY
  after=$(wc -l < "$WAYBAR_CONFIG")
  hilite "inserted custom/brightness block ($((after - before)) lines)"
else
  warn "no $WAYBAR_CONFIG found, skipping waybar config patch"
fi

# Add the module to modules-right if not present.
if [[ -f "$WAYBAR_CONFIG" ]] && ! grep -qE '"modules-right":[^]]*"custom/brightness"' "$WAYBAR_CONFIG"; then
  python3 - "$WAYBAR_CONFIG" <<'PY'
import re, sys, pathlib
path = sys.argv[1]
text = pathlib.Path(path).read_text()
def patch(m):
    body = m.group(1)
    if '"custom/brightness"' in body:
        return m.group(0)
    if '"pulseaudio"' in body:
        body = body.replace('"pulseaudio"', '"custom/brightness",\n    "pulseaudio"', 1)
    else:
        body = body.rstrip().rstrip(",") + ',\n    "custom/brightness"'
    return f'"modules-right": [{body}]'
new = re.sub(r'"modules-right":\s*\[(.*?)\]', patch, text, count=1, flags=re.S)
pathlib.Path(path).write_text(new)
PY
  hilite "added \"custom/brightness\" to modules-right"
else
  info "modules-right already contains custom/brightness"
fi

log "waybar style: $WAYBAR_STYLE"
if [[ -f "$WAYBAR_STYLE" ]]; then
  if ! grep -q '#custom-brightness' "$WAYBAR_STYLE"; then
    cat >> "$WAYBAR_STYLE" <<CSS

$BEGIN_MARK
#custom-brightness {
  min-width: 12px;
  margin: 0 7.5px;
}
$END_MARK
CSS
    hilite "appended #custom-brightness selector (6 lines)"
  else
    info "#custom-brightness selector already present"
  fi
fi

log "hyprland config: $HYPR_CONFIG"
if [[ -f "$HYPR_CONFIG" ]]; then
  append_block "$HYPR_CONFIG" "$LUA_BEGIN" "$LUA_END" \
    'o.window("org.omarchy.brightness-tui", { float = true, center = true, pin = true, size = { 520, 280 } })'
else
  warn "no $HYPR_CONFIG found, skipping hyprland rule"
fi

header "6. Reloading services"
if have omarchy; then
  info "omarchy restart waybar"
  omarchy restart waybar >/dev/null 2>&1 || warn "omarchy restart waybar failed"
else
  info "pkill waybar && waybar &"
  pkill waybar 2>/dev/null && (setsid waybar >/dev/null 2>&1 &) || true
fi
info "hyprctl reload"
hyprctl reload >/dev/null 2>&1 || warn "hyprctl reload failed"

# Wait briefly and verify
sleep 0.5
if pgrep -x waybar >/dev/null; then
  info "waybar is running (PID $(pgrep -x waybar | head -1))"
else
  warn "waybar is NOT running after reload — try 'waybar' in a terminal to see errors"
fi

if [[ -z "$(hyprctl configerrors 2>&1)" ]]; then
  info "hyprctl configerrors: none"
else
  warn "hyprctl configerrors reported issues — check 'hyprctl configerrors'"
fi

# -------- final summary --------
printf '\n\e[1;32m═══ install complete ═══\e[0m\n\n'

printf '\e[1mFiles modified:\e[0m\n'
hilite "$BIN_DIR/brightness-monitor   (new/updated)"
hilite "$BIN_DIR/brightness-status    (new/updated)"
hilite "$BIN_DIR/brightness-tui       (new/updated)"
hilite "$MON_CONFIG                   (generated)"
hilite "$WAYBAR_CONFIG                (block injected)"
hilite "$WAYBAR_STYLE                 (selector added)"
hilite "$HYPR_CONFIG                  (window rule added)"
echo

printf '\e[1mClassified monitors:\e[0m\n'
awk -F'|' '!/^#/ && NF { printf "  • %-12s %s  [\033[36m%s\033[0m]\n", $1, $2, $3 }' "$MON_CONFIG"
echo

printf '\e[1mVerify:\e[0m\n'
hilite "look for the 󰃟 icon in waybar"
hilite "click it → TUI opens centered, floating, pinned"
hilite "  ↑↓ to switch monitor, ←→ to adjust ±5%%, 1-9 to jump to N0%%"
echo

printf '\e[1mNext steps:\e[0m\n'

if grep -q '|ddc|' "$MON_CONFIG" 2>/dev/null && ! id -nG "$USER" | grep -qw i2c; then
  printf '  • Monitores DDC/CI: añádete al grupo i2c para evitar sudo:\n'
  printf '      \e[36msudo usermod -aG i2c "$USER"\e[0m\n'
  printf '    Después cierra sesión y vuelve a entrar.\n'
fi

if grep -q '|info$' "$MON_CONFIG" 2>/dev/null; then
  printf '  • Hay monitores en \e[33minfo\e[0m (sin control por software). Opciones:\n'
  if ! have wl-gammarelay-rs; then
    printf '      \e[1mA)\e[0m Instala wl-gammarelay-rs (CTM por output, sobre SDR):\n'
    printf '           \e[36momarchy pkg aur add wl-gammarelay-rs\e[0m\n'
    printf '         Luego añade autostart en ~/.config/hypr/autostart.lua:\n'
    printf '           \e[36mo.launch_on_start("wl-gammarelay-rs")\e[0m\n'
    printf '         Y re-ejecuta este installer (borra primero %s).\n' "$MON_CONFIG"
  elif (( ! HAS_GAMMARELAY_RUNNING )); then
    printf '      \e[1mA)\e[0m wl-gammarelay-rs está instalado pero no corriendo. Lánzalo:\n'
    printf '           \e[36msetsid uwsm-app -- wl-gammarelay-rs >/dev/null 2>&1 &\e[0m\n'
    printf '         (y considera añadirlo al autostart de Hyprland).\n'
  fi
  printf '      \e[1mB)\e[0m Activa HDR en el monitor desde ~/.config/hypr/monitors.lua:\n'
  printf '           \e[36mhl.monitor({ output = "<NAME>", ..., cm = "hdr" })\e[0m\n'
  printf '         y re-ejecuta este installer (cambia a modo hdr).\n'
fi

printf '\nTo undo everything: \e[36m./uninstall.sh\e[0m  (or \e[36m--purge\e[0m to also remove monitors.conf)\n'
