#!/usr/bin/env bash
# Install PGGB for Linux from its kit, as a system service that runs as the user who runs this script.
#
#   ./install_pggb.sh pggb-linux-<version>.tar.gz
#                         install or update PGGB, then start it as a system service, now and at every boot
#                         (sudo systemctl enable --now pggb), run as your user
#   ./install_pggb.sh --direct-ethernet pggb-linux-<version>.tar.gz
#                         the same, with Direct Ethernet to PGGB-Audio-Link endpoints
#   ./install_pggb.sh --no-direct-ethernet pggb-linux-<version>.tar.gz
#                         the same, with Direct Ethernet taken away again
#   ./install_pggb.sh --no-bridge pggb-linux-<version>.tar.gz
#                         the same, without setting up the PGGB Bridge (one set up before is left as it is)
#   ./install_pggb.sh --window pggb-linux-<version>.tar.gz
#                         install with no service running: a PGGB service installed before is disabled and stopped,
#                         not removed, so "sudo systemctl enable --now pggb" brings it back; start PGGB from your
#                         desktop yourself
#   ./install_pggb.sh --remove
#                         remove what this script installed, as its install record lists it; PGGB's data is kept
#   ./install_pggb.sh --purge
#                         the same as --remove, then delete PGGB's data (settings, licence, the Library, logs) after
#                         you confirm
#   Add --dry-run to any of these: the script prints every action and changes nothing.
#
# Run it as your normal user, not as root. sudo asks for your password once, at the start.
# PGGB runs as the system service "pggb", as your user, so its settings, the Library and its logs stay in your home
# folder. The service has the audio group (SupplementaryGroups=audio), so no reboot is needed for it.
# An install by an older script that ran PGGB as a user service (systemctl --user) moves over: that service is stopped
# and removed, your settings and data stay, and the system service takes its place.
# The PGGB Bridge, which takes a player's audio into PGGB-Live, is set up on every install unless --no-bridge is given:
# ALSA's loopback card "PGGBBridge" (loaded now and at every boot), the device "pggb_bridge" for players, and a mark that
# keeps PulseAudio and PipeWire off that card. Running the script again repairs a setup left half done.
# Direct Ethernet is off on a first install, and an update keeps it as it was. With it, the service holds one extra
# permission: CAP_NET_RAW, which lets PGGB send raw Ethernet frames.
# Where SELinux enforces (Fedora and its kind), a system service may not start programs in a home folder: the script
# adds a rule that labels ~/pggb/bin as system programs (bin_t), and installs policycoreutils-python-utils for semanage
# when it is missing. With dnf, the PGGB Bridge's loopback module snd-aloop comes in kernel-modules-extra, installed when
# the module is missing. When firewalld runs, or ufw is active, the script opens TCP port 8180 for the web Remote.
# tar and gzip, which read and unpack the kit, are installed first when they are missing (a minimal install, Fedora
# Server's for one, has no tar).
# The script records what it adds in /var/lib/pggb/install.record: packages it installed (only those that were not there
# before), a group it made or added you to, the service, the PGGB Bridge's files, the loopback module it loaded, an
# SELinux rule, a firewalld port or ufw rule, PGGB's folder ~/pggb and its older copies ~/pggb.old-<date-time>. --remove
# undoes only what that record lists. It never touches your music, an output folder you chose, or anything that was there
# before PGGB was installed.
# Version 4.0.4, 26 December 2026.
set -euo pipefail

R="${PGGB_TEST_ROOT:-}"   # tests only: a folder that stands in for / (empty: the real system)
APP_DIR="$HOME/pggb"
OUT_LOG="$APP_DIR/logs/pggb.out"
USER_UNIT="$HOME/.config/systemd/user/pggb.service"                       # an older script's user service
USER_WANTS="$HOME/.config/systemd/user/default.target.wants/pggb.service"
SYSTEM_UNIT="$R/etc/systemd/system/pggb.service"
SYSTEM_MARK="# pggb.service -- written by install_pggb.sh"
REC_DIR="$R/var/lib/pggb"
RECORD="$REC_DIR/install.record"
WORK_DIR="$HOME/PGGB"     # PGGB's temporary files, cache and diagnostic logs
ME="$(id -un)"

# The PGGB Bridge's files (the kit's install notes, "PGGB Bridge"). Each starts with BRIDGE_MARK; the script touches
# only files that carry it.
BRIDGE_MARK="# PGGB Bridge -- written by install_pggb.sh"
BR_MODPROBE="$R/etc/modprobe.d/pggb-bridge.conf"
BR_LOAD="$R/etc/modules-load.d/pggb-bridge.conf"
BR_ALIAS="$R/etc/alsa/conf.d/60-pggb-bridge.conf"
BR_ASOUND="$R/etc/asound.conf"   # the alias goes here, between BRIDGE_MARK and BR_END, where ALSA reads no conf.d
BR_END="# end of the PGGB Bridge -- written by install_pggb.sh"
BR_UDEV="$R/etc/udev/rules.d/89-pggb-bridge.rules"

say()  { printf '%s\n' "$*"; }
fail() { printf 'Stopped: %s\n' "$*" >&2; exit 1; }

usage() {
    awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
    exit "${1:-0}"
}

BOOT=0
WINDOW=0
REMOVE=0
PURGE=0
DRY=0
BRIDGE=1    # 0: --no-bridge
DIRECT=""   # empty: as it was (off on a first install); 1: --direct-ethernet; 0: --no-direct-ethernet
KIT=""
while [ $# -gt 0 ]; do
    case "$1" in
        --boot)    BOOT=1 ;;
        --window)  WINDOW=1 ;;
        --remove)  REMOVE=1 ;;
        --purge)   REMOVE=1; PURGE=1 ;;
        --dry-run) DRY=1 ;;
        --no-bridge) BRIDGE=0 ;;
        --direct-ethernet)    [ "$DIRECT" != 0 ] || fail "give --direct-ethernet or --no-direct-ethernet, not both."; DIRECT=1 ;;
        --no-direct-ethernet) [ "$DIRECT" != 1 ] || fail "give --direct-ethernet or --no-direct-ethernet, not both."; DIRECT=0 ;;
        -h|--help) usage 0 ;;
        -*)        say "Unknown option: $1"; usage 2 ;;
        *)         [ -z "$KIT" ] || fail "give one kit file only"; KIT="$1" ;;
    esac
    shift
done

[ "$(id -u)" -ne 0 ] || fail "run this as your normal user, not as root (PGGB runs as your user)."
[ "$DRY" -eq 0 ] || say "Dry run: every action is printed, and nothing is changed."
exec 3<&0   # the answers to questions: the script's own input, also inside loops that read lists

# A change to the system: made, or with --dry-run only printed
run() {
    if [ "$DRY" -eq 1 ]; then say "  would run: $*"; return 0; fi
    "$@"
}

# What a step did ($1); --dry-run did nothing, so it prints what the step would do ($2) instead
did() { if [ "$DRY" -eq 1 ]; then say "$2"; else say "$1"; fi; }

# A yes/no question, answered from the input (a terminal, or a pipe); no answer is No. --dry-run asks nothing and
# prints the steps a yes would take.
ask() {
    local a=""
    if [ "$DRY" -eq 1 ]; then say "  would ask: $1 [y/N]  (the steps printed next are those of a yes)"; return 0; fi
    printf '%s [y/N] ' "$1"
    read -r a <&3 || a=""
    case "$a" in
        y|Y|yes|Yes|YES) return 0 ;;
        *) return 1 ;;
    esac
}

# One password prompt for the whole run: sudo -v once, and its timestamp kept fresh until the script ends.
SUDO_KEEP=""
sudo_once() {
    [ "$DRY" -eq 0 ] || return 0
    [ -z "$SUDO_KEEP" ] || return 0
    command -v sudo >/dev/null 2>&1 || fail "this needs sudo, which this system does not have: $1."
    say "sudo asks for your password once, for: $1."
    sudo -v || fail "sudo did not accept the password."
    # its own input and output, so that a pipe from this script (| tee) closes when the script ends
    ( while kill -0 "$$" 2>/dev/null; do sudo -n true 2>/dev/null || exit 0; sleep 50; done ) </dev/null >/dev/null 2>&1 &
    SUDO_KEEP=$!
    trap 'kill "$SUDO_KEEP" 2>/dev/null || true' EXIT
}

size_of() { { du -sh -- "$1" 2>/dev/null || true; } | cut -f1; }

# ---------------------------------------------------------------- the install record
# One line per thing this script added: "<kind> <value>". Kinds: package, group_made, group_added, unit, file, block,
# module, selinux_fcontext, firewalld_port, ufw_port, kit, old, made_dir; and older_install (PGGB was installed by an older script before the record began). Root
# owns it; each line is written as soon as the change is made, so a run stopped half way leaves a true record.
REC_LINES=""
record_read() {
    REC_LINES=""
    if [ -f "$RECORD" ]; then REC_LINES="$(cat "$RECORD")"; fi
    return 0
}
rec_has()    { printf '%s\n' "$REC_LINES" | grep -qxF -- "$1"; }
rec_values() { printf '%s\n' "$REC_LINES" | sed -n "s/^$1 //p"; }   # the values of one kind, one per line

record_add() {
    if rec_has "$1"; then return 0; fi
    REC_LINES="${REC_LINES:+$REC_LINES
}$1"
    if [ "$DRY" -eq 1 ]; then say "  would record: $1"; return 0; fi
    printf '%s\n' "$1" | sudo tee -a "$RECORD" >/dev/null
}

# A new record, before the first change (an existing one is kept and added to)
record_start() {
    local made=""
    [ ! -f "$RECORD" ] || return 0
    [ -d "$REC_DIR" ] || made="$REC_DIR"
    REC_LINES="# PGGB's install record -- written by install_pggb.sh. --remove undoes only what it lists.
format 1
user $ME
home $HOME"
    if [ "$OLDER" -eq 1 ]; then REC_LINES="$REC_LINES
older_install 1"; fi
    if [ -n "$made" ]; then REC_LINES="$REC_LINES
made_dir $made"; fi
    if [ "$DRY" -eq 1 ]; then
        say "  would start the install record $RECORD with:"
        printf '%s\n' "$REC_LINES" | sed 's/^/    | /'
        return 0
    fi
    sudo install -d -m 755 "$REC_DIR"
    printf '%s\n' "$REC_LINES" | sudo tee "$RECORD" >/dev/null
    sudo chmod 644 "$RECORD"
}

# A root file with this content (mode 644). Folders it has to make are recorded too.
put_root_file() {
    local path=$1 content=$2 tmp d made=()
    d="$(dirname "$path")"
    while [ ! -d "$d" ]; do made+=("$d"); d="$(dirname "$d")"; done
    if [ "$DRY" -eq 1 ]; then
        say "  would write $path:"
        printf '%s\n' "$content" | sed 's/^/    | /'
    else
        tmp="$(mktemp)"
        printf '%s\n' "$content" > "$tmp"
        sudo install -D -m 644 "$tmp" "$path"
        rm -f "$tmp"
    fi
    for d in ${made[@]+"${made[@]}"}; do record_add "made_dir $d"; done
    return 0
}

# ---------------------------------------------------------------- the service
have_user_systemd() {
    command -v systemctl >/dev/null 2>&1 && systemctl --user show-environment >/dev/null 2>&1
}
user_unit_present() { [ -f "$USER_UNIT" ] || [ -L "$USER_WANTS" ]; }

# This script's system unit (its first line carries SYSTEM_MARK). A unit of that name it did not write is never touched.
unit_is_ours() {
    [ -f "$SYSTEM_UNIT" ] || return 1
    case "$(head -n 1 "$SYSTEM_UNIT")" in
        "$SYSTEM_MARK"*) return 0 ;;
    esac
    return 1
}
direct_was_on() { unit_is_ours && grep -qx 'AmbientCapabilities=CAP_NET_RAW' "$SYSTEM_UNIT"; }

# The service's needs: systemd running the system and sudo, and a home folder path a unit file can name as it is
need_system_systemd() {
    command -v systemctl >/dev/null 2>&1 || fail "PGGB's service needs systemd."
    case "$(systemctl is-system-running 2>/dev/null || true)" in
        ""|offline|unknown) fail "PGGB's service needs systemd running this system (systemctl is-system-running)." ;;
    esac
    case "$APP_DIR" in
        *[!A-Za-z0-9._/-]*) fail "PGGB's service needs a home folder path with no spaces or special characters; yours is $HOME." ;;
    esac
}

# The system unit: the kit's launcher, run by the system's manager as this user, with the audio group, and with
# CAP_NET_RAW as an ambient capability for Direct Ethernet (as the PGGB-Audio-Link endpoint's own unit holds it). The
# app itself is not changed. User= makes systemd set HOME, USER and LOGNAME and the user's own groups at every start.
unit_text() {
    local de="" cap=""
    if [ "$DIRECT" -eq 1 ]; then
        de=" (Direct Ethernet)"
        cap="AmbientCapabilities=CAP_NET_RAW
"
    fi
    cat <<EOF
$SYSTEM_MARK$de.
# PGGB with no screen (its screen is the web Remote), as a system service run as $ME with the kit's own launcher. Its
# settings, the Library and its logs stay in $ME's home folder. To remove it: install_pggb.sh --remove
[Unit]
Description=PGGB with no screen (its screen is the web Remote)
After=network-online.target sound.target
Wants=network-online.target

[Service]
Type=exec
User=$ME
SupplementaryGroups=audio
WorkingDirectory=~
ExecStart=$APP_DIR/bin/pggb-launch
${cap}KillMode=mixed
TimeoutStopSec=15
Restart=no

[Install]
WantedBy=multi-user.target
EOF
}

stop_services() {
    if have_user_systemd && systemctl --user is-active --quiet pggb 2>/dev/null; then
        say "Stopping the running PGGB (the old user service)..."
        run systemctl --user stop pggb
    fi
    if unit_is_ours && systemctl is-active --quiet pggb 2>/dev/null; then
        say "Stopping the running PGGB service..."
        run sudo systemctl stop pggb
    fi
    return 0
}

remove_system_unit() {
    run sudo systemctl disable --now pggb || true
    run sudo rm -f "$SYSTEM_UNIT"
    run sudo systemctl daemon-reload
    did "Removed PGGB's system service." "  would remove PGGB's system service"
}

# --window: the service disabled and stopped, never removed, so that a plain enable brings it back. Its unit stays in
# the record, so --remove still removes it.
disable_system_unit() {
    run sudo systemctl disable --now pggb || true
    record_add "unit $SYSTEM_UNIT"
    did "Disabled and stopped PGGB's system service. Its unit stays: sudo systemctl enable --now pggb brings it back." \
        "  would disable and stop PGGB's system service, and keep its unit (sudo systemctl enable --now pggb brings it back)"
}

# PGGB's processes run from this user's kit folders (~/pggb, ~/pggb.old-*), one "<pid> <how>" line each: how is
# "system" (the system service), "user" (an older script's user service) or "hand" (started some other way).
pggb_pids() {
    local p exe cg
    for p in "$R"/proc/[0-9]*; do
        exe="$(readlink "$p/exe" 2>/dev/null)" || continue
        case "$exe" in
            "$APP_DIR"/*|"$APP_DIR".old-*/*) ;;
            *) continue ;;
        esac
        cg="$(cat "$p/cgroup" 2>/dev/null)" || cg=""
        case "$cg" in
            */user@*/pggb.service*) say "${p##*/} user" ;;
            */pggb.service*)        say "${p##*/} system" ;;
            *)                      say "${p##*/} hand" ;;
        esac
    done
    return 0
}
hand_pids() { pggb_pids | awk '$2 == "hand" { print $1 }'; }
show_pids() {   # each process: its number and command line
    local p
    for p in "$@"; do say "  process $p: $(tr '\0' ' ' < "$R/proc/$p/cmdline" 2>/dev/null || true)"; done
}

# Ends PGGBs started by hand from the kit's folders: TERM, up to 15 s, then KILL
stop_hand_pggbs() {
    local p left
    for p in "$@"; do run kill -TERM "$p" 2>/dev/null || true; done
    [ "$DRY" -eq 0 ] || { say "  would wait up to 15 s, then end any still running (kill -KILL)"; return 0; }
    for _ in $(seq 1 15); do
        left=0
        for p in "$@"; do if kill -0 "$p" 2>/dev/null; then left=1; fi; done
        [ "$left" -eq 1 ] || break
        sleep 1
    done
    for p in "$@"; do if kill -0 "$p" 2>/dev/null; then kill -KILL "$p" 2>/dev/null || true; fi; done
    say "Stopped the PGGB started by hand (process $*)."
}

# An older script's user service: stopped, disabled and its files removed. Settings and data stay.
remove_user_unit() {
    user_unit_present || return 0
    if have_user_systemd; then
        run systemctl --user disable --now pggb 2>/dev/null || true
        run rm -f "$USER_UNIT" "$USER_WANTS"
        run systemctl --user daemon-reload || true
    else
        if pggb_pids | grep -q ' user$'; then
            fail "PGGB's old user service is running, and this login cannot reach its manager (systemctl --user). Log in as $ME directly (not with su or sudo), then run this script again."
        fi
        run rm -f "$USER_UNIT" "$USER_WANTS"
    fi
    did "Removed the old user service (systemctl --user). Your settings and data stay." \
        "  would remove the old user service (systemctl --user); your settings and data would stay"
}

# Linger: an older script turned it on (loginctl enable-linger) to start its user service at boot. This one never does.
linger_on() { [ -e "$R/var/lib/systemd/linger/$ME" ]; }

# Does this kit's PGGB have Direct Ethernet on Linux (9.1.48 and newer)? Its program then carries the Linux reason text
# "... needs PGGB's network permission on this computer"; older kits carry the switch's name but no Linux raw Ethernet.
kit_has_direct() { grep -a -q "network permission on this computer" "$APP_DIR/bin/pggb" 2>/dev/null; }
KIT_VER=""   # the kit's version, from its file name (pggb-linux-<version>.tar.gz), for the messages

# After the start: does the running PGGB hold CAP_NET_RAW (bit 13 of its effective set)?
direct_check() {
    local pid cap=""
    pid="$(systemctl show -p MainPID --value pggb 2>/dev/null || true)"
    if [ -n "$pid" ] && [ "$pid" != 0 ] && [ -r "/proc/$pid/status" ]; then
        cap="$(awk '/^CapEff:/ {print $2}' "/proc/$pid/status")"
    fi
    if [ -n "$cap" ] && [ $(( 0x$cap & 0x2000 )) -ne 0 ]; then
        say "Direct Ethernet: PGGB holds its network permission."
    elif [ -n "$cap" ]; then
        say "Note: PGGB started without its network permission, so it sends over UDP. See: systemctl status pggb"
    else
        say "Could not read PGGB's network permission yet. See: systemctl status pggb"
    fi
}

# ---------------------------------------------------------------- packages
PKG=""
if command -v pacman >/dev/null 2>&1; then PKG=pacman
elif command -v apt-get >/dev/null 2>&1; then PKG=apt
elif command -v dnf >/dev/null 2>&1; then PKG=dnf
elif command -v zypper >/dev/null 2>&1; then PKG=zypper
fi

# Every installed package, by the name its remove command takes
pkg_list() {
    # shellcheck disable=SC2016  # dpkg-query's own ${...} fields
    case "$PKG" in
        pacman) pacman -Qq ;;
        apt)    dpkg-query -W -f='${Status}\t${binary:Package}\n' | awk -F'\t' '$1 == "install ok installed" { print $2 }' ;;
        dnf|zypper) rpm -qa --qf '%{NAME}.%{ARCH}\n' ;;
    esac | sort -u
}

pkg_present() {
    # shellcheck disable=SC2016
    case "$PKG" in
        pacman) pacman -Q "$1" >/dev/null 2>&1 ;;
        apt)    dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q 'install ok installed' ;;
        dnf|zypper) rpm -q "$1" >/dev/null 2>&1 ;;
        *) return 1 ;;
    esac
}

# Can these packages go together, with nothing else installed needing any of them? Changes nothing. Package managers
# that would remove what depends on a package (apt, dnf, zypper) are asked in a form that never does: apt-get's
# simulation must list only these, and rpm -e --test refuses outright.
pkg_can_remove() {
    local out n names
    case "$PKG" in
        pacman) LC_ALL=C pacman -R --print "$@" >/dev/null 2>&1 ;;   # no -n: pacman 7.1 refuses --nosave with --print
        apt)
            out="$(LC_ALL=C apt-get -s purge "$@" 2>/dev/null)" || return 1
            names="$(printf '%s\n' "$@" | sed 's/:.*//')"
            while read -r n; do
                [ -n "$n" ] || continue
                printf '%s\n' "$names" | grep -qxF -- "${n%%:*}" || return 1
            done < <(printf '%s\n' "$out" | awk '$1 == "Purg" || $1 == "Remv" { print $2 }')
            return 0 ;;
        dnf|zypper) sudo rpm -e --test "$@" >/dev/null 2>&1 ;;
        *) return 1 ;;
    esac
}

pkg_remove() {
    case "$PKG" in
        pacman) run sudo pacman -Rn --noconfirm "$@" ;;
        apt)    run sudo apt-get purge -y "$@" ;;
        dnf|zypper) run sudo rpm -e "$@" ;;
    esac
}

# Of these packages, the most that can go together: pacman -Rns' rule (a package goes only when nothing else needs
# it), kept to this list, so that nothing outside it is ever removed
removable_of() {
    local chosen=() left=("$@") rest=() p more=1
    while [ "$more" -eq 1 ] && [ "${#left[@]}" -gt 0 ]; do
        more=0
        rest=()
        for p in "${left[@]}"; do
            if pkg_can_remove ${chosen[@]+"${chosen[@]}"} "$p"; then chosen+=("$p"); more=1; else rest+=("$p"); fi
        done
        left=(${rest[@]+"${rest[@]}"})
    done
    if [ "${#chosen[@]}" -gt 0 ]; then printf '%s\n' "${chosen[@]}"; fi
    return 0
}

# A package's dependencies as installed now, the kinds apt installs (Depends, Pre-Depends, Recommends) all the way down:
# one name per line
apt_deps() {
    LC_ALL=C apt-cache depends --recurse --installed --no-suggests --no-conflicts --no-breaks --no-replaces \
        --no-enhances "$1" 2>/dev/null | awk -v p="$1" '/^[^ <]/ && $1 != p { print $1 }' | sort -u
}

# One package with what only it needed, the package manager's own way: for an install with no record, whose
# dependencies are not known. pacman -Rns and dnf remove take those dependencies with the package. apt-get purge takes
# the package alone, so its dependencies are read first; those of them that apt would then autoremove are named, and go
# on a yes.
remove_with_deps() {
    local deps="" sim="" p cands=() go=()
    if ! pkg_can_remove "$1"; then
        did "Kept $1: other software on this computer needs it." "  would keep $1: other software on this computer needs it"
        return 0
    fi
    case "$PKG" in
        pacman) run sudo pacman -Rns --noconfirm "$1" ;;
        apt)    deps="$(apt_deps "$1")" || true
                run sudo apt-get purge -y "$1" ;;
        dnf)    run sudo dnf remove -y "$1" ;;
        zypper) run sudo rpm -e "$1" ;;
    esac
    case "$PKG" in
        pacman|dnf) did "Removed $1 and the packages that only it needed." "  would remove $1 and the packages that only it needed" ;;
        *)          did "Removed $1." "  would remove $1" ;;
    esac
    [ "$PKG" = apt ] || return 0
    # what apt would autoremove now; a dry run removed nothing, so: what it would autoremove with the package
    if [ "$DRY" -eq 1 ]; then
        sim="$(LC_ALL=C apt-get -s purge --autoremove "$1" 2>/dev/null)" || sim=""
    else
        sim="$(LC_ALL=C apt-get -s autoremove --purge 2>/dev/null)" || sim=""
    fi
    while IFS= read -r p; do
        if [ -n "$p" ] && printf '%s\n' "$deps" | grep -qxF -- "$p"; then cands+=("$p"); fi
    done < <(printf '%s\n' "$sim" | awk '$1 == "Purg" || $1 == "Remv" { print $2 }')
    [ "${#cands[@]}" -gt 0 ] || return 0
    if [ "$DRY" -eq 1 ]; then
        go=("${cands[@]}")
    else
        while IFS= read -r p; do
            if [ -n "$p" ]; then go+=("$p"); fi
        done < <(removable_of "${cands[@]}")
    fi
    if [ "${#go[@]}" -gt 0 ] && ask "Remove what $1 needed and nothing needs now (apt would autoremove these): ${go[*]}?"; then
        pkg_remove "${go[@]}"
        did "Removed ${go[*]}." "  would remove ${go[*]}"
    fi
    return 0
}

# Runs a package manager's install command with sudo and records each package the install added; returns its result
install_recorded() {
    local before after p rc=0
    if [ "$DRY" -eq 1 ]; then say "  would run: sudo $*, and record each package it adds"; return 0; fi
    before="$(pkg_list)"
    sudo "$@" || rc=$?
    after="$(pkg_list)"
    while IFS= read -r p; do
        if [ -n "$p" ]; then record_add "package $p"; fi
    done < <(comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$after"))
    return "$rc"
}

# ---------------------------------------------------------------- tar and gzip, which read and unpack the kit
# A minimal install (Fedora Server's, for one) has no tar. They are installed before the kit is read, so before the
# install record starts: the packages added wait in KIT_TOOLS_ADDED until record_start, then go in the record.
kit_tools_missing() {
    local t m=""
    for t in tar gzip; do command -v "$t" >/dev/null 2>&1 || m="${m:+$m }$t"; done
    printf '%s' "$m"
}
KIT_TOOLS_ADDED=""
setup_kit_tools() {
    local miss cmd words before after
    miss="$(kit_tools_missing)"
    [ -n "$miss" ] || return 0
    case "$PKG" in
        pacman) cmd="pacman -S --needed --noconfirm $miss" ;;
        apt)    cmd="apt-get install -y $miss" ;;
        dnf)    cmd="dnf install -y $miss" ;;
        zypper) cmd="zypper --non-interactive install $miss" ;;
        *) fail "the kit needs $miss, which this system does not have, and this script does not know its package manager. Install $miss yourself, then run this script again." ;;
    esac
    say "The kit needs $miss, which this system does not have; installing: sudo $cmd"
    if [ "$DRY" -eq 1 ]; then say "  would run: sudo $cmd, and record each package it adds"; return 0; fi
    sudo_once "$miss (to read the kit), PGGB's service, its install record, ALSA's tools if they are missing, and the PGGB Bridge"
    read -r -a words <<< "$cmd"
    before="$(pkg_list)"
    if ! sudo "${words[@]}"; then
        if [ "$PKG" = apt ]; then   # a new system may not have read its package lists yet
            if sudo apt-get update; then sudo "${words[@]}" || true; fi
        fi
    fi
    after="$(pkg_list)"
    KIT_TOOLS_ADDED="$(comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$after"))"
    miss="$(kit_tools_missing)"
    [ -z "$miss" ] || fail "$miss could not be installed. Run: sudo $cmd   then run this script again."
    say "Installed what the kit needs."
}

# ---------------------------------------------------------------- ALSA, the audio group, the PGGB Bridge
alsa_present() { command -v aplay >/dev/null 2>&1 && [ -f "$R/usr/share/alsa/alsa.conf" ]; }

# The command that installs ALSA's tools (alsa-utils, which brings alsa-lib) with this system's package manager
alsa_install_cmd() {
    case "$PKG" in
        pacman) echo "pacman -S --needed --noconfirm alsa-utils" ;;
        apt)    echo "apt-get install -y alsa-utils" ;;
        dnf)    echo "dnf install -y alsa-utils" ;;
        zypper) echo "zypper --non-interactive install alsa-utils" ;;
    esac
}

# Installs alsa-utils when ALSA's tools are missing, and records each package that the install added
setup_alsa() {
    local cmd words before after p
    alsa_present && return 0
    cmd="$(alsa_install_cmd)"
    if [ -z "$cmd" ]; then
        say "ALSA's tools are missing, and this script does not know this system's package manager."
        say "Install alsa-utils (with alsa-lib) yourself, then run this script again."
        return 0
    fi
    say "ALSA's tools are missing; installing them: sudo $cmd"
    if [ "$DRY" -eq 1 ]; then say "  would run: sudo $cmd, and record each package it adds"; return 0; fi
    read -r -a words <<< "$cmd"
    before="$(pkg_list)"
    if ! sudo "${words[@]}"; then
        if [ "$PKG" = apt ]; then   # a new system may not have read its package lists yet
            if sudo apt-get update; then sudo "${words[@]}" || true; fi
        fi
    fi
    after="$(pkg_list)"
    while IFS= read -r p; do
        if [ -n "$p" ]; then record_add "package $p"; fi
    done < <(comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$after"))
    if alsa_present; then
        say "ALSA's tools are installed."
    else
        case "$PKG" in
            pacman) say "ALSA's tools could not be installed. Run: sudo pacman -Syu alsa-utils   then run this script again." ;;
            *)      say "ALSA's tools could not be installed. Run: sudo $cmd   then run this script again." ;;
        esac
    fi
}

in_audio_group() { id -nG "$ME" | tr ' ' '\n' | grep -x audio >/dev/null; }

# The audio group must exist for the unit's SupplementaryGroups=audio. The service needs no membership; a desktop PGGB
# (--window) does, so only --window adds you to the group.
GROUP_ADDED=0
setup_audio_group() {
    if ! getent group audio >/dev/null; then
        run sudo groupadd -r audio
        record_add "group_made audio"
        did "Made the audio group." "  would make the audio group"
    fi
    if [ "$WINDOW" -eq 1 ] && ! in_audio_group; then
        run sudo usermod -aG audio "$ME"
        record_add "group_added audio"
        GROUP_ADDED=1
        did "Added $ME to the audio group." "  would add $ME to the audio group"
    fi
    return 0
}

# A group the script made goes only when no one is in it and it is no user's main group
group_unused() {
    local line gid
    line="$(getent group "$1")" || return 1
    gid="$(printf '%s' "$line" | cut -d: -f3)"
    [ -z "$(printf '%s' "$line" | cut -d: -f4)" ] || return 1
    ! getent passwd | awk -F: -v g="$gid" '$4 == g { f = 1 } END { exit !f }'
}

bridge_card() { grep -E '^ *[0-9]+ \[PGGBBridge *\]' "$R/proc/asound/cards" >/dev/null 2>&1; }
aloop_loaded() { grep -E '^snd_aloop ' "$R/proc/modules" >/dev/null 2>&1; }

# Another use of snd-aloop: a configuration other than ours that loads it or sets its options, or (before ours exists) a
# loaded loopback card that is not the bridge. Then the bridge becomes the second card and the other keeps its own.
other_aloop() {
    local f
    for f in "$R"/etc/modprobe.d/*.conf "$R"/usr/lib/modprobe.d/*.conf "$R"/etc/modules-load.d/*.conf "$R"/usr/lib/modules-load.d/*.conf; do
        [ -f "$f" ] || continue
        [ "$f" = "$BR_MODPROBE" ] || [ "$f" = "$BR_LOAD" ] && continue
        grep -E '^[[:space:]]*(options[[:space:]]+)?snd[-_]aloop([[:space:]]|$)' "$f" >/dev/null && return 0
    done
    [ -f "$BR_MODPROBE" ] && return 1
    grep -E '^ *[0-9]+ \[' "$R/proc/asound/cards" 2>/dev/null | grep -E '\]: Loopback' | grep -v '\[PGGBBridge' >/dev/null
}

# The other loopback card's own option (index, id or pcm_substreams) where another configuration sets one value for it:
# the bridge's options keep it, so that the other card keeps its number and name (11-23: with -1 its card 2 became 0).
other_opt() {
    local f v
    for f in "$R"/etc/modprobe.d/*.conf "$R"/usr/lib/modprobe.d/*.conf; do
        if [ ! -f "$f" ] || [ "$f" = "$BR_MODPROBE" ]; then continue; fi
        v="$(sed -n -E "s/^[[:space:]]*options[[:space:]]+snd[-_]aloop[[:space:]](.*[[:space:]])?$1=([^[:space:],]+)([[:space:]].*)?$/\2/p" "$f" 2>/dev/null | tail -n 1)" || v=""
        if [ -n "$v" ]; then echo "$v"; return 0; fi
    done
    return 0
}

# A root file with this content (its first line BRIDGE_MARK): written when it differs; a file of the same name that this
# script did not write is left as it is. Sets CHANGED=1 when it writes. A file of ours is recorded.
CHANGED=0
put_bridge_file() {
    local path=$1 content=$2
    if [ -f "$path" ]; then
        if [ "$(cat "$path")" = "$content" ]; then record_add "file $path"; return 0; fi
        if ! grep -qF "$BRIDGE_MARK" "$path"; then
            say "Note: $path is not this script's; it is left as it is (the PGGB Bridge may then not work)."
            return 0
        fi
    fi
    put_root_file "$path" "$content"
    record_add "file $path"
    CHANGED=1
}

# The alias's lines; the alias goes to /etc/alsa/conf.d where ALSA reads it, else into /etc/asound.conf between markers
alias_lines() {
    cat <<'EOF'
pcm.pggb_bridge {
	type empty
	slave.pcm "hw:CARD=PGGBBridge,DEV=0"
	hint {
		show on
		description "PGGB Bridge"
	}
}
EOF
}
alsa_reads_confd() { [ -d "$R/etc/alsa/conf.d" ] || grep -q '/etc/alsa/conf.d' "$R/usr/share/alsa/alsa.conf" 2>/dev/null; }

asound_without_block() { [ -f "$BR_ASOUND" ] && awk -v b="$BRIDGE_MARK" -v e="$BR_END" '$0 == b {skip = 1} !skip {print} $0 == e {skip = 0}' "$BR_ASOUND"; }

put_asound_block() {
    local want
    want="$(printf '%s\n%s\n%s' "$BRIDGE_MARK" "$(alias_lines)" "$BR_END")"
    if [ -f "$BR_ASOUND" ] && awk -v b="$BRIDGE_MARK" -v e="$BR_END" '$0 == b {on = 1} on {print} $0 == e {on = 0}' "$BR_ASOUND" | cmp -s - <(printf '%s\n' "$want"); then
        record_add "block $BR_ASOUND"
        return 0
    fi
    put_root_file "$BR_ASOUND" "$({ asound_without_block || true; printf '%s\n' "$want"; })"
    record_add "block $BR_ASOUND"
    CHANGED=1
}

# Every PGGB Bridge file that carries the mark, also one an older script wrote: recorded, so that --remove takes it
bridge_record() {
    local f
    for f in "$BR_MODPROBE" "$BR_LOAD" "$BR_ALIAS" "$BR_UDEV"; do
        if [ -f "$f" ] && grep -qF "$BRIDGE_MARK" "$f"; then record_add "file $f"; fi
    done
    if [ -f "$BR_ASOUND" ] && grep -qxF "$BRIDGE_MARK" "$BR_ASOUND"; then record_add "block $BR_ASOUND"; fi
    return 0
}

bridge_files_present() {
    local f
    for f in "$BR_MODPROBE" "$BR_LOAD" "$BR_ALIAS" "$BR_UDEV"; do
        [ -f "$f" ] && grep -qF "$BRIDGE_MARK" "$f" && return 0
    done
    [ -f "$BR_ASOUND" ] && grep -qxF "$BRIDGE_MARK" "$BR_ASOUND"
}

REBOOT_WHY=""
setup_bridge() {
    local opts oi od os was_loaded=0 mods_dir
    mods_dir="$R/usr/lib/modules/$(uname -r)"
    [ -d "$mods_dir" ] || mods_dir="$R/lib/modules/$(uname -r)"
    if aloop_loaded; then was_loaded=1; fi
    if other_aloop; then
        oi="$(other_opt index)"; od="$(other_opt id)"; os="$(other_opt pcm_substreams)"
        case "$oi" in ""|7) oi=-1 ;; esac   # the bridge keeps 7
        case "$od" in ""|PGGBBridge) od=Loopback ;; esac
        opts="options snd-aloop enable=1,1 index=$oi,7 id=$od,PGGBBridge pcm_substreams=${os:-8},1"
        say "The PGGB Bridge: snd-aloop is used for another loopback card here, so the bridge is its second card."
    else
        opts="options snd-aloop index=7 id=PGGBBridge pcm_substreams=1"
    fi
    CHANGED=0
    put_bridge_file "$BR_MODPROBE" "$(printf '%s\n%s' "$BRIDGE_MARK" "$opts")"
    put_bridge_file "$BR_LOAD" "$(printf '%s\n%s' "$BRIDGE_MARK" "snd-aloop")"
    if alsa_reads_confd; then
        put_bridge_file "$BR_ALIAS" "$(printf '%s\n%s' "$BRIDGE_MARK" "$(alias_lines)")"
    else
        put_asound_block
    fi
    if command -v pulseaudio >/dev/null 2>&1 || command -v pipewire >/dev/null 2>&1; then
        put_bridge_file "$BR_UDEV" "$(printf '%s\n%s' "$BRIDGE_MARK" 'SUBSYSTEM=="sound", ATTRS{id}=="PGGBBridge", ENV{PULSE_IGNORE}="1", ENV{ACP_IGNORE}="1"')"
        run sudo udevadm control --reload 2>/dev/null || true
    fi
    [ "$CHANGED" -eq 0 ] || did "The PGGB Bridge's files are in place." "  would put the PGGB Bridge's files in place"
    # With dnf (Fedora and its kind), snd-aloop comes in kernel-modules-extra, which a new system may not have
    if [ "$PKG" = dnf ] && [ -d "$mods_dir" ] && ! bridge_card && ! modinfo snd-aloop >/dev/null 2>&1; then
        say "The PGGB Bridge's loopback module is in kernel-modules-extra; installing it: sudo dnf install -y kernel-modules-extra-$(uname -r)"
        install_recorded dnf install -y "kernel-modules-extra-$(uname -r)" \
            || say "kernel-modules-extra-$(uname -r) could not be installed, so the PGGB Bridge has no card for now (after sudo dnf upgrade and a reboot, run this script again)."
    fi
    # the card now, with the files above (the udev mark first, so the sound servers never take it)
    if bridge_card; then
        return 0
    elif [ ! -d "$mods_dir" ]; then
        REBOOT_WHY="Linux was updated since this computer started (no modules for the running $(uname -r))"
    elif [ "$was_loaded" -eq 1 ]; then
        if run sudo modprobe -r snd-aloop 2>/dev/null; then
            run sudo modprobe snd-aloop || REBOOT_WHY="snd-aloop did not load again"
        else
            REBOOT_WHY="snd-aloop is loaded and in use, so its new card comes at the next start"
        fi
    else
        if run sudo modprobe snd-aloop; then
            record_add "module snd-aloop"   # loaded by this script: --remove may unload it
        else
            REBOOT_WHY="snd-aloop did not load (see: sudo modprobe snd-aloop)"
        fi
    fi
    if [ -z "$REBOOT_WHY" ] && [ "$DRY" -eq 0 ]; then
        for _ in $(seq 1 10); do bridge_card && break; sleep 0.5; done
        bridge_card || REBOOT_WHY="the card did not appear"
    fi
    return 0
}

# What the listener needs to know, after PGGB has started
bridge_report() {
    say ""
    say "The PGGB Bridge:"
    if bridge_card; then
        say "  the card: $(grep -E '^ *[0-9]+ \[PGGBBridge' "$R/proc/asound/cards" | tr -s ' ' | sed 's/^ //')"
    else
        say "  the card: not loaded yet${REBOOT_WHY:+; it comes with the reboot below}."
    fi
    if command -v aplay >/dev/null 2>&1; then
        if aplay -L 2>/dev/null | grep -x pggb_bridge >/dev/null; then
            say "  the device for players: pggb_bridge (\"PGGB Bridge\" in aplay -L)"
        else
            say "  the device for players: pggb_bridge, not listed by aplay -L yet${REBOOT_WHY:+ (after the reboot)}"
        fi
    fi
    say "  In your player, choose the device \"pggb_bridge\" (PGGB Bridge), or hw:CARD=PGGBBridge,DEV=0."
    say "  Not plughw:, default or dmix: they can change the audio before PGGB gets it."
    say "  In PGGB-Live, choose the input \"Device Input (PGGB Bridge)\", press Play, then start the player."
}

# The last word: a reboot, when the card waits for one, or when --window added you to the audio group (a desktop
# session's programs get a new group only after a reboot, as their user manager keeps the groups it started with). The
# system service needs none: it has the group at every start.
reboot_note() {
    local why=() added="you were added"
    [ "$DRY" -eq 0 ] || added="you would be added"
    [ -z "$REBOOT_WHY" ] || why+=("the PGGB Bridge's card: $REBOOT_WHY")
    if [ "$GROUP_ADDED" -eq 1 ]; then
        why+=("$added to the audio group, which a PGGB started from your desktop gets only after a reboot")
    fi
    [ "${#why[@]}" -gt 0 ] || return 0
    say ""
    if [ "$DRY" -eq 1 ]; then
        say "  would ask you to reboot:"
    elif [ "$BRIDGE" -eq 1 ]; then
        say "Reboot now; after it the PGGB Bridge (and any DAC) are ready."
    else
        say "Reboot now; after it PGGB can open any DAC."
    fi
    printf '  (%s)\n' "${why[@]}"
}

# The PGGB Bridge's files: those the record lists ($1 = rec), or with no record every file with the mark ($1 = all)
BRIDGE_GONE=0
remove_bridge() {
    local f gone=0 tmp
    for f in "$BR_MODPROBE" "$BR_LOAD" "$BR_ALIAS" "$BR_UDEV"; do
        if [ -f "$f" ] && grep -qF "$BRIDGE_MARK" "$f" && { [ "$1" = all ] || rec_has "file $f"; }; then
            run sudo rm -f "$f"
            gone=1
        fi
    done
    if [ -f "$BR_ASOUND" ] && grep -qxF "$BRIDGE_MARK" "$BR_ASOUND" && { [ "$1" = all ] || rec_has "block $BR_ASOUND"; }; then
        if [ "$DRY" -eq 1 ]; then
            say "  would take the PGGB Bridge's lines out of $BR_ASOUND (and remove the file if nothing else is left in it)"
        else
            tmp="$(mktemp)"
            asound_without_block > "$tmp" || true
            if grep -q '[^[:space:]]' "$tmp"; then sudo install -m 644 "$tmp" "$BR_ASOUND"; else sudo rm -f "$BR_ASOUND"; fi
            rm -f "$tmp"
        fi
        gone=1
    fi
    [ "$gone" -eq 1 ] || return 0
    run sudo udevadm control --reload 2>/dev/null || true
    BRIDGE_GONE=1
    did "Removed the PGGB Bridge's files." "  would remove the PGGB Bridge's files"
}

# The loopback module: unloaded only when this script loaded it (the record says so), its files are gone, nothing else
# uses snd-aloop, and no player holds the card; otherwise the PGGB Bridge's card goes at the next start
unload_aloop() {
    [ "$BRIDGE_GONE" -eq 1 ] || return 0
    if ! aloop_loaded && [ "$DRY" -eq 0 ]; then return 0; fi
    if rec_has "module snd-aloop" && ! other_aloop && run sudo modprobe -r snd-aloop 2>/dev/null; then
        did "Unloaded the loopback module, and with it the PGGB Bridge's card." \
            "  would unload the loopback module, and with it the PGGB Bridge's card (unless a player holds the card)"
    else
        did "The PGGB Bridge's card goes at the next start." "  the PGGB Bridge's card would go at the next start"
    fi
}

# ---------------------------------------------------------------- SELinux and firewalld (Fedora and its kind), ufw
# Where SELinux enforces, a system service may not start programs from a home folder (their label: user_home_t). A rule
# in this computer's SELinux policy labels ~/pggb/bin as system programs (bin_t), and restorecon applies it after every
# unpack. A rule that was there before is kept and not recorded; one the script adds is recorded, and --remove deletes it.
selinux_enforcing() { command -v getenforce >/dev/null 2>&1 && [ "$(getenforce 2>/dev/null)" = Enforcing ]; }

setup_selinux() {
    local re="$APP_DIR/bin(/.*)?"
    selinux_enforcing || return 0
    if ! command -v semanage >/dev/null 2>&1 && [ "$PKG" = dnf ]; then
        say "SELinux is enforcing, and its tool semanage is missing; installing it: sudo dnf install -y policycoreutils-python-utils"
        install_recorded dnf install -y policycoreutils-python-utils || true
    fi
    if [ "$DRY" -eq 0 ] && ! command -v semanage >/dev/null 2>&1; then
        say "SELinux keeps the service from starting PGGB, and semanage is missing: install policycoreutils-python-utils, then run this script again."
        return 0
    fi
    # grep reads the whole list (no -q), as under pipefail an early exit would fail the pipe
    if [ "$DRY" -eq 1 ] || ! sudo semanage fcontext -l -C | awk '{ print $1 }' | grep -xF -- "$re" >/dev/null; then
        did "SELinux: adding the rule that lets the service start PGGB ($APP_DIR/bin as system programs, bin_t)..." \
            "  would add the SELinux rule that lets the service start PGGB ($APP_DIR/bin as system programs, bin_t)"
        if run sudo semanage fcontext -a -t bin_t "$re"; then
            record_add "selinux_fcontext bin_t $re"
        else
            say "SELinux: the rule could not be added (see: sudo semanage fcontext -l -C)."
        fi
    fi
    run sudo restorecon -R "$APP_DIR" || say "SELinux: restorecon could not label $APP_DIR (see: ls -Z $APP_DIR/bin)."
}

remove_recorded_selinux() {
    local t re
    while read -r t re; do
        [ -n "$re" ] || continue
        if command -v semanage >/dev/null 2>&1 && run sudo semanage fcontext -d "$re" 2>/dev/null; then
            did "SELinux: removed the rule for $APP_DIR/bin ($t) that this script added." \
                "  would remove the SELinux rule for $APP_DIR/bin ($t) that this script added"
        else
            say "SELinux: the rule $re is gone already, or semanage is missing (see: sudo semanage fcontext -l -C)."
        fi
    done < <(rec_values selinux_fcontext)
    return 0
}

# When firewalld runs, no other computer reaches the web Remote (TCP port 8180) until the port is open. It is opened in
# the zone of the network the default route leads to (else the default zone), now and for every start, unless that zone
# lets it in already. The port is added to the running and the saved configuration, with no reload: a reload would drop
# what other software added to the running one. Recorded; --remove closes it again.
FW_PORT=8180/tcp
firewalld_on() { command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; }

fw_zone() {
    local dev="" z=""
    if command -v ip >/dev/null 2>&1; then
        dev="$(ip route show default 2>/dev/null | awk '{ for (i = 1; i < NF; i++) if ($i == "dev" && !f) { print $(i + 1); f = 1 } }')" || dev=""
    fi
    if [ -n "$dev" ]; then z="$(sudo firewall-cmd --get-zone-of-interface="$dev" 2>/dev/null)" || z=""; fi
    if [ -z "$z" ]; then z="$(sudo firewall-cmd --get-default-zone 2>/dev/null)" || z=""; fi
    printf '%s\n' "$z"
}

# Does this zone's saved configuration let TCP port 8180 in already (its target ACCEPT, or the port in a port or range)?
fw_port_open() {
    [ "$(sudo firewall-cmd --permanent --zone="$1" --get-target 2>/dev/null)" != ACCEPT ] || return 0
    sudo firewall-cmd --permanent --zone="$1" --list-ports 2>/dev/null | tr ' ' '\n' \
        | awk -F/ '$2 == "tcp" { n = split($1, r, "-"); if (r[1] + 0 <= 8180 && 8180 <= r[n] + 0) f = 1 } END { exit !f }'
}

setup_firewalld() {
    local z
    firewalld_on || return 0
    if [ "$DRY" -eq 1 ]; then
        say "  would open TCP port 8180 for the web Remote in firewalld (unless its zone lets the port in already), and record it"
        return 0
    fi
    z="$(fw_zone)"
    if [ -z "$z" ]; then
        say "firewalld runs, and its zone could not be read: open TCP port 8180 for the web Remote yourself."
    elif fw_port_open "$z"; then
        say "firewalld: TCP port 8180 is open already (zone $z), for the web Remote."
    else
        sudo firewall-cmd --quiet --zone="$z" --add-port="$FW_PORT" 2>/dev/null || true
        if sudo firewall-cmd --quiet --permanent --zone="$z" --add-port="$FW_PORT"; then
            record_add "firewalld_port $z $FW_PORT"
            say "firewalld: opened TCP port 8180 (zone $z), so that a phone or another computer reaches the web Remote."
        else
            say "firewalld: TCP port 8180 could not be opened (zone $z); open it for the web Remote yourself."
        fi
    fi
}

remove_recorded_firewalld() {
    local z p
    while read -r z p; do
        [ -n "$p" ] || continue
        if ! firewalld_on; then
            say "firewalld is not running: close TCP port 8180 yourself (sudo firewall-cmd --permanent --zone=$z --remove-port=$p)."
            continue
        fi
        run sudo firewall-cmd --quiet --zone="$z" --remove-port="$p" 2>/dev/null || true
        run sudo firewall-cmd --quiet --permanent --zone="$z" --remove-port="$p" 2>/dev/null || true
        did "firewalld: closed TCP port 8180 (zone $z), which this script had opened." \
            "  would close TCP port 8180 in firewalld (zone $z), which this script had opened"
    done < <(rec_values firewalld_port)
    return 0
}

# When ufw is active (its own status says "Status: active"; installed alone is not enough), no other computer reaches the
# web Remote either. The same port is allowed in ufw, from any address as in firewalld's zone, unless ufw lets it in
# already (incoming allowed by default, or a rule that lets TCP 8180 in from anywhere). Recorded only when this script
# added the rule, so --remove deletes its own rule and leaves one you made; a second run or an update adds no second one.
ufw_cmd() {   # ufw's path: Debian and Ubuntu keep it in /usr/sbin, which a normal user's PATH may lack
    local p
    for p in "$(command -v ufw 2>/dev/null || true)" /usr/sbin/ufw /sbin/ufw /usr/bin/ufw; do
        if [ -n "$p" ] && [ -x "$p" ]; then printf '%s\n' "$p"; return 0; fi
    done
    return 1
}

# Active, as ufw's own status says. A dry run uses no sudo, so it reads the setting that status reports (ENABLED=yes).
ufw_on() {
    local u s
    u="$(ufw_cmd)" || return 1
    if [ "$DRY" -eq 1 ]; then grep -qx 'ENABLED=yes' "$R/etc/ufw/ufw.conf" 2>/dev/null; return; fi
    s="$(sudo env LC_ALL=C "$u" status 2>/dev/null)" || return 1
    [ "${s%%$'\n'*}" = "Status: active" ]
}

# Does ufw let TCP port 8180 in from anywhere already (incoming allowed by default, or an IPv4 rule from Anywhere whose
# port, list or range holds 8180 for tcp or for both)? A rule for some addresses only (your home network) does not count.
ufw_port_open() {
    local s
    s="$(sudo env LC_ALL=C "$1" status verbose 2>/dev/null)" || return 1
    printf '%s\n' "$s" | awk '
        /^Default:/ { if ($0 ~ /allow \(incoming\)/) f = 1; next }
        match($0, / ALLOW( IN)? +/) {
            split(substr($0, RSTART + RLENGTH), a, " ")
            if (a[1] != "Anywhere" || a[2] == "(v6)") next
            if ($1 == "Anywhere") { f = 1; next }
            n = split($1, ps, "/"); if (n > 1 && ps[2] != "tcp") next
            m = split(ps[1], l, ",")
            for (i = 1; i <= m; i++) { k = split(l[i], r, ":"); if (r[1] ~ /^[0-9]+$/ && r[1] + 0 <= 8180 && 8180 <= r[k] + 0) f = 1 }
        }
        END { exit !f }'
}

setup_ufw() {
    local u
    ufw_on || return 0
    if [ "$DRY" -eq 1 ]; then
        say "  would open TCP port 8180 for the web Remote in ufw (unless its rules let the port in already), and record it"
        return 0
    fi
    u="$(ufw_cmd)"
    if ufw_port_open "$u"; then
        say "ufw: TCP port 8180 is open already, for the web Remote."
    elif sudo "$u" allow "$FW_PORT" comment 'PGGB web Remote' >/dev/null 2>&1; then
        record_add "ufw_port $FW_PORT"
        say "ufw: opened TCP port 8180, so that a phone or another computer reaches the web Remote."
    else
        say "ufw: TCP port 8180 could not be opened; open it for the web Remote yourself."
    fi
}

remove_recorded_ufw() {
    local p u
    while read -r p; do
        [ -n "$p" ] || continue
        if ! u="$(ufw_cmd)"; then
            say "ufw is not installed: no rule to close for TCP port 8180."
            continue
        fi
        if [ "$DRY" -eq 1 ]; then
            say "  would run: sudo $u --force delete allow $p"
        else
            sudo "$u" --force delete allow "$p" >/dev/null 2>&1 || true
        fi
        did "ufw: closed TCP port 8180, which this script had opened." \
            "  would close TCP port 8180 in ufw, which this script had opened"
    done < <(rec_values ufw_port)
    return 0
}

# ---------------------------------------------------------------- PGGB's folders
# PGGB's own folder or an older copy, only one that holds bin/pggb-launch. Anything in it that the kit does not put there
# (the kit has bin/ and pggb.service, and PGGB adds logs/) is named first, and the folder goes only on a yes.
remove_tree() {
    local d=$1 extra="" f
    [ -e "$d" ] || return 0
    if [ -L "$d" ] || [ ! -x "$d/bin/pggb-launch" ]; then
        did "Left $d as it is: it does not look like PGGB's folder (no bin/pggb-launch)." \
            "  would leave $d as it is: it does not look like PGGB's folder (no bin/pggb-launch)"
        return 0
    fi
    for f in "$d"/* "$d"/.[!.]* "$d"/..?*; do   # each name in it, hidden ones too
        [ -e "$f" ] || [ -L "$f" ] || continue
        case "${f##*/}" in bin|logs|pggb.service) ;; *) extra="$extra${f##*/} " ;; esac
    done
    if [ -n "$extra" ] && ! ask "$d also holds what the kit did not put there: $extra. Delete it all?"; then
        say "Left $d as it is."
        return 0
    fi
    run rm -rf --one-file-system -- "$d"
    did "Removed $d." "  would remove $d"
}

old_copies() {   # the older copies of ~/pggb that an install moved aside
    local d
    for d in "$APP_DIR".old-*; do
        if [ -d "$d" ] && [ ! -L "$d" ] && [ -x "$d/bin/pggb-launch" ]; then printf '%s\n' "$d"; fi
    done
    return 0
}

# PGGB's data, which only --purge deletes: each item that exists, one per line. ~/PGGB loses only the parts PGGB makes
# (tmp, temp, cache and its pggb_*.log files), so that anything else you keep there stays.
DATA_KNOWN="$HOME/.config/pggb|settings and licence
$HOME/.local/share/pggb|the Library's database and playlists, calibration, the EQ store, PGGB's own logs
$HOME/.cache/pggb|waveform pictures
$WORK_DIR/tmp|temporary files
$WORK_DIR/temp|temporary files
$WORK_DIR/cache|cache"
data_items() {
    local p f
    while IFS='|' read -r p _; do
        if [ -e "$p" ] && [ ! -L "$p" ]; then printf '%s\n' "$p"; fi
    done <<< "$DATA_KNOWN"
    for f in "$WORK_DIR"/pggb_*.log; do
        if [ -f "$f" ] && [ ! -L "$f" ]; then printf '%s\n' "$f"; fi
    done
    return 0
}
data_links() {   # a data folder that is a link (to a folder of yours, perhaps): never followed, never deleted
    local p
    while IFS='|' read -r p _; do
        if [ -L "$p" ]; then printf '%s\n' "$p"; fi
    done <<< "$DATA_KNOWN"
    return 0
}

data_kept_note() {
    say ""
    did "Kept: PGGB's data, as it was --" "PGGB's data would be kept, as it is --"
    say "  ~/.local/share/pggb  the Library's database and playlists, calibration, the EQ store"
    say "  ~/.config/pggb       settings and licence"
    say "  ~/PGGB               temporary files, cache, diagnostic logs"
    say "  ~/.cache/pggb        waveform pictures"
    say "A new install finds them. To delete them too: $0 --purge"
}

# --purge's question, before anything is changed: each item with its size, and the word yes typed in full
confirm_purge() {
    local items=$1 links=$2 p what a=""
    if [ -z "$items" ]; then say "PGGB's data: none found."; return 0; fi
    say "--purge also deletes PGGB's data. This cannot be undone:"
    while IFS= read -r p; do
        what="$(printf '%s\n' "$DATA_KNOWN" | awk -F'|' -v p="$p" '$1 == p { print $2 }')"
        say "  $(size_of "$p")	$p (${what:-a diagnostic log})"
    done <<< "$items"
    if [ -n "$links" ]; then
        did "Left as they are (links, perhaps to folders of yours): $(printf '%s' "$links" | tr '\n' ' ')" \
            "  would leave as they are (links, perhaps to folders of yours): $(printf '%s' "$links" | tr '\n' ' ')"
    fi
    say "The licence's activation on this computer goes with ~/.config/pggb: keep your email and activation code to"
    say "activate again (Register, on the Remote's License and About page, shows the code)."
    say "Your music, an output folder you chose, and anything not listed above are never touched."
    if [ "$DRY" -eq 1 ]; then say "  would ask you to type yes"; return 0; fi
    printf 'Type yes to remove PGGB and delete these: '
    read -r a <&3 || a=""
    [ "$a" = yes ]
}

delete_data() {
    local items=$1 p kept="" f
    [ -n "$items" ] || return 0
    while IFS= read -r p; do
        if run rm -rf --one-file-system -- "$p"; then did "Deleted $p." "  would delete $p"; else say "Could not delete all of $p (see above)."; fi
    done <<< "$items"
    if [ -d "$WORK_DIR" ] && [ ! -L "$WORK_DIR" ]; then
        for f in "$WORK_DIR"/* "$WORK_DIR"/.[!.]* "$WORK_DIR"/..?*; do   # each name left in it, hidden ones too
            if [ -e "$f" ] || [ -L "$f" ]; then kept="$kept${f##*/} "; fi
        done
        if [ -z "$kept" ] || [ "$DRY" -eq 1 ]; then
            run rmdir "$WORK_DIR" 2>/dev/null || true
        else
            say "Left $WORK_DIR with what PGGB did not make there: $kept"
        fi
    fi
    return 0
}

# ---------------------------------------------------------------- remove
# Questions for what an older script may have done, where no record says who did it
older_questions() {
    local d
    while IFS= read -r d; do
        [ -n "$d" ] || continue
        rec_has "old $d" && continue
        if ask "Remove $d ($(size_of "$d")), an older copy of PGGB that an install kept?"; then remove_tree "$d"; fi
    done < <(old_copies)
    if linger_on && ask "Your user lingers (its user services start at boot), which an older install turned on for PGGB. Turn it off? Keep it if other services of yours need it."; then
        run sudo loginctl disable-linger "$ME"
        did "Linger is off." "  would turn linger off"
    fi
    if in_audio_group && ! rec_has "group_added audio" && ask "Take $ME out of the audio group? An older install may have added you; keep it if other programs need it."; then
        run sudo gpasswd -d "$ME" audio
    fi
    if [ -n "$PKG" ] && pkg_present alsa-utils && ! rec_has "package alsa-utils" && ask "Remove alsa-utils (ALSA's tools)? An older install may have installed it; it may also have been here before PGGB."; then
        remove_with_deps alsa-utils
    fi
    return 0
}

remove_recorded_packages() {
    local all=() here=() go=() p
    while IFS= read -r p; do
        case "$p" in ""|*[!A-Za-z0-9@._+:-]*) continue ;; esac   # a package name, and nothing else
        all+=("$p")
    done < <(rec_values package)
    [ "${#all[@]}" -gt 0 ] || return 0
    for p in "${all[@]}"; do
        if pkg_present "$p"; then here+=("$p"); fi
    done
    if [ "${#here[@]}" -eq 0 ]; then say "The packages this script installed are already gone."; return 0; fi
    if [ "$DRY" -eq 1 ]; then
        say "  would remove the packages this script installed that nothing else needs, of: ${here[*]}"
        return 0
    fi
    while IFS= read -r p; do
        if [ -n "$p" ]; then go+=("$p"); fi
    done < <(removable_of "${here[@]}")
    if [ "${#go[@]}" -gt 0 ]; then
        pkg_remove "${go[@]}"
        say "Removed the packages this script installed: ${go[*]}"
    fi
    for p in "${here[@]}"; do
        if ! printf '%s\n' ${go[@]+"${go[@]}"} | grep -qxF -- "$p"; then say "Kept $p: other software on this computer needs it."; fi
    done
    return 0
}

remove_recorded_groups() {
    if rec_has "group_added audio" && in_audio_group; then
        run sudo gpasswd -d "$ME" audio
        did "Took $ME out of the audio group, which this script had added." \
            "  would take $ME out of the audio group, which this script had added"
    fi
    if rec_has "group_made audio" && getent group audio >/dev/null; then
        if group_unused audio; then
            run sudo groupdel audio
            did "Removed the audio group, which this script had made." "  would remove the audio group, which this script had made"
        else
            did "Kept the audio group this script made: someone is in it now." \
                "  would keep the audio group this script made: someone is in it now"
        fi
    fi
    return 0
}

do_remove() {
    local norec=0 traces=0 ruser items="" links="" hand d
    record_read
    [ -f "$RECORD" ] || norec=1
    ruser="$(rec_values user | head -n 1)"
    if [ "$norec" -eq 0 ] && [ -n "$ruser" ] && [ "$ruser" != "$ME" ]; then
        fail "PGGB here was installed for $ruser; run --remove as $ruser."
    fi
    if rec_has "older_install 1"; then OLDER=1; fi
    if [ "$norec" -eq 0 ] || user_unit_present || unit_is_ours || bridge_files_present || [ -e "$APP_DIR" ] || [ -n "$(old_copies)" ]; then
        traces=1
    fi

    # every question that can stop the run comes before the first change
    if [ "$PURGE" -eq 1 ]; then
        items="$(data_items)"
        links="$(data_links)"
        if ! confirm_purge "$items" "$links"; then say "Nothing was removed or deleted."; exit 1; fi
    fi
    hand="$(hand_pids | tr '\n' ' ')"
    hand="${hand% }"
    if [ -n "$hand" ]; then
        say "PGGB is running from its folder, started outside the service:"
        # shellcheck disable=SC2086  # the numbers, one argument each
        show_pids $hand
        if ! ask "Stop it now?"; then say "Nothing was removed. Close that PGGB, then run this again."; exit 1; fi
    fi

    if [ "$traces" -eq 0 ]; then
        say "PGGB is not installed here (no install record, no service, no ~/pggb)."
    else
        sudo_once "removing PGGB's service, files and packages"
        if [ "$norec" -eq 1 ]; then
            say "There is no install record here: PGGB was installed by an older script. This removes what older scripts"
            say "installed, and asks before each item."
            if user_unit_present && ask "Remove PGGB's user service (~/.config/systemd/user/pggb.service)?"; then remove_user_unit; fi
            if unit_is_ours && ask "Remove PGGB's system service ($SYSTEM_UNIT)?"; then remove_system_unit; fi
        else
            if user_unit_present && ask "Remove an older script's PGGB user service (~/.config/systemd/user/pggb.service)?"; then remove_user_unit; fi
            if unit_is_ours; then
                if rec_has "unit $SYSTEM_UNIT"; then
                    remove_system_unit
                elif ask "Remove PGGB's system service ($SYSTEM_UNIT), which an older script wrote?"; then
                    remove_system_unit
                fi
            fi
        fi
        if [ -n "$hand" ]; then
            # shellcheck disable=SC2086
            stop_hand_pggbs $hand
        fi
        if [ "$norec" -eq 1 ]; then
            if bridge_files_present && ask "Remove the PGGB Bridge's files (its loopback card goes at the next start)?"; then remove_bridge all; fi
            if [ -e "$APP_DIR" ] && ask "Remove $APP_DIR ($(size_of "$APP_DIR")), PGGB itself?"; then remove_tree "$APP_DIR"; fi
            older_questions
        else
            remove_bridge rec
            unload_aloop
            if rec_has "kit $APP_DIR"; then remove_tree "$APP_DIR"; fi
            while IFS= read -r d; do
                case "$d" in "$APP_DIR".old-*) remove_tree "$d" ;; esac
            done < <(rec_values old)
            remove_recorded_selinux     # before the packages: semanage may be one of them
            remove_recorded_firewalld
            remove_recorded_ufw
            remove_recorded_packages
            remove_recorded_groups
            if [ "$OLDER" -eq 1 ]; then older_questions; fi
            run sudo rm -f "$RECORD"
            while IFS= read -r d; do   # folders the script made, deepest first; only when empty
                case "$d" in "$R"/etc/*|"$REC_DIR") run sudo rmdir "$d" 2>/dev/null || true ;; esac
            done < <(rec_values made_dir | awk '{ print length($0) " " $0 }' | sort -rn | cut -d' ' -f2-)
            did "Removed the install record." "  would remove the install record"
        fi
    fi

    if [ "$PURGE" -eq 1 ]; then delete_data "$items"; else data_kept_note; fi
    [ "$DRY" -eq 0 ] || say "Dry run: nothing was changed."
    return 0
}

OLDER=0   # 1: PGGB was installed by an older script, which kept no record

if [ "$REMOVE" -eq 1 ]; then
    [ -z "$KIT" ] || fail "--remove and --purge take no kit file."
    if [ -n "$DIRECT" ] || [ "$WINDOW" -ne 0 ] || [ "$BRIDGE" -ne 1 ]; then
        fail "--remove and --purge take no other option (except --dry-run)."
    fi
    do_remove
    exit 0
fi

# ---------------------------------------------------------------- checks
[ -n "$KIT" ] || { say "Give the kit file (pggb-linux-<version>.tar.gz)."; usage 2; }
[ -f "$KIT" ] || fail "no such file: $KIT"
if [ "$WINDOW" -eq 1 ] && [ -n "$DIRECT" ]; then
    fail "--window starts no service, and Direct Ethernet is the service's permission; give one of them."
fi
[ "$BOOT" -eq 0 ] || say "Note: --boot is no longer needed: PGGB's service always starts at boot."
if [ -f "$SYSTEM_UNIT" ] && ! unit_is_ours; then
    fail "$SYSTEM_UNIT was not written by this script; it is left as it is. Move it away, then run this script again."
fi
if [ -z "$DIRECT" ]; then   # an update keeps Direct Ethernet as it was
    if direct_was_on; then DIRECT=1; else DIRECT=0; fi
fi
record_read
ruser="$(rec_values user | head -n 1)"
if [ -n "$ruser" ] && [ "$ruser" != "$ME" ]; then
    fail "PGGB here is installed for $ruser (its service runs as $ruser). To install it for $ME instead, run --remove as $ruser first."
fi
if [ ! -f "$RECORD" ]; then
    if [ -e "$APP_DIR" ] || user_unit_present || unit_is_ours || bridge_files_present || [ -n "$(old_copies)" ]; then OLDER=1; fi
fi

arch="$(uname -m)"
[ "$arch" = "x86_64" ] || fail "PGGB for Linux needs a 64-bit x86 computer; this one is $arch."

glibc="$(getconf GNU_LIBC_VERSION 2>/dev/null | awk '{print $2}')"
[ -n "$glibc" ] || fail "could not read the glibc version (getconf GNU_LIBC_VERSION)."
gmaj="${glibc%%.*}"
gmin="${glibc#*.}"
gmin="${gmin%%.*}"
if [ "$gmaj" -lt 2 ] || { [ "$gmaj" -eq 2 ] && [ "$gmin" -lt 36 ]; }; then
    fail "PGGB for Linux needs glibc 2.36 or newer; this system has $glibc."
fi
command -v sudo >/dev/null 2>&1 || fail "this script needs sudo, which this system does not have."
[ "$WINDOW" -eq 1 ] || need_system_systemd

# tar and gzip first (installed when missing); then the kit's list, read whole into a file (no pipe, so no SIGPIPE
# can refuse a good kit), with tar's own error shown when it cannot read the kit
setup_kit_tools
if [ "$DRY" -eq 1 ] && [ -n "$(kit_tools_missing)" ]; then
    say "  would check that $KIT is a PGGB for Linux kit, once $(kit_tools_missing) is there"
else
    kit_list="$(mktemp)"
    if ! tar_err="$(tar -tzf "$KIT" 2>&1 >"$kit_list")"; then
        rm -f "$kit_list"
        fail "$KIT could not be read as a PGGB for Linux kit. tar says: ${tar_err:-nothing, but it did not finish}"
    fi
    if ! grep -qx 'pggb/bin/pggb-launch' "$kit_list"; then
        rm -f "$kit_list"
        fail "$KIT is not a PGGB for Linux kit (it has no pggb/bin/pggb-launch)."
    fi
    rm -f "$kit_list"
fi
KIT_VER="$(basename "$KIT" | sed -n 's/^pggb-linux-\([0-9][0-9.]*[0-9]\)\.tar\.gz$/\1/p')"

# ---------------------------------------------------------------- install
sudo_once "PGGB's service, its install record, ALSA's tools if they are missing, and the PGGB Bridge"
if [ "$OLDER" -eq 1 ] && [ ! -f "$RECORD" ]; then
    did "PGGB was installed here by an older script, which kept no record. From now on this script keeps one." \
        "PGGB was installed here by an older script, which kept no record. An install would start one."
fi
record_start
while IFS= read -r p; do   # tar or gzip, installed above for the kit
    if [ -n "$p" ]; then record_add "package $p"; fi
done <<< "$KIT_TOOLS_ADDED"

hand="$(hand_pids | tr '\n' ' ')"
if [ -n "$hand" ]; then
    say "Note: a PGGB started by hand is running (process ${hand% }). Close it: two PGGBs on one computer get in each"
    say "other's way (the DAC, the endpoint, the Library)."
fi
stop_services
remove_user_unit
if linger_on && [ "$OLDER" -eq 1 ]; then
    say "Note: your user still lingers (loginctl enable-linger), which an older install turned on for PGGB's user service."
    did "PGGB no longer needs it. If nothing else of yours does: sudo loginctl disable-linger $ME" \
        "After this install PGGB would no longer need it. If nothing else of yours does: sudo loginctl disable-linger $ME"
fi
if [ "$WINDOW" -eq 1 ] && unit_is_ours; then   # one PGGB at a time: the desktop's, not the service's
    disable_system_unit
fi

if [ -e "$APP_DIR" ]; then
    old="$APP_DIR.old-$(date +%Y%m%d-%H%M%S)"
    pggb_folder=0
    if [ -x "$APP_DIR/bin/pggb-launch" ]; then pggb_folder=1; fi
    run mv "$APP_DIR" "$old"
    if [ "$pggb_folder" -eq 1 ]; then record_add "old $old"; fi
    did "Moved the previous $APP_DIR to $old (--remove deletes it; you may delete it yourself when you no longer need it)." \
        "  would move the previous $APP_DIR to $old (--remove deletes it; you may delete it yourself when you no longer need it)"
fi

say "Unpacking $KIT into $HOME..."
run tar -xzf "$KIT" -C "$HOME"
record_add "kit $APP_DIR"
[ "$DRY" -eq 1 ] || [ -x "$APP_DIR/bin/pggb-launch" ] || fail "the kit unpacked, but $APP_DIR/bin/pggb-launch is missing."
did "PGGB is in $APP_DIR." "PGGB would be in $APP_DIR."

# ALSA's tools, the audio group and the PGGB Bridge, before PGGB starts so that it finds them
setup_alsa
setup_audio_group
if [ "$BRIDGE" -eq 1 ]; then
    setup_bridge
fi
bridge_record
setup_firewalld
setup_ufw

if [ "$WINDOW" -eq 1 ]; then
    [ "$BRIDGE" -eq 0 ] || bridge_report
    say ""
    say "Start PGGB from a terminal in your desktop session:  $APP_DIR/bin/pggb-launch --window"
    say "Its output goes to $OUT_LOG."
    say "Remove:   $0 --remove   (PGGB's data stays; --purge deletes it too)"
    reboot_note
    [ "$DRY" -eq 0 ] || say "Dry run: nothing was changed."
    exit 0
fi

if [ "$DIRECT" -eq 1 ]; then
    did "PGGB runs as a system service, with Direct Ethernet (one extra network permission)." \
        "PGGB would run as a system service, with Direct Ethernet (one extra network permission)."
else
    did "PGGB runs as a system service." "PGGB would run as a system service."
fi
setup_selinux
put_root_file "$SYSTEM_UNIT" "$(unit_text)"
record_add "unit $SYSTEM_UNIT"
run sudo systemctl daemon-reload
run sudo systemctl enable --now pggb
if [ "$DRY" -eq 0 ]; then
    if [ "$DIRECT" -eq 1 ] && kit_has_direct; then
        direct_check
    elif [ "$DIRECT" -eq 1 ]; then   # the permission stays, so that an update to a kit with Direct Ethernet keeps it
        say "This kit${KIT_VER:+ ($KIT_VER)} has no Direct Ethernet (it needs PGGB for Linux 9.1.48 or newer); PGGB sends over UDP."
    fi
fi

# The web Remote: PGGB writes its addresses to its log a few seconds after it starts.
addrs=""
if [ "$DRY" -eq 0 ]; then
    for _ in $(seq 1 20); do
        if [ -f "$OUT_LOG" ] && grep -q ':8180/' "$OUT_LOG"; then
            addrs="$(grep -o 'http://[^ ]*:8180/[^ ]*' "$OUT_LOG" | sort -u)"
            break
        fi
        sleep 1
    done
fi

[ "$BRIDGE" -eq 0 ] || bridge_report
say ""
if [ -n "$addrs" ]; then
    say "Open the web Remote in a browser on the same network, at the address for the adapter you use:"
    printf '%s\n' "$addrs" | sed 's/^/  /'
else
    say "Open the web Remote at http://<this computer's address>:8180/ in a browser on the same network."
    say "PGGB writes its addresses to its log a few seconds after it starts:  tail $OUT_LOG"
fi
firewalld_on || ufw_on || say "If a firewall runs, allow TCP port 8180 from the local network."
say "A new install starts a 30-day trial; activate on the Remote's License and About page."
say ""
did "PGGB runs as the system service pggb, as $ME, and starts at every boot." \
    "PGGB would run as the system service pggb, as $ME, and start at every boot."
say "Stop:     sudo systemctl stop pggb"
say "Start:    sudo systemctl start pggb"
say "Status:   systemctl status pggb"
say "Remove:   $0 --remove   (PGGB's data stays: settings, licence and the Library in ~/.config/pggb and"
say "          ~/.local/share/pggb; $0 --purge deletes them too)"
reboot_note
[ "$DRY" -eq 0 ] || say "Dry run: nothing was changed."
exit 0
