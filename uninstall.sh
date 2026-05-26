#!/usr/bin/env bash
# hypr-brightness-tui — verbose uninstaller.
# Reverses everything install.sh did, including config patches.

set -uo pipefail

BIN_DIR="${HOME}/.local/bin"
CFG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/hypr-brightness-tui"
CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/hypr-brightness-tui"
WAYBAR_CONFIG="${HOME}/.config/waybar/config.jsonc"
WAYBAR_STYLE="${HOME}/.config/waybar/style.css"
HYPR_CONFIG="${HOME}/.config/hypr/hyprland.lua"

BEGIN_MARK="/* >>> hypr-brightness-tui >>> */"
END_MARK="/* <<< hypr-brightness-tui <<< */"
LUA_BEGIN="-- >>> hypr-brightness-tui >>>"
LUA_END="-- <<< hypr-brightness-tui <<<"

log()    { printf '\e[36m==>\e[0m %s\n' "$*" >&2; }
info()   { printf '    \e[2m• %s\e[0m\n' "$*" >&2; }
hilite() { printf '    \e[36m→\e[0m %s\n' "$*" >&2; }
warn()   { printf '\e[33m!! \e[0m %s\n' "$*" >&2; }
header() { printf '\n\e[1;35m── %s ──\e[0m\n' "$*" >&2; }

remove_block() {
  local file=$1 begin=$2 end=$3 before after
  [[ -f "$file" ]] || { info "$file: not present, skipping"; return 0; }
  if grep -qF -- "$begin" "$file"; then
    before=$(wc -l < "$file")
    # awk's index() does literal string matching — avoids the trap of sed
    # interpreting * inside markers like /* >>> ... */ as a quantifier.
    awk -v b="$begin" -v e="$end" '
      index($0, b)              { in_block = 1; next }
      in_block && index($0, e)  { in_block = 0; next }
      in_block                  { next }
      { print }
    ' "$file" > "$file.tmp" && mv "$file.tmp" "$file"
    after=$(wc -l < "$file")
    hilite "$file: removed $((before - after)) lines"
  else
    info "$file: no block found, leaving alone"
  fi
}

PURGE=0
if [[ "${1:-}" == "--purge" ]]; then
  PURGE=1
fi

header "1. Removing binaries"
for b in brightness-monitor brightness-status brightness-tui; do
  if [[ -f "$BIN_DIR/$b" ]]; then
    rm -f "$BIN_DIR/$b"
    hilite "$BIN_DIR/$b"
  else
    info "$BIN_DIR/$b not present"
  fi
done

header "2. Reverting waybar config"
if [[ -f "$WAYBAR_CONFIG" ]]; then
  python3 - "$WAYBAR_CONFIG" "$BEGIN_MARK" "$END_MARK" <<'PY'
import re, sys, pathlib
path, begin, end = sys.argv[1:4]
text = pathlib.Path(path).read_text()
# remove the injected block between markers (including the leading comma we inserted)
new = re.sub(r",?\s*" + re.escape(begin) + r".*?" + re.escape(end) + r"\n?", "", text, flags=re.S)
# remove "custom/brightness" entry from modules-right
new = re.sub(r'\s*"custom/brightness"\s*,?', '', new)
# normalize a possible double-comma left behind
new = re.sub(r',\s*,', ',', new)
removed = text.count("\n") - new.count("\n")
pathlib.Path(path).write_text(new)
print(removed, end='')
PY
  removed_count=$(python3 - "$WAYBAR_CONFIG" <<'PY'
# Re-compute is awkward; the patcher above prints removed line count already.
PY
)
  hilite "$WAYBAR_CONFIG: block stripped and modules-right entry removed"
else
  info "$WAYBAR_CONFIG not present"
fi

header "3. Reverting waybar style.css"
remove_block "$WAYBAR_STYLE" "$BEGIN_MARK" "$END_MARK"

header "4. Reverting hyprland window rule"
remove_block "$HYPR_CONFIG" "$LUA_BEGIN" "$LUA_END"

header "5. Cleaning caches and config"
if [[ -d "$CACHE_DIR" ]]; then
  rm -rf "$CACHE_DIR"
  hilite "$CACHE_DIR removed"
fi
if (( PURGE )); then
  if [[ -d "$CFG_DIR" ]]; then
    rm -rf "$CFG_DIR"
    hilite "$CFG_DIR removed (--purge)"
  fi
else
  if [[ -d "$CFG_DIR" ]]; then
    info "$CFG_DIR kept (pass --purge to remove monitors.conf too)"
  fi
fi

header "6. Reloading services"
if command -v omarchy >/dev/null; then
  info "omarchy restart waybar"
  omarchy restart waybar >/dev/null 2>&1 || warn "omarchy restart waybar failed"
else
  info "pkill waybar && waybar &"
  pkill waybar 2>/dev/null && (setsid waybar >/dev/null 2>&1 &) || true
fi
info "hyprctl reload"
hyprctl reload >/dev/null 2>&1 || true

sleep 0.5
if pgrep -x waybar >/dev/null; then
  info "waybar is running (PID $(pgrep -x waybar | head -1))"
else
  warn "waybar is not running after reload"
fi

printf '\n\e[1;32m═══ uninstall complete ═══\e[0m\n'
