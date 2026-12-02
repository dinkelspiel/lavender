#!/usr/bin/env bash
# Install lavender on THIS computer as the desktop and the login screen, then reboot into it.
#
#   scripts/install-local.sh              build, install, switch the display manager to lavender, ask to reboot
#   scripts/install-local.sh --yes        same, without questions (reboots at the end)
#   scripts/install-local.sh --no-reboot  install and switch, but don't reboot
#   scripts/install-local.sh --dry-run    print what would be done, change nothing
#   scripts/install-local.sh --revert     switch back to the previous display manager (e.g. GDM) and ask to reboot
#
# What it does (Arch Linux; run as your normal user, it asks for sudo):
#   1. installs the runtime + build packages with pacman (wlroots 0.20, greetd, foot, the GNOME app stack, …)
#   2. builds lavender (release) with the Jai compiler in ~/jai (or $JAI)
#   3. installs the binaries to /usr/local/bin, assets + shaders to /usr/local/share/lavender, a lavender-session
#      launcher, a wayland-session entry (so GDM etc. can also start lavender), PAM + greetd config
#   4. disables the current display manager (GDM) and enables greetd with lavender's login screen
#   5. reboots
#
# Nothing is uninstalled: GDM, Hyprland and their configs stay. If lavender's login screen fails to start three times
# in a row, greetd falls back to its text login (agreety), which starts Hyprland (or a shell). From any TTY
# (Ctrl+Alt+F2) you can always run:  scripts/install-local.sh --revert
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD

YES= REBOOT=1 DRY= MODE=install
for a in "$@"; do
    case "$a" in
        --yes|-y)      YES=1 ;;
        --no-reboot)   REBOOT= ;;
        --dry-run)     DRY=1 ;;
        --revert)      MODE=revert ;;
        -h|--help)     sed -n '2,22p' "$0"; exit 0 ;;
        *) echo "unknown option: $a (see --help)"; exit 1 ;;
    esac
done

PREFIX=/usr/local
SHARE=$PREFIX/share/lavender
STATE=/var/lib/lavender
JAI=${JAI:-$HOME/jai/bin/jai-linux}

say()  { printf '\033[1;35m[lavender]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[lavender]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[lavender]\033[0m %s\n' "$*" >&2; exit 1; }
run()  { if [[ -n $DRY ]]; then printf '  + %s\n' "$*"; else "$@"; fi; }
# write a root-owned file from stdin: sudo_write MODE PATH
sudo_write() {
    if [[ -n $DRY ]]; then printf '  + write %s (mode %s)\n' "$2" "$1"; cat >/dev/null; return; fi
    local tmp; tmp=$(mktemp); cat >"$tmp"
    sudo install -Dm"$1" "$tmp" "$2"; rm -f "$tmp"
}
confirm() {
    [[ -n $YES || -n $DRY ]] && return 0
    read -r -p "$1 [y/N] " r; [[ $r == [yY]* ]]
}

current_dm() {
    local l; l=$(readlink -f /etc/systemd/system/display-manager.service 2>/dev/null || true)
    [[ -n $l ]] && basename "$l"
}

# ---------------------------------------------------------------- preflight
[[ $EUID -ne 0 ]] || die "run this as your normal user (it uses sudo where needed), not as root"
command -v pacman >/dev/null || die "this script is for Arch Linux (pacman not found)"
command -v systemctl >/dev/null || die "systemd is required"
if [[ -z $DRY ]]; then sudo -v || die "sudo is required"; fi

# ---------------------------------------------------------------- revert
if [[ $MODE == revert ]]; then
    prev=$(cat "$STATE/previous-display-manager" 2>/dev/null || true)
    [[ -n $prev ]] || prev=gdm.service
    say "switching the login screen back to $prev"
    run sudo systemctl disable greetd.service
    run sudo systemctl enable --force "$prev"
    if [[ -f /etc/greetd/config.toml.lavender-backup ]]; then
        run sudo mv -f /etc/greetd/config.toml.lavender-backup /etc/greetd/config.toml
    fi
    say "done. lavender stays installed (pick it in $prev's session menu, or re-run this script without --revert)."
    if [[ -n $REBOOT ]] && confirm "Reboot now?"; then run sudo systemctl reboot; fi
    exit 0
fi

# ---------------------------------------------------------------- 1. packages
PKGS=(
    # build
    base-devel clang shaderc wayland wayland-protocols python curl zstd git
    # compositor + shell runtime
    wlroots0.20 libinput libxkbcommon xkeyboard-config vulkan-icd-loader mesa pam
    greetd foot fuzzel grim wl-clipboard xdg-utils wtype librsvg brightnessctl adwaita-cursors noto-fonts
    # quick settings backends (installed, not enabled: your network/bluetooth setup is left as it is)
    networkmanager bluez-utils pipewire wireplumber power-profiles-daemon
    # GNOME app stack: Nautilus, the GNOME (GTK4/libadwaita) file chooser, default apps
    nautilus xdg-desktop-portal xdg-desktop-portal-gnome xdg-desktop-portal-gtk xdg-desktop-portal-wlr
    loupe papers gnome-text-editor file-roller showtime decibels gvfs dconf
)
# power-profiles-daemon conflicts with tlp / auto-cpufreq: keep the laptop's own power management if it has one
if pacman -Q tlp >/dev/null 2>&1 || pacman -Q auto-cpufreq >/dev/null 2>&1; then
    keep=(); for p in "${PKGS[@]}"; do [[ $p == power-profiles-daemon ]] || keep+=("$p"); done; PKGS=("${keep[@]}")
fi
say "1/5 installing packages (pacman --needed: already installed ones are skipped)"
run sudo pacman -S --needed --noconfirm "${PKGS[@]}"
if ! ls /usr/share/vulkan/icd.d/*.json >/dev/null 2>&1; then
    warn "no Vulkan driver found in /usr/share/vulkan/icd.d: install vulkan-intel, vulkan-radeon or nvidia-utils (the sidebar renders with Vulkan)"
fi

# ---------------------------------------------------------------- 2. build
say "2/5 building lavender (release)"
[[ -x $JAI ]] || die "Jai compiler not found at $JAI (install it to ~/jai, or run with JAI=/path/to/jai-linux)"
if [[ -n $DRY ]]; then printf '  + JAI=%s ./build.sh release\n' "$JAI"
else JAI=$JAI ./build.sh release; fi
for b in lavender lavender-shell lavenderctl; do
    [[ -n $DRY || -x build/$b ]] || die "build/$b is missing after the build"
done

# ---------------------------------------------------------------- 3. install
say "3/5 installing to $PREFIX"
run sudo install -Dm755 build/lavender build/lavender-shell build/lavenderctl -t "$PREFIX/bin"
run sudo install -d "$SHARE"
run sudo cp -r assets/fonts assets/config assets/wallpapers "$SHARE/"
run sudo install -Dm644 build/shaders/*.spv -t "$SHARE/shaders"

sudo_write 755 "$PREFIX/bin/lavender-session" <<'EOF'
#!/usr/bin/env bash
# lavender-session — starts the lavender desktop (from greetd, another display manager, or a TTY).
export XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=lavender XDG_SESSION_DESKTOP=lavender
export XCURSOR_THEME="${XCURSOR_THEME:-Adwaita}" XCURSOR_SIZE="${XCURSOR_SIZE:-24}"
LOGDIR="${XDG_STATE_HOME:-$HOME/.local/state}/lavender"; LOG="$LOGDIR/session.log"
mkdir -p "$LOGDIR"; [[ -f $LOG ]] && mv -f "$LOG" "$LOG.old"
echo "=== lavender-session $(date -Is) ===" >>"$LOG"
# A crash restarts the compositor if the session ran for > 10 s (a broken build doesn't loop); a clean quit ends it.
while true; do
    start=$(date +%s)
    /usr/local/bin/lavender "$@" >>"$LOG" 2>&1; rc=$?
    echo "=== compositor exited with status $rc ===" >>"$LOG"
    if [[ $rc -ne 0 && $(( $(date +%s) - start )) -gt 10 ]]; then sleep 1; continue; fi
    break
done
systemctl --user stop lavender-session.target >/dev/null 2>&1 || true
exit "$rc"
EOF

# the greeter falls back to greetd's text login (→ Hyprland if installed) when lavender can't start three times running
FALLBACK_CMD=bash
for c in Hyprland hyprland; do command -v "$c" >/dev/null 2>&1 && { FALLBACK_CMD=$c; break; }; done
sudo_write 755 "$PREFIX/bin/lavender-greeter" <<EOF
#!/usr/bin/env bash
# lavender-greeter — greetd's greeter (runs as the \`greeter\` user): lavender's login screen.
export XDG_SESSION_TYPE=wayland LIBSEAT_BACKEND=logind
export XCURSOR_THEME="\${XCURSOR_THEME:-Adwaita}" XCURSOR_SIZE="\${XCURSOR_SIZE:-24}"
export LAVENDER_SESSION_CMD=/usr/local/bin/lavender-session
LOG=/tmp/lavender-greeter.log FAILS=/tmp/lavender-greeter.fails
n=\$(cat "\$FAILS" 2>/dev/null || echo 0)
if [[ \$n -ge 3 ]]; then
    # lavender's login screen keeps failing on this machine: text login instead (revert: scripts/install-local.sh --revert)
    exec /usr/bin/agreety --cmd "$FALLBACK_CMD"
fi
start=\$(date +%s)
cd /usr/local/bin
/usr/local/bin/lavender --greeter >"\$LOG" 2>&1; rc=\$?
if [[ \$rc -ne 0 && \$(( \$(date +%s) - start )) -lt 5 ]]; then echo \$((n + 1)) >"\$FAILS"; else rm -f "\$FAILS"; fi
exit \$rc
EOF

sudo_write 644 /usr/share/wayland-sessions/lavender.desktop <<'EOF'
[Desktop Entry]
Name=lavender
Comment=lavender Wayland desktop
Exec=/usr/local/bin/lavender-session
Type=Application
DesktopNames=lavender
EOF

sudo_write 644 /etc/pam.d/lavender <<'EOF'
# /etc/pam.d/lavender — used by the lavender lock screen (pam_authenticate only)
auth include login
EOF

# ---------------------------------------------------------------- 4. login screen: greetd + lavender's greeter
say "4/5 switching the login screen to lavender (greetd)"
prev=$(current_dm || true)
if [[ -n $prev && $prev != greetd.service ]]; then
    run sudo install -d "$STATE"
    if [[ -n $DRY ]]; then printf '  + remember %s in %s/previous-display-manager\n' "$prev" "$STATE"
    else echo "$prev" | sudo tee "$STATE/previous-display-manager" >/dev/null; fi
fi
if [[ -f /etc/greetd/config.toml && ! -f /etc/greetd/config.toml.lavender-backup ]] && ! grep -q lavender-greeter /etc/greetd/config.toml; then
    run sudo cp /etc/greetd/config.toml /etc/greetd/config.toml.lavender-backup
fi
sudo_write 644 /etc/greetd/config.toml <<'EOF'
# /etc/greetd/config.toml — lavender's login screen (scripts/install-local.sh; --revert restores the previous one)
[terminal]
vt = 1

[default_session]
command = "/usr/local/bin/lavender-greeter"
user = "greeter"
EOF
# the greeter user (created by the greetd package) needs the GPU and input devices
for g in video input render seat; do
    getent group "$g" >/dev/null && run sudo usermod -aG "$g" greeter
done
if [[ -n $prev && $prev != greetd.service ]]; then run sudo systemctl disable "$prev"; fi
run sudo systemctl enable --force greetd.service

# ---------------------------------------------------------------- 5. reboot
say "5/5 installed."
cat <<EOF

  Login screen   lavender (greetd)    — was: ${prev:-none}
  Session        /usr/local/bin/lavender-session (also listed in GDM's session menu)
  Logs           ~/.local/state/lavender/session.log, /tmp/lavender-greeter.log
  Go back        scripts/install-local.sh --revert   (from any TTY: Ctrl+Alt+F2)

EOF
if [[ -n $REBOOT ]]; then
    if confirm "Reboot into lavender now?"; then run sudo systemctl reboot
    else say "not rebooting; lavender's login screen starts on the next boot."; fi
fi
