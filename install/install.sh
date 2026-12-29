#!/bin/bash
#
# Obsolescence / PiDP-11 installer
#
#   ./install.sh                 menu (normal interactive use)
#   ./install.sh --install       run the full install walk, no menu
#   ./install.sh --privileges    re-apply the simulator privileges only
#   ./install.sh --check         report the state of the installation, change nothing
#
#   DRY_RUN=1 ./install.sh --install    simulate everything, change NOTHING
#   PLAIN=1   ./install.sh              plain line-based output (also automatic
#                                       when the output is not a terminal)
#
# WHAT IT DOES
#   1. checks the machine (not root, /opt/pidp11, git checkout, network, disk),
#   2. installs the dependencies the PiDP-11 needs at run time and to build,
#   3. gives the simulator binary and the user the privileges the front panel
#      and network need (ownership, gpio group, file capabilities),
#   4. puts pdp11 and pdp11control in /usr/local/bin,
#   5. installs the simulator binary (precompiled, or compile from source),
#   6. downloads the operating systems (systems tarball, 2.11BSD+, RSX-11M+),
#   7. sets up autostart, the VT-52 desktop icons, wallpaper and Teletype font.
#
# UI: two-zone VT-100 layout, as in the PiDP-10 and IMP installers. The step's
# progress is painted at the top (checkmarks, notes, questions) and every
# command's output streams into a log zone at the bottom. PLAIN=1 gives the
# same information as plain lines for dumb terminals, serial consoles and
# non-interactive runs.
#
# Privileges, and why re-running matters:
#   The simulator needs file capabilities for a real-time panel thread and
#   PCAP network access (cap_sys_nice, cap_net_raw, cap_net_admin). Copying or
#   compiling a new pidp11br replaces the file and silently loses them. Hence:
#   re-run './install.sh --privileges' after every update (or run the installer
#   again).
#
# Exit codes: 0 ok, 1 stopped/error, 2 bad usage.

set -u

SELF_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
PIDP_DIR="/opt/pidp11"
BIN_DIR="$PIDP_DIR/bin"
BIN_REAL="$PIDP_DIR/src/11_monolith/BIN/pidp11br"

SUDO_OK=0
CLEANED=0
NO_FINISH_WAIT=0
PACKAGE_OK=0
ARCH=""

case "${DRY_RUN:-0}" in 1|yes|true|on) DRY=1 ;; *) DRY=0 ;; esac

# --- modes and usage ---------------------------------------------------------
MODE=menu
usage() {
    cat <<'EOF'
PiDP-11 installer

  ./install.sh                 interactive menu
  ./install.sh --install       full install walk
  ./install.sh --privileges    only re-apply the simulator file capabilities
  ./install.sh --check         report state, change nothing
  ./install.sh --help          this text

Environment:
  DRY_RUN=1   simulate; no apt, no chmod, no downloads, no writes
  PLAIN=1     plain output (automatic when stdout is not a terminal)
EOF
}
for arg in "$@"; do
    case "$arg" in
        --install|-i)    MODE=install ;;
        --privileges|-p) MODE=privileges ;;
        --check|-c)      MODE=check ;;
        --help|-h)       usage; exit 0 ;;
        *) printf 'unknown option: %s\n\n' "$arg" >&2; usage; exit 2 ;;
    esac
done

# --- colours (used sparingly) ------------------------------------------------
GREEN=$'\033[32m'
YELLOW=$'\033[33m'
RED=$'\033[31m'
BOLD=$'\033[1m'
DIM=$'\033[2m'
RESET=$'\033[0m'
if [ ! -t 1 ]; then
    GREEN=  YELLOW=  RED=  BOLD=  DIM=  RESET=
fi

# --- terminal geometry -------------------------------------------------------
ROWS=24
COLS=80
case "${PLAIN:-0}" in 1|yes|true) PLAIN=1 ;; *) PLAIN=0 ;; esac
[ -t 1 ] || PLAIN=1
if command -v tput >/dev/null 2>&1; then
    _r="$(tput lines 2>/dev/null)" || _r=""
    _c="$(tput cols  2>/dev/null)" || _c=""
    case "$_r" in ''|*[!0-9]*) ;; *) ROWS="$_r" ;; esac
    case "$_c" in ''|*[!0-9]*) ;; *) COLS="$_c" ;; esac
fi
[ "$ROWS" -lt 20 ] && PLAIN=1
[ "$COLS" -lt 64 ] && PLAIN=1

exec 3>&1                     # every UI byte goes to fd 3 (safe in $())

BOTTOM_H=8                        # wanted height of the log zone
_max_bottom=$((ROWS - 14))        # keep at least 14 rows for progress
[ "$BOTTOM_H" -gt "$_max_bottom" ] && BOTTOM_H="$_max_bottom"
[ "$BOTTOM_H" -lt 6 ] && PLAIN=1
SEP=$((ROWS - BOTTOM_H))          # separator row
LOG_TOP=$((SEP + 1))              # first row of the log zone

RULE="$(printf '%*s' 60 '' )"
RULE="${RULE// /-}"

# --- low level screen helpers ------------------------------------------------
at()       { printf '\033[%s;%sH' "$1" "$2" >&3; }
clr_line() { printf '\033[2K' >&3; }
ui_clear() { [ "$PLAIN" = 1 ] && return; printf '\033[r\033[2J\033[H' >&3; }
ui_region() { [ "$PLAIN" = 1 ] && return; printf '\033[%s;%sr' "$1" "$2" >&3; }
ui_out()   { printf '%s\n' "$*" >&3; }

clip_line() {  # $1 = text; cut painted rows to the terminal width (with '…')
    local s="$1" w=$((COLS - 1)) i=0 n ch out vis
    [ "$PLAIN" = 1 ] && { printf '%s' "$s"; return; }
    n=${#s}; [ "$n" -le "$w" ] && { printf '%s' "$s"; return; }
    vis=0
    while [ "$i" -lt "$n" ]; do
        ch="${s:$i:1}"
        if [ "$ch" = $'\e' ]; then
            i=$((i+1))
            while [ "$i" -lt "$n" ]; do ch="${s:$i:1}"; i=$((i+1)); case "$ch" in [a-zA-Z]) break ;; esac; done
        else vis=$((vis+1)); i=$((i+1)); fi
    done
    [ "$vis" -le "$w" ] && { printf '%s' "$s"; return; }
    out=''; vis=0; i=0
    while [ "$i" -lt "$n" ] && [ "$vis" -lt $((w - 1)) ]; do
        ch="${s:$i:1}"
        if [ "$ch" = $'\e' ]; then
            out+="$ch"; i=$((i+1))
            while [ "$i" -lt "$n" ]; do ch="${s:$i:1}"; out+="$ch"; i=$((i+1)); case "$ch" in [a-zA-Z]) break ;; esac; done
            continue
        fi
        out+="$ch"; vis=$((vis+1)); i=$((i+1))
    done
    printf '%s%s…' "$out" "$RESET"
}

wrap_into() {  # $1 = text; fills CHUNKS=() with pieces no wider than the screen
    local s="$1" w=$((COLS - 1)) i=0 vis=0 ch out='' sgr='' esc n
    n=${#s}
    CHUNKS=()
    [ "$w" -lt 8 ] && w=8
    while [ "$i" -lt "$n" ]; do
        ch="${s:$i:1}"
        if [ "$ch" = $'\e' ]; then
            esc="$ch"; i=$((i+1))
            while [ "$i" -lt "$n" ]; do ch="${s:$i:1}"; esc+="$ch"; i=$((i+1)); case "$ch" in [a-zA-Z]) break ;; esac; done
            out+="$esc"; sgr="$esc"; continue
        fi
        if [ "$vis" -ge "$w" ]; then CHUNKS+=("$out$RESET"); out="$sgr"; vis=0; fi
        out+="$ch"; vis=$((vis+1)); i=$((i+1))
    done
    CHUNKS+=("$out")
}

cleanup() {
    [ "$CLEANED" = 1 ] && return 0
    CLEANED=1
    [ -n "${STREAM_TMP:-}" ] && rm -f "$STREAM_TMP"
    if [ "$PLAIN" = 0 ]; then printf '\033[r\033[?7h%s\n' "$RESET" >&3; fi
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT TERM
[ "$PLAIN" = 0 ] && printf '\033[?7l' >&3      # no autowrap while painting

# --- bottom log zone ---------------------------------------------------------
BUF=()
emit() {  # $1 = line (may contain colour; long lines wrap, never mangle)
    if [ "$PLAIN" = 1 ]; then
        printf '%s\n' "$1" >&3
    else
        if [ "${#1}" -le $((COLS - 2)) ]; then
            BUF+=("$1")
        else
            wrap_into "$1"
            BUF+=("${CHUNKS[@]}")
        fi
        while [ "${#BUF[@]}" -gt "$BOTTOM_H" ]; do BUF=("${BUF[@]:1}"); done
        redraw_log
    fi
}

redraw_log() {
    [ "$PLAIN" = 1 ] && return
    local n=${#BUF[@]} r idx
    for ((r = LOG_TOP; r <= ROWS; r++)); do
        at "$r" 1; clr_line
        idx=$(( r - (ROWS - n + 1) ))
        if [ "$n" -gt 0 ] && [ "$idx" -ge 0 ] && [ "$idx" -lt "$n" ]; then
            printf '%s' "${BUF[$idx]}" >&3
        fi
    done
    at "$ROWS" 1
}

# --- step screens ------------------------------------------------------------
NEXT_ITEM=0
STEP_CUR=0
STEP_TOT=0
STEP_TITLE=""
declare -A STEP_AT=()             # row -> rendered line (for repaint)

paint_header() {
    at 1 1; printf '%s%s%s' "$DIM" "$RULE" "$RESET" >&3
    at 2 1; printf '%sStep %s of %s — %s%s' "$BOLD" "$STEP_CUR" "$STEP_TOT" "$STEP_TITLE" "$RESET" >&3
    at 3 1; printf '%s%s%s' "$DIM" "$RULE" "$RESET" >&3
    at "$SEP" 1; printf '%s%s%s' "$DIM" "$RULE" "$RESET" >&3
}

step_begin() {  # $1 = current step, $2 = total, $3 = title
    STEP_CUR=$1; STEP_TOT=$2; STEP_TITLE=$3
    STEP_AT=()
    NEXT_ITEM=5
    ui_clear
    if [ "$PLAIN" = 1 ]; then
        printf '\n%s\nStep %s of %s — %s\n%s\n\n' "$RULE" "$1" "$2" "$3" "$RULE" >&3
    else
        paint_header
        ui_region "$LOG_TOP" "$ROWS"
        BUF=()
        at "$ROWS" 1
    fi
}

paint_line() {  # $1 = row, $2 = full line text (clipped to the screen width)
    local t
    if [ "$1" -ge "$SEP" ]; then emit "$2"; return; fi
    t="$(clip_line "$2")"
    at "$1" 1; clr_line; printf '%s' "$t" >&3
    STEP_AT[$1]="$t"
}

step_item() {  # $1 = text; green checkmark (or red cross with a 2nd arg 'bad')
    local mark="${GREEN}✓${RESET}" row=$NEXT_ITEM
    [ "${2:-ok}" = bad ] && mark="${RED}✗${RESET}"
    if [ "$PLAIN" = 1 ]; then
        printf '  %s %s\n' "$mark" "$1" >&3
    else
        paint_line "$row" "  $mark $1"
    fi
    NEXT_ITEM=$((NEXT_ITEM + 1))
}

step_note() {  # $1 = text (no icon)
    local row=$NEXT_ITEM
    if [ "$PLAIN" = 1 ]; then
        printf '  %s\n' "$1" >&3
    else
        paint_line "$row" "  $1"
    fi
    NEXT_ITEM=$((NEXT_ITEM + 1))
}

step_question() {  # paint the question in the top area (and remember the row)
    local row=$NEXT_ITEM
    if [ "$PLAIN" = 1 ]; then
        printf '%s\n' "$1" >&3
    else
        paint_line "$row" "$1"
    fi
    NEXT_ITEM=$((NEXT_ITEM + 1))
}

step_hint() {  # $1 = optional message; waits only on an interactive terminal
    local msg="${1:-Press Enter to continue...}"
    [ -t 0 ] || return 0
    if [ "$PLAIN" = 1 ]; then
        printf '\n%s ' "$msg" >&3
        read -r _ || true
        printf '\n' >&3
        return
    fi
    local row=$((NEXT_ITEM + 1)) cm
    [ "$row" -gt $((SEP - 1)) ] && row=$((SEP - 1))
    cm="$(clip_line "$msg")"
    at "$row" 1; clr_line; printf '%s%s%s' "$DIM" "$cm" "$RESET" >&3
    at "$row" $(( ${#cm} + 1 ))
    read -r _ || true
    at "$row" 1; clr_line
}

repaint() {  # re-render the current step screen (after a full-screen detour)
    [ "$PLAIN" = 1 ] && return
    ui_clear
    paint_header
    ui_region "$LOG_TOP" "$ROWS"
    local r
    for ((r = 5; r < SEP; r++)); do
        if [ -n "${STEP_AT[$r]:-}" ]; then
            at "$r" 1; clr_line; printf '%s' "${STEP_AT[$r]}" >&3
        fi
    done
    redraw_log
    at "$ROWS" 1
}

paint_answered() {  # row, question, answer: replace a top-zone question
    local row=$1 q=$2 a=$3
    [ "$PLAIN" = 1 ] && return 0
    [ "$row" -ge "$SEP" ] && return 0
    paint_line "$row" "  ${GREEN}✓${RESET} $q -> $a"
}

# A yes/no question: the question sits at the top, the answer prompt at the
# bottom.  0 = yes.  Default is y or n.
ui_confirm() {
    local text="$1" d="${2:-n}" prompt ans qrow=$NEXT_ITEM
    if [ "$d" = y ]; then prompt='[Y/n]'; else prompt='[y/N]'; fi
    step_question "${YELLOW}? $text${RESET}"
    if [ "$PLAIN" = 1 ]; then
        printf '  %s: ' "$prompt" >&3
        read -r ans || ans=''
        printf '\n' >&3
    else
        at "$ROWS" 1; clr_line
        printf '%s%s: %s' "$DIM" "$prompt" "$RESET" >&3
        read -r ans || ans=''
        printf '\n' >&3
    fi
    ans="${ans:-$d}"
    case "$ans" in
        [Yy]*) ans=yes ;;
        *)     ans=no ;;
    esac
    if [ "$PLAIN" = 1 ]; then
        printf '  -> %s\n' "$ans" >&3
    else
        paint_answered "$qrow" "$text" "$ans"
    fi
    [ "$ans" = yes ]
}

# A free-text question; the answer is left in $REPLY (question/answer painted).
ui_ask() {
    local text="$1" def="${2:-}" prompt ans qrow=$NEXT_ITEM
    step_question "${YELLOW}? $text${RESET}"
    if [ -n "$def" ]; then prompt="[$def]: "; else prompt="answer: "; fi
    if [ "$PLAIN" = 1 ]; then
        printf '  %s' "$prompt" >&3
        read -r ans || ans=''
        printf '\n' >&3
    else
        at "$ROWS" 1; clr_line
        printf '%s%s%s' "$DIM" "$prompt" "$RESET" >&3
        read -r ans || ans=''
        printf '\n' >&3
    fi
    ans="${ans:-$def}"
    if [ "$PLAIN" = 1 ]; then
        printf '  -> %s\n' "$ans" >&3
    else
        paint_answered "$qrow" "$text" "$ans"
    fi
    REPLY="$ans"
}

finish_screen() {  # $@ = message lines
    ui_clear
    if [ "$PLAIN" = 1 ]; then
        printf '\n%s\n' "$RULE" >&3
        local ln
        for ln in "$@"; do printf '  %s\n' "$ln" >&3; done
        printf '%s\n\n' "$RULE" >&3
        if [ -t 0 ] && [ "${NO_FINISH_WAIT:-0}" != 1 ]; then
            printf 'Press Enter to continue... ' >&3
            read -r _ || true
            printf '\n' >&3
        fi
        return 0
    fi
    printf '\n%s\n\n' "$RULE" >&3
    local ln
    for ln in "$@"; do
        printf '%s\n' "$(clip_line "  $ln")" >&3
    done
    printf '\n%s\n' "$RULE" >&3
    if [ -t 0 ] && [ "${NO_FINISH_WAIT:-0}" != 1 ]; then
        printf '\nPress Enter to continue... ' >&3
        read -r _ || true
    fi
    printf '\n' >&3
}

# --- action layer ------------------------------------------------------------
have() { command -v "$1" >/dev/null 2>&1; }

say_cmd() {  # show the (possibly redacted) command line
    emit "${DIM}\$ $1${RESET}"
}

stream() {  # run via bash -c; output line-by-line into the log zone; rc kept
    local rc=0 line
    if [ "$PLAIN" = 1 ]; then
        bash -c "$1" </dev/null >&3 2>&1
        return $?
    fi
    STREAM_TMP="$(mktemp 2>/dev/null)" || STREAM_TMP="/tmp/pidp11-install.$$.rc"
    while IFS= read -r line; do
        emit "${line%$'\r'}"
    done < <( { if have stdbuf; then stdbuf -oL -eL bash -c "$1" </dev/null 2>&1
                else bash -c "$1" </dev/null 2>&1; fi
              printf '%s' "$?" >"$STREAM_TMP"; } )
    rc="$(cat "$STREAM_TMP" 2>/dev/null)"
    rm -f "$STREAM_TMP"; STREAM_TMP=""
    case "$rc" in ''|*[!0-9]*) rc=1 ;; esac
    return "$rc"
}

act() {  # $1 = command; $2.. = dry-run simulated output lines. REAL: run it.
    local cmd="$1" l; shift
    say_cmd "$cmd"
    if [ "$DRY" = 1 ]; then
        for l in "$@"; do emit "$l"; done
        return 0
    fi
    stream "$cmd"
}

admin_access_screen() {
    if [ "$PLAIN" = 1 ]; then
        printf '\n== Administrator access ==\n' >&3
        printf '  The next steps need admin rights (package installs, file modes).\n' >&3
        printf '  sudo will ask for your password ONCE.\n\n' >&3
        if [ -t 0 ]; then
            printf '  Press Enter, then type your password when sudo asks: ' >&3
            read -r _ || true
            printf '\n' >&3
        fi
        return 0
    fi
    ui_clear
    printf '\n%s%s%s\n' "$DIM" "$RULE" "$RESET" >&3
    printf '%sAdministrator access%s\n' "$BOLD" "$RESET" >&3
    printf '%s%s%s\n\n' "$DIM" "$RULE" "$RESET" >&3
    printf '  The next steps need admin rights (package installs, file modes).\n' >&3
    printf '  sudo will ask for your password ONCE.\n\n' >&3
    if [ -t 0 ]; then
        printf '  Press Enter, then type your password when sudo asks.\n\n' >&3
        read -r _ || true
    fi
    printf '\n' >&3
}

ensure_sudo() {  # one password prompt up-front; afterwards sudo -n everywhere
    [ "$SUDO_OK" = 1 ] && return 0
    if [ "$DRY" = 1 ]; then
        emit "${DIM}(dry run — sudo would ask for your password once, at this point)${RESET}"
        SUDO_OK=1
        return 0
    fi
    if sudo -n true 2>/dev/null; then
        SUDO_OK=1
        emit "${DIM}admin rights already available (sudo wants no password)${RESET}"
        return 0
    fi
    admin_access_screen
    if sudo -v; then
        SUDO_OK=1
        repaint
        emit "${GREEN}admin rights ok — password cached for this session${RESET}"
    else
        fail_exit "sudo failed — the next steps need administrator rights"
    fi
}

act_sudo() {  # like act, for commands that already carry 'sudo -n'
    ensure_sudo
    act "$@"
    local rc=$?
    if [ "$DRY" = 0 ] && [ "$rc" = 0 ]; then sudo -n -v 2>/dev/null || true; fi
    return "$rc"
}

fail_exit() {  # $1 = message. Ends the script with the error visible.
    if [ "$NEXT_ITEM" -ge 5 ] && [ "$NEXT_ITEM" -lt $((SEP - 1)) ]; then
        step_item "$1" bad
    fi
    cleanup
    printf '\n%s✗ ERROR: %s%s\n\n' "$RED" "$1" "$RESET" >&3
    printf '%sThe installer stopped here. Fix the above, then re-run — it is safe to re-run.%s\n\n' "$DIM" "$RESET" >&3
    exit 1
}

# --- machine facts -----------------------------------------------------------
pi_model() {
    local m=""
    if [ -r /proc/device-tree/model ]; then
        m="$(tr -d '\0' < /proc/device-tree/model 2>/dev/null)"
    fi
    printf '%s' "${m:-not a Raspberry Pi (or no device-tree model)}"
}

PKG_PROVIDES_CACHE=""
pkg_installed() {  # true when the package (or a t64/maintainer name it provides) is installed
    local p="$1" prov
    dpkg -s "$p" >/dev/null 2>&1 && return 0
    dpkg -s "${p}t64" >/dev/null 2>&1 && return 0
    if [ -z "$PKG_PROVIDES_CACHE" ]; then
        PKG_PROVIDES_CACHE="$(dpkg-query -W -f='${Provides}\n' 2>/dev/null | tr ',' '\n' | awk '{print $1}')" || true
    fi
    printf '%s\n' "$PKG_PROVIDES_CACHE" | grep -qx "$p"
}

pkg_missing() {  # $@ = package names; prints the missing ones
    local p out=""
    for p in "$@"; do
        pkg_installed "$p" || out="$out $p"
    done
    printf '%s' "${out# }"
}

# Packages the PiDP-11 needs to run and to build pidp11br from source.
PKGS_BASE="build-essential libsdl2-dev libpcap-dev libreadline-dev libedit-dev libpcre2-dev libpng-dev libvdeplug-dev libcap2-bin screen"
if [ -x /usr/bin/raspi-config ]; then
    PKGS_RUN="$PKGS_BASE libgpiolib-dev"
else
    PKGS_RUN="$PKGS_BASE"
fi

getcap_bin() {
    if command -v getcap >/dev/null 2>&1; then
        command -v getcap
    elif [ -x /usr/sbin/getcap ]; then
        printf '%s\n' /usr/sbin/getcap
    elif [ -x /sbin/getcap ]; then
        printf '%s\n' /sbin/getcap
    fi
}

# prints "pidp11br" when the binary exists but its file capabilities are missing
priv_missing_list() {
    local gc caps c
    [ -e "$BIN_REAL" ] || return 0
    gc="$(getcap_bin || true)"
    if [ -z "$gc" ]; then printf 'pidp11br'; return 0; fi
    caps="$("$gc" "$BIN_REAL" 2>/dev/null || true)"
    for c in cap_sys_nice cap_net_raw cap_net_admin; do
        printf '%s' "$caps" | grep -qw "$c" || { printf 'pidp11br'; return 0; }
    done
    return 0
}

ensure_owner() {  # take ownership of $PIDP_DIR when a sudo git clone left it root-owned
    local owner; owner="$(id -un):$(id -g -n)"
    [ -d "$PIDP_DIR" ] || return 0
    if [ "$(stat -c %U:%G "$PIDP_DIR" 2>/dev/null)" = "$owner" ] && [ -w "$PIDP_DIR" ]; then
        return 0
    fi
    ensure_sudo
    act_sudo "sudo -n chown -R $owner '$PIDP_DIR'" || fail_exit "chown of $PIDP_DIR failed"
    if [ "$DRY" = 0 ]; then
        touch "$PIDP_DIR/.pidp11-write-test" 2>/dev/null && rm -f "$PIDP_DIR/.pidp11-write-test" \
            || fail_exit "$PIDP_DIR is not writable by $(id -un)"
    fi
    step_item "$PIDP_DIR now belongs to $owner"
}

# --- privileges --------------------------------------------------------------
apply_privileges() {  # $1 = 1 to ask the two old questions; 0 = silent re-apply
    local ask="${1:-1}"
    local owner; owner="$(id -un):$(id -g -n)"
    local need_owner=0 need_gpio=0 have_bin=0 do_priv=1 miss

    if [ ! -d "$PIDP_DIR" ]; then
        fail_exit "$PIDP_DIR does not exist — clone the repository into /opt/pidp11 first"
    fi
    if [ "$(stat -c %U:%G "$PIDP_DIR" 2>/dev/null)" != "$owner" ] || [ ! -w "$PIDP_DIR" ]; then
        need_owner=1
    fi
    if getent group gpio >/dev/null 2>&1 && ! id -nG "$(id -un)" | grep -qw gpio; then
        need_gpio=1
    fi
    [ -e "$BIN_REAL" ] && have_bin=1
    miss="$(priv_missing_list)"

    if [ "$need_owner" = 0 ] && [ "$need_gpio" = 0 ] && [ -z "$miss" ] && [ "$have_bin" = 1 ]; then
        step_item "$PIDP_DIR belongs to $owner"
        step_item "Simulator privileges are already set"
        return 0
    fi

    if [ "$ask" = 1 ]; then
        if ! ui_confirm "Set required access privileges to pidp11 simulator?" y; then
            do_priv=0
            step_note "${YELLOW}Skipped the setting of access privileges.${RESET}"
        fi
    fi
    if [ "$do_priv" = 1 ]; then
        ensure_sudo
        if [ "$need_owner" = 1 ]; then
            ensure_owner
        else
            step_item "$PIDP_DIR belongs to $owner"
        fi
        if getent group gpio >/dev/null 2>&1; then
            if [ "$need_gpio" = 1 ]; then
                act_sudo "sudo -n usermod -aG gpio $(id -un)" || fail_exit "could not add $(id -un) to the gpio group"
                step_item "Added $(id -un) to the gpio group"
                step_note "${YELLOW}Log out and in (or reboot) for the new group to take effect.${RESET}"
            else
                step_item "User $(id -un) is in the gpio group"
            fi
        else
            step_note "${DIM}No gpio group on this system — skipping GPIO group setup.${RESET}"
        fi
    elif [ "$need_owner" = 1 ]; then
        step_item "$PIDP_DIR is not owned by $owner" bad
    fi

    if [ "$have_bin" = 0 ]; then
        step_note "${DIM}No pidp11br binary yet — capabilities applied when installed.${RESET}"
        return 0
    fi
    miss="$(priv_missing_list)"
    if [ -z "$miss" ]; then
        step_item "Network and real-time permissions already set"
        return 0
    fi
    if [ "$ask" = 1 ]; then
        if ! ui_confirm "Configure network and real-time permissions for pidp11br?" y; then
            step_note "${YELLOW}Skipped setting pidp11br permissions.${RESET}"
            step_note "${YELLOW}If not already set, the front panel and Ethernet will not work.${RESET}"
            return 0
        fi
    fi
    ensure_sudo
    act_sudo "sudo -n setcap cap_sys_nice,cap_net_raw,cap_net_admin+ep '$BIN_REAL'" || fail_exit "setcap failed on pidp11br"
    if [ "$DRY" = 0 ]; then
        miss="$(priv_missing_list)"
        if [ -n "$miss" ]; then
            step_item "Could not set privileges on: $miss" bad
            fail_exit "the simulator privileges are still missing"
        fi
    fi
    step_item "pidp11br permissions set (cap_sys_nice, cap_net_raw, cap_net_admin)"
}

# --- packages ----------------------------------------------------------------
install_pkgs() { # $1 = human label, $2 = package list
    local label="$1" pkgs="$2" miss
    miss="$(pkg_missing $pkgs)"
    if [ -z "$miss" ]; then
        step_item "$label already installed"
        if ! ui_confirm "Re-run the dependency installation anyway?" n; then
            return 0
        fi
        miss="$pkgs"
    else
        emit "${DIM}missing: $miss${RESET}"
        if ! ui_confirm "Install the required dependencies?" y; then
            step_note "${YELLOW}Skipped install of dependencies - OK if installed already.${RESET}"
            return 0
        fi
    fi
    ensure_sudo
    act_sudo "sudo -n apt-get update -q" || fail_exit "apt-get update failed"
    act_sudo "sudo -n env DEBIAN_FRONTEND=noninteractive apt-get install -y $miss" \
        || fail_exit "could not install: $miss"
    step_item "$label installed"
}

# --- command links -----------------------------------------------------------
install_links() {
    if ! ui_confirm "Install PiDP-11 package into OS?" y; then
        step_item "PiDP-11 package install skipped"
        PACKAGE_OK=0
        return 0
    fi
    if [ ! -L "$HOME/pdp.sh" ]; then
        if [ "$DRY" = 1 ]; then
            act "ln -s '$PIDP_DIR/etc/pdp.sh' '$HOME/pdp.sh'" "(dry run: ~/pdp.sh symlink)"
        else
            ln -s "$PIDP_DIR/etc/pdp.sh" "$HOME/pdp.sh" 2>/dev/null || true
        fi
    fi
    ensure_sudo
    act_sudo "sudo -n ln -sfn '$PIDP_DIR/etc/pdp.sh' /usr/local/bin/pdp11" \
        || fail_exit "could not link /usr/local/bin/pdp11"
    act_sudo "sudo -n ln -sfn '$PIDP_DIR/bin/pdp11control.sh' /usr/local/bin/pdp11control" \
        || fail_exit "could not link /usr/local/bin/pdp11control"
    step_item "Commands in /usr/local/bin: pdp11, pdp11control"
    PACKAGE_OK=1
}

# --- simulator binary --------------------------------------------------------
install_binary() {
    local ans subdir f
    while :; do
        ui_ask "(Y) to install precompiled binaries, or (C)ompile from source, or (S)kip?" "Y"
        ans="$REPLY"
        case "$ans" in
            [Yy]*)
                if [ "$ARCH" = "arm64" ]; then
                    subdir=backup64bit-binaries
                    emit "This Raspberry Pi is running a 64-bit operating system."
                elif [ "$ARCH" = "amd64" ]; then
                    subdir=backupAmd64-binaries
                    emit "This is an amd64 Linux system, not a Raspberry Pi - OK, installing."
                else
                    emit "No precompiled pidp11br for architecture $ARCH."
                    emit "Please choose (C)ompile from source instead."
                    continue
                fi
                if [ "$DRY" = 0 ] && [ ! -f "$PIDP_DIR/bin/$subdir/pidp11br" ]; then
                    step_item "Precompiled pidp11br missing in bin/$subdir" bad
                    fail_exit "precompiled pidp11br not found in $PIDP_DIR/bin/$subdir"
                fi
                emit "Copying binaries from $PIDP_DIR/bin/$subdir"
                act_sudo "sudo -n mkdir -p '$PIDP_DIR/src/11_monolith/BIN'" || fail_exit "could not create BIN directory"
                # remove before copying: a running pidp11br keeps the old inode
                # alive, and overwriting its file in place fails with ETXTBSY
                act_sudo "sudo -n rm -f '$BIN_REAL'" || true
                act_sudo "sudo -n cp '$PIDP_DIR/bin/$subdir/pidp11br' '$BIN_REAL'" || fail_exit "could not copy pidp11br"
                act_sudo "sudo -n chmod 755 '$BIN_REAL'" || fail_exit "chmod on pidp11br failed"
                for f in vt52 sty tek4010; do
                    if [ -f "$PIDP_DIR/bin/$subdir/$f" ]; then
                        act_sudo "sudo -n rm -f '$PIDP_DIR/bin/$f'" || true
                        act_sudo "sudo -n cp '$PIDP_DIR/bin/$subdir/$f' '$PIDP_DIR/bin/$f'" \
                            || fail_exit "could not copy $f"
                    fi
                done
                act_sudo "sudo -n setcap cap_sys_nice,cap_net_raw,cap_net_admin+ep '$BIN_REAL'" \
                    || fail_exit "setcap failed on pidp11br"
                if [ "$DRY" = 0 ] && [ ! -x "$BIN_REAL" ]; then
                    step_item "pidp11br not found after copy" bad
                    fail_exit "precompiled pidp11br was not put in place"
                fi
                step_item "Precompiled pidp11br installed"
                return 0 ;;
            [Cc]*)
                act_sudo "sudo -n mkdir -p '$PIDP_DIR/src/11_monolith/BIN'" || fail_exit "could not create BIN directory"
                act_sudo "sudo -n rm -f '$BIN_REAL'" || true
                act_sudo "sudo -n '$PIDP_DIR/src/makemonolith.sh'" || fail_exit "compiling pidp11br from source failed"
                act_sudo "sudo -n setcap cap_sys_nice,cap_net_raw,cap_net_admin+ep '$BIN_REAL'" \
                    || fail_exit "setcap failed on pidp11br"
                if [ "$DRY" = 0 ] && [ ! -x "$BIN_REAL" ]; then
                    step_item "pidp11br missing after compile" bad
                    fail_exit "the compile did not produce $BIN_REAL"
                fi
                step_item "pidp11br compiled from source"
                return 0 ;;
            [Ss]*)
                step_item "Simulator binary skipped (left untouched)"
                return 0 ;;
            *)
                step_note "Please answer Y, C, or S." ;;
        esac
    done
}

# --- operating systems -------------------------------------------------------
add_selection() {  # $1 = boot number (octal string), $2 = system directory
    local sel="$PIDP_DIR/systems/selections" old
    [ -f "$sel" ] || fail_exit "$sel does not exist. That's fatal - check your $PIDP_DIR directory..."
    old="$1	$2"
    emit "...Adding boot option $old to selections menu"
    { cat "$sel"; printf '%s\t%s\n' "$1" "$2"; } | sort | uniq > "$sel.tmp" \
        && mv "$sel.tmp" "$sel" || fail_exit "could not update $sel"
}

install_systems_tarball() {
    if ! ui_confirm "Download and install the PDP-11 operating systems?" y; then
        step_item "PDP-11 operating systems not added at your request"
        return 0
    fi
    if [ "$DRY" = 1 ]; then
        act "cd '$PIDP_DIR' && wget --tries=3 --timeout=30 -O systems.tar.gz http://obsolescence.dev/pidp11/systems.tar.gz" \
            "(dry run: downloading systems.tar.gz)"
        act "cd '$PIDP_DIR' && gzip -d systems.tar.gz && tar -xvf systems.tar" "(dry run: extracting systems.tar)"
        act "sed fixes systems/selections (0101 unixv1 -> unix1; drop 1000 nkrvs)" "(dry run)"
        step_item "PDP-11 operating systems installed"
        return 0
    fi
    step_note "Downloading the PDP-11 operating systems (might take a while)..."
    if ! stream "cd '$PIDP_DIR' && wget --tries=3 --timeout=30 -O systems.tar.gz http://obsolescence.dev/pidp11/systems.tar.gz"; then
        rm -f "$PIDP_DIR/systems.tar.gz"
        step_item "Could not download the PDP-11 operating systems" bad
        step_note "${YELLOW}Check the network and run the installer again.${RESET}"
        return 0
    fi
    emit "Decompressing... (might take a while)"
    if ! stream "cd '$PIDP_DIR' && gzip -d systems.tar.gz && tar -xvf systems.tar"; then
        rm -f "$PIDP_DIR/systems.tar.gz"
        step_item "Could not unpack the PDP-11 operating systems" bad
        step_note "${YELLOW}Check free disk space and run the installer again.${RESET}"
        return 0
    fi
    # fix known quirks in the current tarball's selections file:
    # 0101 calls the directory unixv1 but it is unix1; 1000 nkrvs has no directory
    if [ -f "$PIDP_DIR/systems/selections" ]; then
        sed -i 's/^0101[[:space:]]\+unixv1/0101\tunix1/' "$PIDP_DIR/systems/selections"
        sed -i '/^1000[[:space:]]\+nkrvs/d' "$PIDP_DIR/systems/selections"
    fi
    add_selection "2000" "unix6ncp"
    add_selection "2010" "elf"
    step_item "PDP-11 operating systems installed"
}

install_arpa_systems() {
    if ! ui_confirm "Install system disks for ARPANET operating systems?" y; then
        step_item "ARPANET system disks not added at your request"
        step_note "${DIM}They can be skipped: pidp11-2-zoo.sh copies the same disks from the arpanet-zoo server when you set up the zoo link.${RESET}"
        return 0
    fi
    if [ "$DRY" = 1 ]; then
        act "cd '$PIDP_DIR' && wget --tries=3 --timeout=30 -O arpa-systems.gzip http://obsolescence.dev/pidp11/arpa-systems.gzip" \
            "(dry run: downloading arpa-systems.gzip)"
        act "cd '$PIDP_DIR' && tar -xzf arpa-systems.gzip" "(dry run: extracting the ARPANET system disks)"
        step_item "ARPANET system disks installed"
        return 0
    fi
    step_note "Downloading the ARPANET system disks: Unix V6 (ILLINOIS) and ELF..."
    if ! stream "cd '$PIDP_DIR' && wget --tries=3 --timeout=30 -O arpa-systems.gzip http://obsolescence.dev/pidp11/arpa-systems.gzip"; then
        rm -f "$PIDP_DIR/arpa-systems.gzip"
        step_item "Could not download the ARPANET system disks" bad
        step_note "${YELLOW}You can skip these (install.sh does not need them): pidp11-2-zoo.sh copies the same disks from the arpanet-zoo server.${RESET}"
        return 0
    fi
    if ! stream "cd '$PIDP_DIR' && tar -xzf arpa-systems.gzip"; then
        rm -f "$PIDP_DIR/arpa-systems.gzip"
        step_item "Could not unpack the ARPANET system disks" bad
        return 0
    fi
    rm -f "$PIDP_DIR/arpa-systems.gzip"
    step_item "ARPANET system disks installed"
}

install_211bsd() {
    local dir="$PIDP_DIR/systems/211bsd+" miss
    if ! ui_confirm "2024 update: Add Chase Covello's updated 2.11BSD?" y; then
        step_item "2.11BSD+ update skipped"
        return 0
    fi
    if [ "$DRY" = 1 ]; then
        act "sudo -n env DEBIAN_FRONTEND=noninteractive apt-get install -y xz-utils" "(dry run: xz-utils)"
        act "curl -L -o '$dir/boot.ini' https://raw.githubusercontent.com/chasecovello/211bsd-pidp11/refs/heads/master/boot.ini" \
            "(dry run: download 2.11BSD+ boot.ini)"
        act "curl -L -o '$dir/2.11BSD_rq.dsk.xz' https://github.com/chasecovello/211bsd-pidp11/raw/refs/heads/master/2.11BSD_rq.dsk.xz" \
            "(dry run: download 2.11BSD+ disk image)"
        act "unxz 2.11BSD_rq.dsk.xz; edit boot.ini; add 0211 211bsd+ to selections" "(dry run)"
        step_item "2.11BSD+ installed"
        return 0
    fi
    emit "Checking if xz-utils is installed for decompression:"
    miss="$(pkg_missing xz-utils)"
    if [ -n "$miss" ]; then
        ensure_sudo
        act_sudo "sudo -n env DEBIAN_FRONTEND=noninteractive apt-get install -y xz-utils" \
            || fail_exit "could not install xz-utils"
    fi
    if [ -d "$dir" ]; then
        emit "You already have the 211BSD+ directory!"
        emit "boot.ini and the disk image in $dir will be updated."
    else
        emit "Creating $dir..."
        mkdir -p "$dir" || fail_exit "cannot create $dir"
    fi
    emit "Downloading from github.com/chasecovello/211bsd-pidp11"
    emit "please visit that page for more information"
    if ! stream "cd '$dir' && curl -L --fail -o boot.ini 'https://raw.githubusercontent.com/chasecovello/211bsd-pidp11/refs/heads/master/boot.ini' && curl -L --fail -o 2.11BSD_rq.dsk.xz 'https://github.com/chasecovello/211bsd-pidp11/raw/refs/heads/master/2.11BSD_rq.dsk.xz'"; then
        rm -f "$dir/boot.ini" "$dir/2.11BSD_rq.dsk.xz"
        step_item "Could not download Chase Covello's 2.11BSD update" bad
        step_note "${YELLOW}Check the network and run the installer again.${RESET}"
        return 0
    fi
    emit "Decompressing..."
    if ! stream "cd '$dir' && unxz -f ./2.11BSD_rq.dsk.xz"; then
        rm -f "$dir/2.11BSD_rq.dsk.xz"
        step_item "Could not decompress the 2.11BSD disk image" bad
        return 0
    fi
    emit "Modifying boot.ini by commenting out the icr device for bmp280 i2c"
    sed -i 's/^attach icr icr.txt$/;attach icr icr.txt/' "$dir/boot.ini"
    emit "Modifying boot.ini by enabling the line set realcons connected:"
    sed -i 's/^;set realcons connected$/set realcons connected/' "$dir/boot.ini"
    add_selection "0211" "211bsd+"
    step_item "2.11BSD+ installed"
    step_note "Reboot with SR switches set to 0211 to boot the new system."
    step_note "Do not forget to visit github.com/chasecovello/211bsd-pidp11"
}

install_rsx() {
    local dir="$PIDP_DIR/systems/rsx11bq" email ftp_url file file_ok=1
    if ! ui_confirm "2024: Add Johnny Billquist's latest RSX-11MPlus with BQTC/IP?" y; then
        step_item "RSX-11MPlus update skipped"
        return 0
    fi
    if [ "$DRY" = 1 ]; then
        act "wget --tries=1 --connect-timeout=20 --read-timeout=60 -O pidp.dsk.gz ftp://ftp.dfupdate.se/pub/pdp11/rsx/pidp/pidp.dsk.gz" \
            "(dry run: download RSX-11MPlus disk image)"
        act "wget --tries=1 --connect-timeout=20 --read-timeout=60 -O pidp.tap.gz ftp://ftp.dfupdate.se/pub/pdp11/rsx/pidp/pidp.tap.gz" \
            "(dry run: download RSX-11MPlus tape image)"
        act "gunzip pidp.dsk.gz pidp.tap.gz; add 2024 rsx11bq to selections" "(dry run)"
        step_item "RSX-11MPlus installed"
        return 0
    fi
    if [ -d "$dir" ]; then
        emit "You already have the Billquist RSX11BQ directory!"
        emit "Only the disk image in $dir will be updated."
    else
        emit "Creating $dir..."
        mkdir -p "$dir" || fail_exit "cannot create $dir"
        emit "Copying boot.ini from install/boot.ini.bilquist directory..."
        cp "$PIDP_DIR/install/boot.ini.bilquist" "$dir/boot.ini" || fail_exit "could not copy boot.ini.bilquist"
    fi
    emit "Getting files from ftp://ftp.dfupdate.se/pub/pdp11/rsx/pidp/"
    emit "Files will be downloaded by anonymous ftp from dfupdate.se."
    emit "As a courtesy, leave your email address (that is ftp etiquette)"
    ui_ask "Enter your email address: " ""
    email="$REPLY"
    ftp_url="ftp://ftp.dfupdate.se/pub/pdp11/rsx/pidp"
    for file in pidp.dsk.gz pidp.tap.gz; do
        emit "Downloading $file..."
        if ! stream "cd '$dir' && wget --tries=1 --connect-timeout=20 --read-timeout=60 --user=anonymous --password='$email' -O '$file' '$ftp_url/$file'"; then
            rm -f "$dir/$file"; file_ok=0; break
        fi
        if [ ! -s "$dir/$file" ]; then
            rm -f "$dir/$file"; file_ok=0; break
        fi
        emit "Decompressing..."
        if ! stream "cd '$dir' && gunzip -f '$file'"; then
            rm -f "$dir/${file%.gz}" "$dir/$file"; file_ok=0; break
        fi
    done
    if [ "$file_ok" -ne 1 ]; then
        step_item "RSX-11MPlus download failed" bad
        step_note "${YELLOW}dfupdate FTP server seems down. Try again later.${RESET}"
        step_note "${YELLOW}If it persists, please let us know on the PiDP-11 Google Group.${RESET}"
        step_note "${YELLOW}Skipping Johnny Billquist's RSX-11MPlus for now.${RESET}"
        step_note "${YELLOW}You can rerun this install script later.${RESET}"
        return 0
    fi
    add_selection "2024" "rsx11bq"
    step_item "RSX-11MPlus installed"
    step_note "Done. Set SR switches to octal 2024 to boot this newly installed RSX."
    step_note "Do not forget to visit http://mim.stupi.net/pidp.htm"
}

# --- finishing touches -------------------------------------------------------
install_autostart() {
    local ans
    if [ "$PACKAGE_OK" != 1 ]; then
        step_note "${DIM}Autostart skipped (PiDP-11 package was not installed).${RESET}"
        return 0
    fi
    if [ "$ARCH" = "amd64" ]; then
        emit "skipping autostart, because this is not a Raspberry Pi"
        emit "Not a problem: start manually by typing"
        emit "pdp11control start x"
        emit "...where x is the OS number normally set on the front panel."
        emit "Access the PDP-11 terminal by typing pdp11 afterwards."
        step_item "Autostart skipped (amd64 Linux system)"
        return 0
    fi
    while :; do
        ui_ask "Autostart the PDP-11 using the GUI(Y) or .profile (H)? -- Y recommended, H for headless Pis without GUI" "Y"
        ans="$REPLY"
        case "$ans" in
            [Yy]*)
                if [ "$DRY" = 1 ]; then
                    act "mkdir -p ~/.config/autostart && cp '$PIDP_DIR/install/pdp11startup.desktop' ~/.config/autostart" \
                        "(dry run: autostart via .desktop file)"
                else
                    mkdir -p "$HOME/.config/autostart"
                    cp "$PIDP_DIR/install/pdp11startup.desktop" "$HOME/.config/autostart/" \
                        || fail_exit "could not copy the autostart .desktop file"
                fi
                step_item "Autostart via .desktop file for GUI setup"
                return 0 ;;
            [NnHh]*)
                if [ "$DRY" = 1 ]; then
                    act "append 'pdp11control start >/dev/null 2>&1; pdp11 # autostart' to ~/.profile" \
                        "(dry run: .profile unchanged)"
                else
                    [ -f "$HOME/profile.foo" ] || cp -p "$HOME/.profile" "$HOME/profile.foo" 2>/dev/null || true
                    if grep -xFq "pdp11control start >/dev/null 2>&1; pdp11 # autostart" "$HOME/.profile" 2>/dev/null; then
                        emit ".profile already starts PiDP-11 at login, OK."
                    elif grep -xq "pdp11 # autostart" "$HOME/.profile" 2>/dev/null; then
                        sed -i 's|^pdp11 # autostart$|pdp11control start >/dev/null 2>\&1; pdp11 # autostart|' "$HOME/.profile" \
                            || fail_exit "could not update ~/.profile"
                        emit "Updated the existing .profile autostart line to also start the simulator."
                    else
                        sed -e '$apdp11control start >/dev/null 2>&1; pdp11 # autostart' -i "$HOME/.profile" \
                            || fail_exit "could not update ~/.profile"
                    fi
                fi
                step_item "Autostart via .profile for headless use without GUI"
                step_note "At login this starts pidp11br (if needed) and attaches the PDP-11 console."
                step_note "It starts at login, not at boot; the screen session survives logout."
                return 0 ;;
            *)
                step_note "Please answer Y or N." ;;
        esac
    done
}

install_desktop() {
    local f config_file
    if ! have pcmanfm || [ ! -d "$HOME/Desktop" ]; then
        step_note "${DIM}No Pi desktop found — desktop extras skipped.${RESET}"
        return 0
    fi
    if ! ui_confirm "Add VT-52 desktop icon and desktop settings?" y; then
        step_item "Desktop settings skipped"
        return 0
    fi
    if [ "$DRY" = 1 ]; then
        act "cp '$PIDP_DIR/install/'vt52.desktop '$HOME/Desktop/'" "(dry run)"
        act "pcmanfm --set-wallpaper '$PIDP_DIR/install/wallpaper.jpeg' --wallpaper-mode=fit" "(dry run)"
        act "cp '$PIDP_DIR/install/TTY33MAlc-Book.ttf' ~/.fonts/ && fc-cache -f" "(dry run)"
        step_item "Desktop updated"
        return 0
    fi
    for f in vt52.desktop vt52fullscreen.desktop tty.desktop tek.desktop pdp11control.desktop; do
        cp "$PIDP_DIR/install/$f" "$HOME/Desktop/" || fail_exit "could not copy $f to ~/Desktop"
    done
    # make pcmanfm run on double click: change its config file
    config_file="$HOME/.config/libfm/libfm.conf"
    mkdir -p "$(dirname "$config_file")"
    if grep -q "^\s*quick_exec=" "$config_file" 2>/dev/null; then
        emit "...Update existing setting..."
        sed -i 's/^\s*quick_exec=.*/quick_exec=1/' "$config_file"
    else
        emit "...Adding the config file, it does not exist yet"
        printf '[config]\nquick_exec=1\n' >> "$config_file"
    fi
    # wallpaper: when run over ssh there is no graphical session environment;
    # borrow the local desktop's (pcmanfm runs on XWayland :0 as this user).
    if [ -z "${DISPLAY:-}" ] && [ -z "${WAYLAND_DISPLAY:-}" ]; then
        export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
        export XAUTHORITY="$HOME/.Xauthority"
        export DISPLAY=:0
    fi
    if ! pcmanfm --set-wallpaper "$PIDP_DIR/install/wallpaper.jpeg" --wallpaper-mode=fit; then
        emit "No active desktop session - wallpaper skipped; re-run this install from the desktop later to apply it."
    fi
    emit "Installing Teletype font..."
    mkdir -p "$HOME/.fonts"
    cp "$PIDP_DIR/install/TTY33MAlc-Book.ttf" "$HOME/.fonts/" || fail_exit "could not copy the Teletype font"
    fc-cache -f >/dev/null 2>&1 || true
    step_item "Desktop updated"
}

# --- mode: install -----------------------------------------------------------
walk_install() {
    local total=7 os gm free miss owner_now
    PACKAGE_OK=0

    # 1 -------------------------------------------------------------- system
    step_begin 1 $total "Checking your PiDP-11"
    case "$(uname -m)" in
        aarch64) ARCH=arm64 ;;
        x86_64) ARCH=amd64 ;;
        *) ARCH="$(dpkg-architecture --query DEB_HOST_ARCH 2>/dev/null || uname -m)" ;;
    esac
    act "uname -m" "$(uname -m)"
    step_item "System type: $ARCH"
    os="$(. /etc/os-release 2>/dev/null; printf '%s' "${PRETTY_NAME:-unknown}")"
    act "grep PRETTY_NAME /etc/os-release" "PRETTY_NAME=\"$os\""
    step_item "Operating system: $os"
    gm="$(pi_model)"
    act "cat /proc/device-tree/model" "$gm"
    case "$gm" in
        "Raspberry Pi"*) step_item "Hardware: $gm" ;;
        *) step_note "${YELLOW}Not a Pi — the simulator builds, but the front panel needs a Pi.${RESET}" ;;
    esac
    if [ -d "$PIDP_DIR" ]; then
        step_item "PiDP-11 directory: $PIDP_DIR"
        owner_now="$(stat -c '%U:%G' "$PIDP_DIR" 2>/dev/null || echo '?')"
        if [ "$owner_now" = "$(id -un):$(id -g -n)" ]; then
            step_item "Directory belongs to $owner_now"
        else
            step_note "${YELLOW}Directory owned by $owner_now (fixed in the privileges step).${RESET}"
        fi
        if git -c safe.directory="$PIDP_DIR" -C "$PIDP_DIR" rev-parse --show-toplevel >/dev/null 2>&1; then
            step_item "Git checkout recognised"
        else
            step_note "${YELLOW}Not a git checkout — updates will have to be copied in by hand.${RESET}"
        fi
    else
        step_item "No PiDP-11 directory at $PIDP_DIR" bad
        fail_exit "$PIDP_DIR does not exist — clone the repository into /opt/pidp11 first (see README)"
    fi
    if have curl; then
        if [ "$DRY" = 1 ]; then
            act "curl -sI --max-time 5 https://github.com | head -1" "HTTP/2 200"
            step_item "Internet connection available"
        elif curl -sI --max-time 5 https://github.com >/dev/null 2>&1; then
            say_cmd "curl -sI --max-time 5 https://github.com | head -1"
            emit "HTTP/2 200"
            step_item "Internet connection available"
        else
            step_item "No internet connection" bad
            fail_exit "no internet — connect the Pi to the network, then re-run"
        fi
    else
        step_note "${DIM}curl not found — internet check skipped${RESET}"
    fi
    free="$(df -Pk "$PIDP_DIR" | awk 'NR==2 {print int($4/1024)}' 2>/dev/null)"
    step_item "Free space on $PIDP_DIR: ${free:-?} MB"
    if [ "${free:-0}" -lt 3072 ]; then
        step_note "${YELLOW}Under 3 GB free — the operating systems need more room; downloads may fail.${RESET}"
    fi
    step_hint

    # 2 -------------------------------------------------------- dependencies
    step_begin 2 $total "Installing the dependencies"
    step_note "${DIM}The simulator and terminal programs need these libraries.${RESET}"
    install_pkgs "PiDP-11 software" "$PKGS_RUN"
    step_hint

    # 3 ---------------------------------------------------------- privileges
    step_begin 3 $total "Setting up access to the front panel"
    apply_privileges 1
    step_hint

    # 4 -------------------------------------------------------------- links
    step_begin 4 $total "Installing the commands"
    step_note "${DIM}These let you type pdp11control and pdp11 from anywhere.${RESET}"
    install_links
    step_hint

    # 5 ------------------------------------------------------ simulator binary
    step_begin 5 $total "Installing the simulator binary"
    install_binary
    step_hint

    # 6 ---------------------------------------------------- operating systems
    step_begin 6 $total "Downloading the operating systems"
    step_note "${DIM}The base systems tarball plus the optional ARPANET system disks, 2.11BSD+ and RSX-11M+ updates.${RESET}"
    install_systems_tarball
    install_arpa_systems
    install_211bsd
    install_rsx
    step_hint

    # 7 ---------------------------------------------------- finishing touches
    step_begin 7 $total "Finishing touches"
    install_autostart
    install_desktop
    step_hint

    finish_screen \
        "${GREEN}PiDP-11 installation finished.${RESET}" \
        "" \
        "Ready for regular PiDP-11 operation:" \
        "       pdp11control start        (reads the front panel switches)" \
        "       pdp11control start 0106   (fixed boot number; no front panel needed)" \
        "       pdp11                     (attach the PDP-11 console)" \
        "" \
        "Remember: re-apply simulator privileges after any program update:" \
        "          with  \"install.sh --privileges\"" \
        "Please reboot for all changes to take effect."
}

# --- mode: privileges only ---------------------------------------------------
walk_privileges() {
    step_begin 1 1 "Re-applying simulator privileges"
    apply_privileges 0
    step_hint
    finish_screen \
        "${GREEN}Simulator privileges re-applied.${RESET}" \
        "" \
        "Run this again after every update — a new pidp11br loses its" \
        "file capabilities (cap_sys_nice, cap_net_raw, cap_net_admin)."
}

# --- mode: check -------------------------------------------------------------
CHECK_LINES=()
check_item() {  # $1 = text; green checkmark (or red cross with a 2nd arg 'bad')
    local mark="${GREEN}✓${RESET}"
    [ "${2:-ok}" = bad ] && mark="${RED}✗${RESET}"
    CHECK_LINES+=("$mark $1")
}
check_note() {
    CHECK_LINES+=("$1")
}

walk_check() {
    local miss ok=1 name link want
    CHECK_LINES=()
    step_begin 1 1 "Checking the installation (nothing is changed)"
    if [ ! -d "$PIDP_DIR" ]; then
        check_item "No PiDP-11 directory at $PIDP_DIR" bad
        finish_screen "${CHECK_LINES[@]}" "" "Not installed yet at $PIDP_DIR."
        return 0
    fi
    check_item "PiDP-11 directory: $PIDP_DIR"
    check_item "Owned by: $(stat -c '%U:%G' "$PIDP_DIR" 2>/dev/null || echo '?')"
    if git -c safe.directory="$PIDP_DIR" -C "$PIDP_DIR" rev-parse --show-toplevel >/dev/null 2>&1; then
        check_item "Git checkout: yes"
    else
        check_note "${YELLOW}Not a git checkout${RESET}"
    fi
    if [ -x "$BIN_REAL" ]; then
        check_item "Simulator binary: present"
    else
        check_item "Simulator binary: missing ($BIN_REAL)" bad; ok=0
    fi
    if [ -e "$BIN_REAL" ]; then
        miss="$(priv_missing_list)"
        if [ -z "$miss" ]; then check_item "Simulator privileges: set"
        else check_item "Simulator privileges missing: $miss" bad; ok=0; fi
    fi
    miss="$(pkg_missing $PKGS_RUN)"
    if [ -z "$miss" ]; then check_item "Runtime software: all present"
    else check_item "Runtime software missing: $miss" bad; ok=0; fi
    if getent group gpio >/dev/null 2>&1; then
        if id -nG "$(id -un)" | grep -qw gpio; then
            check_item "gpio group access: yes"
        else
            check_note "${YELLOW}gpio group access: no (log out and in after adding)${RESET}"
        fi
    fi
    for name in pdp11 pdp11control; do
        if [ "$name" = pdp11 ]; then want="$PIDP_DIR/etc/pdp.sh"
        else want="$PIDP_DIR/bin/pdp11control.sh"; fi
        link="/usr/local/bin/$name"
        if [ -L "$link" ] && [ "$(readlink -f "$link" 2>/dev/null)" = "$(readlink -f "$want" 2>/dev/null)" ]; then
            check_item "Command linked: $name"
        else
            check_item "Command not linked: $name" bad; ok=0
        fi
    done
    if [ -L "$HOME/pdp.sh" ]; then
        check_item "pdp.sh link in home: present"
    else
        check_note "${DIM}pdp.sh link in home: not set (optional)${RESET}"
    fi
    if [ -f "$HOME/.config/autostart/pdp11startup.desktop" ]; then
        check_item "Autostart: GUI .desktop set up"
    elif [ -f "$HOME/.profile" ] && grep -xFq "pdp11control start >/dev/null 2>&1; pdp11 # autostart" "$HOME/.profile"; then
        check_item "Autostart: .profile set up"
    elif [ -f "$HOME/.profile" ] && grep -xq "pdp11 # autostart" "$HOME/.profile"; then
        check_note "${YELLOW}Autostart: old .profile line — re-run ./install.sh --install to update${RESET}"
    else
        check_note "${YELLOW}Autostart: not set up${RESET}"
    fi
    if [ -s "$PIDP_DIR/systems/selections" ]; then
        check_item "Operating systems: selections present"
    else
        check_item "Operating systems: missing (systems/selections)" bad; ok=0
    fi
    if [ -s "$PIDP_DIR/systems/211bsd+/2.11BSD_rq.dsk" ] && [ -s "$PIDP_DIR/systems/211bsd+/boot.ini" ]; then
        check_note "${DIM}2.11BSD+ update: present (optional)${RESET}"
    else
        check_note "${YELLOW}2.11BSD+ update: not installed (optional)${RESET}"
    fi
    if [ -s "$PIDP_DIR/systems/rsx11bq/pidp.dsk" ] && [ -s "$PIDP_DIR/systems/rsx11bq/pidp.tap" ]; then
        check_note "${DIM}RSX-11MPlus update: present (optional)${RESET}"
    else
        check_note "${YELLOW}RSX-11MPlus update: not installed (optional)${RESET}"
    fi
    [ -f "$HOME/Desktop/vt52.desktop" ] && check_note "${DIM}Desktop extras: present${RESET}"
    if [ "$ok" = 1 ]; then
        finish_screen "${CHECK_LINES[@]}" "" "${GREEN}Ready.${RESET}"
    else
        finish_screen "${CHECK_LINES[@]}" "" "${YELLOW}Not ready yet — run:  ./install.sh --install${RESET}"
    fi
}

# --- intro -------------------------------------------------------------------
intro_screen() {
    if [ "$PLAIN" = 1 ]; then
        printf '\n\nPiDP-11 INSTALLER\n\n' >&3
        printf 'This prepares a Raspberry Pi to run the PiDP-11 (the PDP-11/70\n' >&3
        printf 'with its front panel).  It installs the software, sets the\n' >&3
        printf 'privileges, downloads the operating systems and optionally the\n' >&3
        printf 'autostart, VT-52 desktop and other extras.\n\n' >&3
        printf 'Please see github.com/obsolescence/pidp11 for details.\n\n' >&3
        if [ "$DRY" = 1 ]; then printf '*** DRY RUN — nothing will be installed or changed. ***\n\n' >&3; fi
        if [ -t 0 ]; then
            printf '[ Enter ] to continue\n' >&3
            read -r _ || exit 0
        fi
        printf '\n' >&3
        return
    fi
    ui_clear
    local w=62 hl pad ind=''
    hl="$(printf '%*s' "$w" '' )"; hl="${hl// /─}"
    if [ "$COLS" -ge 70 ]; then
        pad=$(( (COLS - w - 2) / 2 )); ind="$(printf '%*s' "$pad" '' )"
    fi
    boxrow() {
        local s="$1" pl pr
        if [ "${2:-l}" = c ]; then
            pl=$(( (w - ${#s}) / 2 )); pr=$(( w - pl - ${#s} ))
            printf '%*s%s%*s' "$pl" '' "$s" "$pr" ''
        else
            printf '%s%*s' "$s" "$(( w - ${#s} ))" ''
        fi
    }
    printf '\n\n%s┌%s┐\n' "$ind" "$hl" >&3
    printf '%s│%s│\n' "$ind" "$(boxrow '')" >&3
    printf '%s│%s│\n' "$ind" "$(boxrow 'PiDP-11 INSTALLER' c)" >&3
    printf '%s│%s│\n' "$ind" "$(boxrow '')" >&3
    printf '%s│%s│\n' "$ind" "$(boxrow '  Prepares a Raspberry Pi to run the PiDP-11:')" >&3
    printf '%s│%s│\n' "$ind" "$(boxrow '  front panel access, software, operating systems,')" >&3
    printf '%s│%s│\n' "$ind" "$(boxrow '  autostart, desktop extras.')" >&3
    printf '%s│%s│\n' "$ind" "$(boxrow '')" >&3
    printf '%s│%s│\n' "$ind" "$(boxrow '  github.com/obsolescence/pidp11')" >&3
    printf '%s│%s│\n' "$ind" "$(boxrow '')" >&3
    printf '%s│%s│\n' "$ind" "$(boxrow '[ Enter ] to continue' c)" >&3
    printf '%s│%s│\n' "$ind" "$(boxrow '')" >&3
    printf '%s└%s┘\n' "$ind" "$hl" >&3
    if [ "$DRY" = 1 ]; then
        printf '\n%s  *** DRY RUN — nothing will be installed or changed. ***%s\n' "$YELLOW" "$RESET" >&3
    fi
    if [ -t 0 ]; then
        printf '\n  Press Enter to continue... ' >&3
        read -r _ || exit 0
    fi
    printf '\n' >&3
}

# --- main --------------------------------------------------------------------
main() {
    if [ "$(id -u)" = "0" ]; then
        printf 'script must NOT be run as root — run it as the normal user and let sudo ask.\n' >&2
        exit 2
    fi
    case "$MODE" in
        check)      walk_check; exit 0 ;;
        privileges) intro_screen; walk_privileges; exit 0 ;;
        install)    intro_screen; walk_install; exit 0 ;;
    esac
    intro_screen
    local choice
    while :; do
        ui_clear
        if [ "$PLAIN" = 1 ]; then
            printf '\nPiDP-11 INSTALLER\n' >&3
        else
            printf '\n%sPiDP-11 INSTALLER%s\n' "$BOLD" "$RESET" >&3
        fi
        if [ "$DRY" = 1 ]; then
            printf '%s(dry run — nothing will be installed or changed)%s\n' "$DIM" "$RESET" >&3
        fi
        printf '\nWhat would you like to do?\n\n' >&3
        printf '  1) Install / update: everything the PiDP-11 needs\n' >&3
        printf '  2) Re-apply simulator privileges (after an update)\n' >&3
        printf '  3) Check the installation, change nothing\n' >&3
        printf '  4) Exit\n\n' >&3
        printf 'Choice [1-4]: ' >&3
        read -r choice || exit 0
        printf '\n' >&3
        case "$choice" in
            1) walk_install ;;
            2) walk_privileges ;;
            3) walk_check ;;
            4) ui_clear; printf '\n  Exiting — nothing else was changed.\n\n' >&3; exit 0 ;;
            *) printf '%s  Please enter 1, 2, 3 or 4.%s\n' "$YELLOW" "$RESET" >&3; sleep 1 ;;
        esac
    done
}

main "$@"
