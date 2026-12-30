#!/bin/bash
#
# pidp11-2-zoo.sh - make this PiDP-11 a host of an arpanet-zoo:
#   Unix V6 at ILLINOIS (the NOSC Network Unix NCP stack), or ELF at the
#   zoo's ELF host (IMP 49 host 1, BBN-ELF).
#
#   pidp11-2-zoo.sh                 interactive menu (set up, check, status, undo)
#   pidp11-2-zoo.sh unix6ncp        Unix V6, the zoo's ILLINOIS host
#   pidp11-2-zoo.sh elf             ELF, the zoo's ELF host
#   pidp11-2-zoo.sh --status        what is set up here and at the zoo
#   pidp11-2-zoo.sh --check         does the zoo link still match both sides
#   pidp11-2-zoo.sh --undo unix6ncp make that host the zoo's own again
#   pidp11-2-zoo.sh --dry-run ...   say what would be done, change nothing
#
# The zoo runs on another machine (reached over ssh); it is never started
# or stopped from here.  What it needs is: the host described as an external
# host at this Pi's IPv4 address (arpa external HOST ADDRESS), the IMP
# generated with that address (arpa gen, done by arpa external), and the IMP
# restarted so it sends to the Pi.  On the Pi: systems/<sys>/zoo-imp.do holds
# the simulator's attach line (att imp ... or att ii ..., the numbers taken
# from the zoo's arpa list --json) and the disk images are copied from the
# zoo's run/nodes/<id>/ directory.
#

set -u

SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
P=$(cd "$(dirname "$SELF")/.." && pwd)
STATE="$P/systems/zoo-state.json"
LOG="$P/systems/zoo.log"
DRY=0
W=""

# --- two-zone user interface (same style as the IMP installer) ---------------
# Top: Step N of M, a short checklist and the questions. Bottom: the technical
# log (the commands the script runs and their output). PLAIN=1 (automatic when
# stdout is not a terminal) gives the same information as plain lines.

GREEN=$'\033[32m'
YELLOW=$'\033[33m'
RED=$'\033[31m'
BOLD=$'\033[1m'
DIM=$'\033[2m'
RESET=$'\033[0m'
if [ ! -t 1 ]; then
    GREEN=  YELLOW=  RED=  BOLD=  DIM=  RESET=
fi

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

BOTTOM_H=8
_max_bottom=$((ROWS - 14))
[ "$BOTTOM_H" -gt "$_max_bottom" ] && BOTTOM_H="$_max_bottom"
[ "$BOTTOM_H" -lt 6 ] && PLAIN=1
SEP=$((ROWS - BOTTOM_H))
LOG_TOP=$((SEP + 1))
RULE="$(printf '%*s' 60 '' )"
RULE="${RULE// /-}"

LOG_ON=0
CLEANED=0
SUDO_OK=0
NO_FINISH_WAIT=0

log_line() {  # plain text to systems/zoo.log (without terminal escape codes)
    [ "$LOG_ON" = 1 ] || return 0
    printf '%s\n' "$1" | sed -E $'s/\x1b\\[[0-9;?]*[A-Za-z]//g' >>"$LOG" 2>/dev/null || true
}

at()       { printf '\033[%s;%sH' "$1" "$2" >&3; }
clr_line() { printf '\033[2K' >&3; }
ui_clear() { [ "$PLAIN" = 1 ] && return; printf '\033[r\033[2J\033[H' >&3; }
ui_region() { [ "$PLAIN" = 1 ] && return; printf '\033[%s;%sr' "$1" "$2" >&3; }

clip_line() {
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

wrap_into() {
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

BUF=()
emit() {  # one technical line: bottom log zone, and the plain transcript
    log_line "$1"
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
        [ -n "${STEP_TITLE:-}" ] && redraw_log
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

NEXT_ITEM=0
STEP_CUR=0
STEP_TOT=0
STEP_TITLE=""
declare -A STEP_AT=()

paint_header() {
    at 1 1; printf '%s%s%s' "$DIM" "$RULE" "$RESET" >&3
    at 2 1; printf '%sStep %s of %s — %s%s' "$BOLD" "$STEP_CUR" "$STEP_TOT" "$STEP_TITLE" "$RESET" >&3
    at 3 1; printf '%s%s%s' "$DIM" "$RULE" "$RESET" >&3
    at "$SEP" 1; printf '%s%s%s' "$DIM" "$RULE" "$RESET" >&3
}

step_begin() {  # $1 = current, $2 = total, $3 = title
    STEP_CUR=$1; STEP_TOT=$2; STEP_TITLE=$3
    STEP_AT=()
    NEXT_ITEM=5
    ui_clear
    log_line ""
    log_line "$RULE"
    log_line "Step $1 of $2 — $3"
    log_line "$RULE"
    log_line ""
    if [ "$PLAIN" = 1 ]; then
        printf '\n%s\nStep %s of %s — %s\n%s\n\n' "$RULE" "$1" "$2" "$3" "$RULE" >&3
    else
        paint_header
        ui_region "$LOG_TOP" "$ROWS"
        BUF=()
        at "$ROWS" 1
    fi
}

paint_line() {  # $1 = row, $2 = text
    local t
    if [ "$1" -ge "$SEP" ]; then emit "$2"; return; fi
    t="$(clip_line "$2")"
    at "$1" 1; clr_line; printf '%s' "$t" >&3
    STEP_AT[$1]="$t"
}

step_item() {  # $1 = text; 2nd arg 'bad' = red cross
    local mark="${GREEN}✓${RESET}" row=$NEXT_ITEM plain="✓ $1"
    [ "${2:-ok}" = bad ] && mark="${RED}✗${RESET}" && plain="✗ $1"
    log_line "  $plain"
    if [ "$PLAIN" = 1 ]; then
        printf '  %s %s\n' "$mark" "$1" >&3
    else
        paint_line "$row" "  $mark $1"
    fi
    NEXT_ITEM=$((NEXT_ITEM + 1))
}

step_note() {
    local row=$NEXT_ITEM
    log_line "  $1"
    if [ "$PLAIN" = 1 ]; then
        printf '  %s\n' "$1" >&3
    else
        paint_line "$row" "  $1"
    fi
    NEXT_ITEM=$((NEXT_ITEM + 1))
}

step_question() {
    local row=$NEXT_ITEM plain="$1"
    # strip the yellow colour marker for the plain transcript
    plain="${plain#"${YELLOW}"}"; plain="${plain%"${RESET}"}"
    log_line "  $plain"
    if [ "$PLAIN" = 1 ]; then
        printf '%s\n' "$1" >&3
    else
        paint_line "$row" "$1"
    fi
    NEXT_ITEM=$((NEXT_ITEM + 1))
}

step_hint() {  # $1 = message; waits only on an interactive terminal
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

repaint() {
    [ "$PLAIN" = 1 ] && return
    [ -n "${STEP_TITLE:-}" ] || return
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

use_plain_question() { # paint a question at the top and read the answer (TEXT [DEFAULT] [HINT])
    local text="$1" def="${2:-}" hint="${3:-}" prompt ans='' qrow=$NEXT_ITEM qshow="${1%%$'\n'*}"
    local line first=1
    while IFS= read -r line || [ -n "$line" ]; do
        if [ "$first" = 1 ]; then
            step_question "${YELLOW}? $line${RESET}"
            first=0
        else
            step_question "${YELLOW}$line${RESET}"
        fi
    done <<< "$text"
    if [ -n "$hint" ] && [ -n "$def" ]; then prompt="$hint [$def]: "
    elif [ -n "$hint" ]; then prompt="$hint: "
    elif [ -n "$def" ]; then prompt="[$def]: "
    else prompt="$text: "
    fi
    if [ "$PLAIN" = 1 ]; then
        printf '  %s' "$prompt" >&3
        read -r ans || ans=''
        printf '\n' >&3
    else
        at "$ROWS" 1; clr_line
        printf '%s%s%s' "$DIM" "$prompt" "$RESET" >&3
        read -r ans || ans=''
    fi
    REPLY="${ans:-$def}"
    log_line "  -> $REPLY"
    if [ "$PLAIN" = 1 ]; then
        printf '  -> %s\n' "$REPLY" >&3
    else
        paint_answered "$qrow" "$qshow" "$REPLY"
    fi
}

ui_confirm() {  # $1 = question, $2 = default y|n. 0 = yes
    local q="$1" d="${2:-n}" prompt ans qrow=$NEXT_ITEM yn
    if [ "$d" = y ]; then prompt='[Y/n]'; else prompt='[y/N]'; fi
    step_question "${YELLOW}? $q${RESET}"
    if [ "$PLAIN" = 1 ]; then
        printf '  %s: ' "$prompt" >&3
        read -r ans || ans=''
        printf '\n' >&3
    else
        at "$ROWS" 1; clr_line
        printf '%s%s: %s' "$DIM" "$prompt" "$RESET" >&3
        read -r ans || ans=''
    fi
    ans="${ans:-$d}"
    case "$ans" in
        [Yy]*) yn=yes ;;
        *)     yn=no ;;
    esac
    log_line "  -> $yn"
    if [ "$PLAIN" = 1 ]; then
        printf '  -> %s\n' "$yn" >&3
    else
        paint_answered "$qrow" "$q" "$yn"
    fi
    [ "$yn" = yes ]
}

ask() { # ask PROMPT [DEFAULT] [HINT] -> answer in $REPLY
    use_plain_question "$1" "${2:-}" "${3:-}"
}
ask_yn() { # ask_yn PROMPT [y|n] -> 0 for yes
    ui_confirm "$1" "${2:-y}"
}

finish_screen() {  # $@ = message lines
    ui_clear
    if [ "$PLAIN" = 1 ]; then
        printf '\n%s\n' "$RULE" >&3
        local ln
        for ln in "$@"; do printf '%s\n' "$(clip_line "  $ln")" >&3; done
        printf '%s\n\n' "$RULE" >&3
        return 0
    fi
    printf '\n%s\n\n' "$RULE" >&3
    local ln
    for ln in "$@"; do printf '%s\n' "$(clip_line "  $ln")" >&3; done
    printf '\n%s\n' "$RULE" >&3
    if [ -t 0 ] && [ "${NO_FINISH_WAIT:-0}" != 1 ]; then
        printf '\nPress Enter to continue... ' >&3
        read -r _ || true
    fi
    printf '\n' >&3
}

paint_answered() {  # row, question, answer: replace a top-zone question
    local row=$1 q=$2 a=$3
    [ "$PLAIN" = 1 ] && return 0
    [ "$row" -ge "$SEP" ] && return 0
    paint_line "$row" "  ${GREEN}✓${RESET} $q -> $a"
}

fail_exit() {  # stop with the error visible and the screen restored
    cleanup
    printf '\n%s✗ %s%s\n\n' "$RED" "$1" "$RESET" >&3
    printf '%sNothing was changed (or the change was refused above).%s\n\n' "$DIM" "$RESET" >&3
    exit 1
}
die() { fail_exit "$*"; }

cleanup() {
    [ "$CLEANED" = 1 ] && return 0
    CLEANED=1
    [ -n "${CTL:-}" ] && [ -n "${target:-}" ] && ssh -o "ControlPath=$CTL" -O exit "$target" >/dev/null 2>&1
    [ -n "$W" ] && rm -rf "$W"
    if [ "$PLAIN" = 0 ]; then printf '\033[r\033[?7h%s\n' "$RESET" >&3; fi
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT TERM
[ "$PLAIN" = 0 ] && printf '\033[?7l' >&3

say() { emit "$*"; }
step() { emit ""; emit "== $*"; }

require_tools() { # require_tools CMD...
    local miss='' c
    for c in "$@"; do command -v "$c" >/dev/null 2>&1 || miss="$miss $c"; done
    [ -z "$miss" ] || die "needed command(s) not found:$miss - install them first"
}

usage() {
    sed -n '3,22p' "$SELF" | sed 's/^# \{0,1\}//'
    printf '\nSystems set up here (systems/*/zoo.conf): %s\n' "$(list_systems | tr '\n' ' ' | sed 's/ $//')"
    printf 'The zoo and this PiDP-11 must reach each other over UDP: the same local network,\n'
    printf 'or a VPN such as Tailscale.  Over the open internet that needs port forwarding\n'
    printf 'and is not something this script sets up.\n'
}

jget() { # jget FILE dotted.key -> value (empty when null/missing)
    [ -f "$1" ] || return 0
    python3 - "$1" "$2" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(0)
for k in sys.argv[2].split('.'):
    if k == '':
        continue
    if isinstance(d, list):
        try:
            d = d[int(k)]
        except Exception:
            sys.exit(0)
    elif isinstance(d, dict):
        if k not in d:
            sys.exit(0)
        d = d[k]
    else:
        sys.exit(0)
if d is None:
    print('')
elif isinstance(d, bool):
    print('true' if d else 'false')
elif isinstance(d, (dict, list)):
    print(json.dumps(d))
else:
    print(d)
PY
}

idx_of_host() { # idx_of_host FILE NAME -> index in FILE's "hosts" or nothing
    [ -f "$1" ] || return 0
    python3 - "$1" "$2" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(0)
want = sys.argv[2].upper()
for i, h in enumerate(d.get('hosts') or []):
    names = [h.get('name', ''), h.get('id', '')]
    names += [str(x) for x in (h.get('aliases') or []) + (h.get('nicknames') or [])]
    if any(str(x).upper() == want for x in names):
        print(i)
        break
PY
}

is_ipv4() {
    case "$1" in ''|*[!0-9.]*) return 1;; esac
    local IFS=. n
    set -- $1
    [ $# -eq 4 ] || return 1
    for n in "$@"; do
        [ -n "$n" ] || return 1
        [ "$n" -ge 0 ] 2>/dev/null || return 1
        [ "$n" -le 255 ] || return 1
    done
    return 0
}

conf_get() { # conf_get SYS KEY
    sed -n "s/^$2=//p" "$P/systems/$1/zoo.conf" 2>/dev/null | head -1
}

list_systems() {
    local d s num
    for d in "$P"/systems/*/zoo.conf; do
        [ -f "$d" ] || continue
        s=$(basename "$(dirname "$d")")
        num=$(awk -v s="$s" '$2 == s {print $1; exit}' "$P/systems/selections" 2>/dev/null)
        printf '%s\t%s\n' "${num:-zzzz}" "$s"
    done | sort | cut -f2
}

resolve_sys() { # resolve_sys NAME-OR-HOST -> system directory name
    local want=${1,,} s h
    for s in $(list_systems); do
        h=$(conf_get "$s" host)
        if [ "$want" = "${s,,}" ] || [ "$want" = "${h,,}" ]; then printf '%s' "$s"; return 0; fi
    done
    return 1
}

state_edit() { # state_edit OP ARGS... (see the python below)
    python3 - "$STATE" "$@" <<'PY'
import json, os, sys, datetime
p, op, args = sys.argv[1], sys.argv[2], sys.argv[3:]
d = {}
if os.path.exists(p):
    try:
        d = json.load(open(p))
    except Exception:
        d = {}
now = datetime.datetime.now().strftime('%Y-%m-%dT%H:%M:%S')

def save():
    os.makedirs(os.path.dirname(p), exist_ok=True)
    tmp = p + '.tmp'
    with open(tmp, 'w') as f:
        json.dump(d, f, indent=1)
        f.write('\n')
    os.replace(tmp, p)

if op == 'ssh':
    d.setdefault('ssh', {}).update({'target': args[0], 'path': args[1]})
    save()
elif op == 'image':                       # image SYS file sha256 release
    sysname, file, sha, rel = args[:4]
    d.setdefault('images', {})[sysname] = {'file': file, 'sha256': sha, 'release': rel, 'when': now}
    save()
elif op == 'system':                      # system SYS ext.json PROFILE MYADDR [LINE]
    sysname, exts, profile, myaddr = args[:4]
    overline = args[4] if len(args) > 4 else None
    try:
        s = json.load(open(exts))
    except Exception:
        s = {}
    octals = str(s.get('octal') or '').lstrip('0') or str(s.get('octal') or '')
    e = {'host': s.get('host'), 'id': s.get('id'), 'octal': octals,
         'imp': s.get('imp'), 'hi': s.get('hi'),
         'host_port': s.get('host_port'), 'imp_port': s.get('imp_port'),
         'my_address': myaddr, 'link_address': s.get('link_address'),
         'imp_address': s.get('imp_address'), 'imp_address_from': s.get('imp_address_from'),
         'line': overline if overline is not None else s.get('simh'), 'profile': profile, 'when': now,
         'old_telnet': s.get('old_telnet'), 'imp_options': s.get('imp_options'),
         'native_cage': s.get('native_cage')}
    d.setdefault('systems', {})[sysname] = e
    save()
elif op == 'delsystem':
    (d.get('systems') or {}).pop(args[0], None)
    if not d.get('systems'):
        d.pop('systems', None)
    save()
else:
    sys.exit('state_edit: unknown op ' + op)
PY
}

zssh() { ssh -n "${SSHOPTS[@]}" "$target" "$@"; }

zjson() { # zjson OUT SUBCOMMAND... -> arpa SUBCOMMAND on the zoo, JSON in OUT
    local out=$1 l; shift
    if ! zssh "cd $zpath && ./arpa $*" > "$out" 2> "$out.err"; then
        emit "the zoo command failed: arpa $*"
        while IFS= read -r l; do emit "$l"; done < "$out.err"
        die "cannot continue without the zoo"
    fi
}

zoo_stale_sources() { # names of zoo sources whose build is older than their recipe
    local code b64
    code='import sys, os
sys.path.insert(0, "lib")
import arpazoo as Z
try:
    net = Z.Net()
except Exception:
    sys.exit(0)
stale = []
for name, s in net.sources.items():
    try:
        cur = Z.recipe_id(s)
    except Exception:
        continue
    p = os.path.join("run/ext", name, ".arpa-recipe")
    if not os.path.exists(p):
        continue
    if open(p).read().strip() != cur:
        stale.append(name)
print(",".join(stale))'
    b64=$(printf '%s' "$code" | base64 -w0)
    zssh "cd $zpath && printf %s $b64 | base64 -d | python3 -" 2>/dev/null || true
}

ZOO_STALE=''
zoo_build_check() { # zoo_build_check [ask|warn] -> 1 when user declines to go on
    local mode=${1:-warn}
    ZOO_STALE=$(zoo_stale_sources)
    [ -n "$ZOO_STALE" ] || return 0
    step_note "${YELLOW}The zoo's compiled simulators are older than its sources.${RESET}"
    step_note "On the zoo run: cd $zpath && ./arpa build"
    step_note "${DIM}(then its IMPs use the new ones; old ones leave hosts off the net)${RESET}"
    emit "stale zoo sources: $ZOO_STALE"
    if [ "$mode" = ask ]; then
        if [ "$DRY" = 1 ]; then
            emit "[dry-run] would ask whether to continue anyway"
        elif ! ask_yn "Continue anyway with the zoo's old simulators?" n; then
            emit "update the zoo first (cd $zpath && ./arpa build), then run this again"
            return 1
        fi
    fi
    return 0
}

PRIV_MISSING=''
priv_missing() { # finds the simulator binary without its capabilities
    local real caps miss=''
    real=$(readlink -f "$P/bin/pidp11br" 2>/dev/null || echo "$P/bin/pidp11br")
    [ -e "$real" ] || { PRIV_MISSING=''; return 0; }
    if command -v getcap >/dev/null 2>&1; then
        caps=$(getcap "$real" 2>/dev/null || true)
        for c in cap_sys_nice cap_net_raw cap_net_admin; do
            printf '%s' "$caps" | grep -qw "$c" || miss="pidp11br"
        done
    fi
    PRIV_MISSING=$miss
    [ -z "$PRIV_MISSING" ]
}

admin_access_screen() {
    if [ "$PLAIN" = 1 ]; then
        printf '\n== Administrator access ==\n' >&3
        printf '  Restoring the simulator privileges needs admin rights (sudo).\n' >&3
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
    printf '  Restoring the simulator privileges needs admin rights (sudo).\n' >&3
    printf '  sudo will ask for your password ONCE.\n\n' >&3
    if [ -t 0 ]; then
        printf '  Press Enter, then type your password when sudo asks.\n\n' >&3
        read -r _ || true
    fi
    printf '\n' >&3
}

ensure_sudo() {
    [ "$SUDO_OK" = 1 ] && return 0
    if [ "$DRY" = 1 ]; then
        emit "(dry run — sudo would ask for your password once, at this point)"
        SUDO_OK=1
        return 0
    fi
    if sudo -n true 2>/dev/null; then
        SUDO_OK=1
        emit "admin rights already available (sudo wants no password)"
        return 0
    fi
    admin_access_screen
    if sudo -v; then
        SUDO_OK=1
        repaint
        emit "admin rights ok — password cached for this session"
    else
        die "sudo failed — restoring the simulator privileges needs administrator rights"
    fi
}

priv_offer() { # warnings and, when asked, restores the pidp11br capabilities (sudo)
    if priv_missing; then
        step_item "Simulator privileges: OK"
        return 0
    fi
    step_note "${YELLOW}The simulator binaries have lost their front-panel privileges.${RESET}"
    emit "missing on: $PRIV_MISSING"
    emit "a git update replaces the binary file and drops its capabilities;"
    emit "the front panel needs them (run install/install.sh to restore them permanently)."
    if [ "$DRY" = 1 ]; then
        emit "[dry-run] would offer to restore them (sudo setcap cap_sys_nice,cap_net_raw,cap_net_admin+ep)"
        return 0
    fi
    if ask_yn "Restore the simulator privileges now (sudo)?" y; then
        local f b real seen=""
        ensure_sudo
        for f in $PRIV_MISSING; do
            b="$P/bin/$f"; real=$(readlink -f "$b")
            case " $seen " in *" $real "*) continue ;; esac
            seen="$seen $real"
            emit "\$ sudo -n setcap cap_sys_nice,cap_net_raw,cap_net_admin+ep $real"
            sudo -n setcap cap_sys_nice,cap_net_raw,cap_net_admin+ep "$real" || die "sudo setcap $real failed"
            sudo -n -v 2>/dev/null || true
        done
        if priv_missing; then
            step_item "Simulator privileges restored"
        else
            step_item "Simulator privileges still missing: $PRIV_MISSING" bad
            step_note "run install/install.sh later to fix that"
        fi
    else
        step_note "${YELLOW}Not restored — the front panel may stay dark.${RESET}"
    fi
}

connect_zoo() { # connect_zoo [auto]
    local mode=${1:-ask} saved_t='' saved_p='' t pth
    if [ -f "$STATE" ]; then
        saved_t=$(jget "$STATE" ssh.target)
        saved_p=$(jget "$STATE" ssh.path)
    fi
    if [ "$mode" = auto ] && [ -n "$saved_t" ]; then
        t=$saved_t; pth=${saved_p:-~/arpanet-zoo}
    else
        step_note "${DIM}The zoo runs on another machine; this Pi talks to it over ssh.${RESET}"
        step_note "${DIM}The zoo is not started or stopped from here.${RESET}"
        ask "SSH login on the zoo server (user@host)" "${saved_t:-}" "user@host"
        t=$REPLY
        ask "arpanet-zoo directory on that server" "${saved_p:-~/arpanet-zoo}" "directory"
        pth=$REPLY
    fi
    [ -n "$t" ] || die "no ssh login given"
    [ -n "$pth" ] || die "no zoo directory given"
    target=$t; zpath=$pth
    CTL="${TMPDIR:-/tmp}/pidp11-zoo-ssh.$$"
    SSHOPTS=(-o ControlMaster=auto -o "ControlPath=$CTL" -o ControlPersist=300
             -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new)
    emit "connecting to $target (ssh asks for its password if it needs one)..."
    [ "$PLAIN" = 0 ] && at "$ROWS" 1
    local zerr zline
    if ! zerr=$(zssh true 2>&1 >/dev/null); then
        zline=$(printf '%s\n' "$zerr" | grep -v '^Warning: Permanently added' | tail -n 1)
        local -a msg=("${RED}Could not connect to the zoo server at $target.${RESET}" "")
        [ -z "$zline" ] || msg+=("${DIM}ssh said: $zline${RESET}" "")
        msg+=("The zoo runs on another machine; this script reaches it over ssh." \
              "Nothing was set up." \
              "" \
              "Check that:" \
              "  - this PiDP-11 can reach the zoo server (same local network," \
              "    or a VPN such as Tailscale)" \
              "  - the login name and server name are right: ssh $target" \
              "  - ssh is running on the zoo server and accepts the login" \
              "" \
              "Then run pidp11-2-zoo.sh again.")
        finish_screen "${msg[@]}"
        exit 1
    fi
    if ! zssh "cd $zpath && [ -x ./arpa ]" >/dev/null 2>&1; then
        die "$target: no arpanet-zoo at $zpath (there is no ./arpa there)"
    fi
    if ! zssh "cd $zpath && ./arpa external --help >/dev/null 2>&1"; then
        die "$target:$zpath: this arpanet-zoo has no 'arpa external' - it is older than the external-host support. On the zoo: git pull && ./arpa build, restart its nodes; see its README 'A real machine as a host'"
    fi
    repaint
    step_item "Connected to $target: arpanet-zoo at $zpath"
    [ "$DRY" = 1 ] || state_edit ssh "$target" "$zpath"
}

get_zoo() {
    zjson "$W/profiles.json" profiles --json
    zjson "$W/list.json" list --json
    zjson "$W/status.json" status --json
    profile=$(jget "$W/profiles.json" current)
    [ -n "$profile" ] || profile='?'
}

detect_myaddr() {   # sets route_src, ssh_client, MYADDR_DETECTED
    local zh="${target#*@}" zhip r s ipbin
    ipbin=$(command -v ip 2>/dev/null || echo /usr/sbin/ip)
    # the target may be a host name (an ssh alias, MagicDNS): ip wants an address
    zhip=$(getent ahostsv4 "$zh" 2>/dev/null | awk 'NR==1 {print $1}')
    [ -n "$zhip" ] || zhip=$zh
    r=$("$ipbin" -4 route get "$zhip" 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -1)
    s=$(zssh 'echo $SSH_CLIENT' 2>/dev/null | awk '{print $1}')
    route_src=$r; ssh_client=$s
    if [ -n "$r" ] && [ "$r" != 127.0.0.1 ] && is_ipv4 "$r"; then MYADDR_DETECTED=$r
    elif [ -n "$s" ] && [ "$s" != 127.0.0.1 ] && is_ipv4 "$s"; then MYADDR_DETECTED=$s
    else MYADDR_DETECTED=$(hostname -I 2>/dev/null | awk '$1 ~ /^[0-9]+\./ {print $1; exit}')
    fi
}

status_state() { # status_state HOSTNAME
    local i
    i=$(idx_of_host "$W/status.json" "$1")
    [ -n "$i" ] && jget "$W/status.json" "hosts.$i.state"
}
status_pid() {
    local i
    i=$(idx_of_host "$W/status.json" "$1")
    [ -n "$i" ] && jget "$W/status.json" "hosts.$i.pid"
}
status_evidence() {
    local i
    i=$(idx_of_host "$W/status.json" "$1")
    [ -n "$i" ] || return 0
    python3 - "$W/status.json" "$i" <<'PY'
import json, sys
try:
    h = json.load(open(sys.argv[1]))['hosts'][int(sys.argv[2])]
except Exception:
    sys.exit(0)
ev = h.get('evidence') or []
print('; '.join(str(x) for x in ev[:2]))
PY
}

host_info() { # host_info HOSTNAME -> one line for the menu
    local h=$1 i cfg seg ext la st
    i=$(idx_of_host "$W/list.json" "$h")
    if [ -z "$i" ]; then printf 'not in the zoo profile %s' "$profile"; return; fi
    cfg=$(jget "$W/list.json" "hosts.$i.config")
    seg=$(jget "$W/list.json" "hosts.$i.segment")
    ext=$(jget "$W/list.json" "hosts.$i.external")
    la=$(jget "$W/list.json" "hosts.$i.link_address")
    st=$(status_state "$h"); [ -n "$st" ] || st='?'
    if [ "$ext" = true ]; then
        if [ "$la" = "${MYADDR:-}" ]; then printf 'external at this Pi (%s), state %s' "$la" "$st"
        else printf 'external at %s (another machine), state %s' "$la" "$st"; fi
    elif [ -n "$seg" ]; then printf 'foreign (segment %s)' "$seg"
    elif [ "$cfg" != active ]; then printf '%s in profile %s' "$cfg" "$profile"
    else printf 'simulated on the zoo, state %s' "$st"; fi
}

ensure_zoo_host_stopped() { # ensure_zoo_host_stopped HOST WHY (uses $W, asks, stops it there)
    local host=$1 why=$2 sidx spid
    sidx=$(idx_of_host "$W/status.json" "$host")
    spid=''; [ -n "$sidx" ] && spid=$(jget "$W/status.json" "hosts.$sidx.pid")
    [ -z "$spid" ] && return 0
    step_note "$host is running on the zoo (pid $spid): $why"
    ask_yn "Stop $host on the zoo now (arpa down $host)?" y || die "stop $host on the zoo first (arpa down $host), then run this again"
    emit "zoo: arpa down $host"
    zssh "cd $zpath && ./arpa down $host" >/dev/null 2>&1 || die "arpa down $host failed on the zoo"
    sleep 2
    zjson "$W/status.json" status --json
    spid=$(status_pid "$host")
    [ -z "$spid" ] || die "$host did not stop on the zoo: check 'arpa status' there"
    step_item "$host stopped on the zoo"
}

sync_images() { # sync_images SYS HOST LIST-INDEX - the zoo's disk image for SYS
    local sys=$1 host=$2 idx=$3 dir="$P/systems/$sys"
    local img id zdir zsha zsize lsha dst free_kb stage

    img=$(conf_get "$sys" images)
    [ -n "$img" ] || { step_note "${YELLOW}no images= in systems/$sys/zoo.conf, nothing to sync${RESET}"; return 0; }
    dst="$dir/$(basename "$img")"
    id=$(jget "$W/list.json" "hosts.$idx.id")
    [ -n "$id" ] || die "the zoo's arpa list --json gives no id for $host"
    zdir="$zpath/run/nodes/$id"

    zsize=$(zssh "cd $zdir && stat -c '%s' '$img'" 2>/dev/null)
    case "$zsize" in ''|*[!0-9]*) die "the zoo has no $zdir/$img to copy for $host" ;; esac
    zsha=$(zssh "cd $zdir && sha256sum '$img'" 2>/dev/null | awk '{print $1}')
    [ -n "$zsha" ] || die "cannot read the checksum of $zdir/$img on the zoo"

    if [ -s "$dst" ]; then
        lsha=$(sha256sum "$dst" | awk '{print $1}')
        if [ "$lsha" = "$zsha" ]; then
            step_item "Disk image: $sys is up to date with the zoo"
            return 0
        fi
        step_note "The zoo's $img differs from the one on this Pi"
        emit "zoo:     $zsize bytes, sha256 ${zsha:0:16}..."
        emit "this Pi: $(stat -c %s "$dst") bytes, sha256 ${lsha:0:16}..."
        if [ "$DRY" = 1 ]; then emit "[dry-run] would ask whether to replace the disk image from the zoo"; return 0; fi
        if ! ask_yn "Replace this Pi's $sys disk image with the zoo's copy?" n; then
            step_item "Keeping the disk image already on this Pi"
            return 0
        fi
    else
        step_note "disk image missing on this Pi <to run $host>: $dst"
        if [ "$DRY" = 1 ]; then emit "[dry-run] would copy $zdir/$img from the zoo"; return 0; fi
    fi

    # the host must be stopped on the zoo while its disk is copied
    ensure_zoo_host_stopped "$host" "its disk is only copied while it is stopped."
    # (the checksum read above was taken while the host still ran: its disk can
    # change when it is stopped -- Unix V6 syncs its buffers at the stop --
    # so read it again now that the disk is quiet)
    zsha=$(zssh "cd $zdir && sha256sum '$img'" 2>/dev/null | awk '{print $1}')
    [ -n "$zsha" ] || die "cannot read the checksum of $zdir/$img on the zoo"

    free_kb=$(df -Pk "$dir" | awk 'NR==2 {print $4}')
    if [ "${free_kb:-0}" -lt $(( (zsize + 1023) / 1024 + 20480 )) ]; then
        die "not enough free space for $img in $dir: need about $(( (zsize + 1048575) / 1048576 )) MB, $(( free_kb / 1024 )) MB free"
    fi

    stage="$dir/.zoo-staging"
    rm -rf "$stage"; mkdir -p "$stage" || die "cannot create $stage"
    step_note "Copying $img from the zoo ($(( (zsize + 1048575) / 1048576 )) MB); see the log below"
    emit "  scp $zdir/$img"
    if ! scp -q -o "ControlPath=$CTL" "$target:$zdir/$img" "$stage/$(basename "$img")"; then
        rm -rf "$stage"
        die "copy of $img failed; the disk image on this Pi is untouched"
    fi
    lsha=$(sha256sum "$stage/$(basename "$img")" | awk '{print $1}')
    if [ "$lsha" != "$zsha" ]; then
        rm -rf "$stage"
        die "checksum mismatch for $img ($lsha, wanted $zsha); the disk image on this Pi is untouched"
    fi
    emit "checksum: matches the zoo's sha256 ${zsha:0:16}..."
    if [ -e "$dst" ]; then
        if ask_yn "Keep the old disk image as a backup in systems/$sys.bak-$TODAY/?" n; then
            mkdir -p "$P/systems/$sys.bak-$TODAY"
            mv "$dst" "$P/systems/$sys.bak-$TODAY/$(basename "$img")"
            step_note "Old disk image kept in systems/$sys.bak-$TODAY/"
        else
            rm -f "$dst"
            step_note "Old disk image replaced"
        fi
    fi
    mv "$stage/$(basename "$img")" "$dst" || die "could not move the new disk image into $dir"
    rmdir "$stage"
    state_edit image "$sys" "$img" "$zsha" "zoo"
    step_item "Disk image: $sys now has the zoo's copy"
}

restart_imp() { # restart_imp IMP TAKE-HOST-NAME
    local imp=$1 targ=$2
    cp -f "$W/status.json" "$W/status_before.json" 2>/dev/null || true
    say "zoo: arpa down imp$imp"
    zssh "cd $zpath && ./arpa down imp$imp" >/dev/null 2>&1 || say "note: arpa down imp$imp failed (already down?)"
    say "zoo: arpa up imp$imp"
    zssh "cd $zpath && ./arpa up imp$imp" >/dev/null 2>&1 || die "arpa up imp$imp failed on the zoo"
    sleep 5
    zjson "$W/status.json" status --json
    while IFS= read -r l; do emit "$l"; done < <(python3 - "$W/status.json" "$imp" "$targ" <<'PY'
import json, sys
st = json.load(open(sys.argv[1])); imp = int(sys.argv[2]); tgt = sys.argv[3].upper()
out = []
for h in (st.get('hosts') or []):
    if (h.get('address') or {}).get('imp') == imp and str(h.get('name', '')).upper() != tgt:
        out.append('%s %s' % (h.get('name'), h.get('state')))
if out:
    print('Other hosts on IMP %d right now: %s' % (imp, ', '.join(out)))
PY
)
    emit "Please note: after an IMP restart its hosts go off the net for a moment and come"
    emit "back by themselves.  No need to restart them."
}

finish_next_steps() { # finish_next_steps SYS
    local sys=$1 num host
    num=$(awk -v s="$sys" '$2 == s {print $1; exit}' "$P/systems/selections" 2>/dev/null)
    host=$(conf_get "$sys" host)
    local lines=()
    lines+=("${GREEN}Ready: $sys is now a host of the zoo.${RESET}")
    lines+=("")
    if [ -n "$num" ]; then
        lines+=("Boot it on this PiDP-11:  pdp11control start $num")
        lines+=("(or selection $num on the front panel)")
    else
        lines+=("Boot it with its selection number on the front panel")
    fi
    lines+=("The boot script attaches the zoo link (zoo-imp.do) before it starts the machine.")
    lines+=("The zoo shows $host up when its IMP sees the host ready.")
    finish_screen "${lines[@]}"
}

do_configure() {
    local want_sys=${1:-} sys='' host oct zoct idx seg cfg ext la imp
    local s h o num ans line hi hp ip impaddr ipfrom cmd
    local others o

    require_tools ssh scp python3 sha256sum
    if [ "$(id -u)" = 0 ]; then die "run this as the user who owns /opt/pidp11, not as root"; fi
    if [ -z "$(list_systems)" ]; then die "no systems/*/zoo.conf found under $P"; fi
    if [ -n "$want_sys" ]; then
        sys=$(resolve_sys "$want_sys") || die "unknown system '$want_sys' (known: $(list_systems | tr '\n' ' '))"
    fi

    local running
    running=$(ps -eo comm= | grep -Ex 'pidp11br' | head -1)
    [ -z "$running" ] || die "the PiDP-11 is running ($running): stop it first (pdp11control stop); to look without changing anything use --status or --check"

    [ -n "$W" ] && { rm -rf "$W"; W=""; }
    W=$(mktemp -d "${TMPDIR:-/tmp}/pidp11-zoo.XXXXXX") || die "cannot make a temporary directory"
    LOG_ON=1; STEP_TITLE=""; BUF=()
    emit "pidp11-2-zoo.sh  $TODAY  (transcript: $LOG)"

    # 1 ---------------------------------------------------- connect to zoo
    step_begin 1 5 "Getting ready"
    priv_offer
    connect_zoo ask
    if ! zoo_build_check ask; then
        finish_screen "${YELLOW}Stopped: update the zoo first.${RESET}" \
            "On the zoo: cd ~/arpanet-zoo && ./arpa build" \
            "Then run this script again."
        return 0
    fi
    get_zoo
    step_item "Zoo profile: $profile"

    # 2 ----------------------------------------------------- choose host
    step_begin 2 5 "Choosing the host"
    detect_myaddr
    if [ -n "${route_src:-}" ] && [ "$route_src" != "${ssh_client:-}" ]; then
        emit "this Pi reaches the zoo from $route_src; ssh shows this Pi as ${ssh_client:-?}"
    elif [ -n "${route_src:-}" ]; then
        emit "this Pi reaches the zoo from $route_src"
    elif [ -n "${ssh_client:-}" ]; then
        emit "ssh shows this Pi as $ssh_client"
    else
        emit "this Pi's address is ${MYADDR_DETECTED:-?} (from hostname -I)"
    fi
    ask $'IPv4 address the zoo should send IMP traffic to\n(Hit return for detected default)' "${MYADDR_DETECTED:-}" "IPv4 address"
    MYADDR=$REPLY
    is_ipv4 "$MYADDR" || die "'$MYADDR' is not an IPv4 address"
    step_item "This PiDP-11's address: $MYADDR"
    if [ -n "${ssh_client:-}" ] && [ "$ssh_client" != 127.0.0.1 ] && [ "$ssh_client" != "$MYADDR" ]; then
        emit "note: ssh comes from $ssh_client, the zoo will be told to send to $MYADDR"
    fi

    if [ -z "$sys" ]; then
        step_note "Which host should this PiDP-11 be? (zoo profile: $profile)"
        while :; do
            num=0
            for s in $(list_systems); do
                num=$((num + 1))
                h=$(conf_get "$s" host); o=$(conf_get "$s" octal)
                step_note "$num) $s — $h ($o): $(host_info "$h")"
            done
            ask "Number or name" "" "host number or name"
            ans=$REPLY
            case "$ans" in
                '') die "no host chosen" ;;
                *[!0-9]*) sys=$(resolve_sys "$ans") || { step_note "${YELLOW}not a known system: $ans${RESET}"; continue; } ;;
                *) [ "$ans" -ge 1 ] && [ "$ans" -le "$num" ] || { step_note "${YELLOW}choose 1..$num${RESET}"; continue; }
                   s=$(list_systems | sed -n "${ans}p"); sys=$s ;;
            esac
            [ -n "$sys" ] && break
        done
    fi

    host=$(conf_get "$sys" host); oct=$(conf_get "$sys" octal)
    [ -n "$host" ] || die "systems/$sys/zoo.conf has no host="
    step_item "This PiDP-11 will be $host ($(printf '0%s' "$oct"))"

    idx=$(idx_of_host "$W/list.json" "$host")
    if [ -z "$idx" ]; then
        die "the zoo's profile '$profile' has no host $host (arpa list on the zoo); choose another host or another profile there"
    fi
    seg=$(jget "$W/list.json" "hosts.$idx.segment")
    [ -z "$seg" ] || die "$host belongs to segment $seg in profile '$profile': not ours to make external"
    cfg=$(jget "$W/list.json" "hosts.$idx.config")
    [ "$cfg" = active ] || die "$host is '$cfg' in profile '$profile': only an active host can be external (on the zoo: arpa use ...)"
    zoct=$(jget "$W/list.json" "hosts.$idx.address.octal")
    if [ -n "$oct" ] && [ -n "$zoct" ] && [ "$oct" != "$zoct" ]; then
        die "systems/$sys/zoo.conf says octal $oct but the zoo's $host is octal $zoct: fix zoo.conf first"
    fi

    ext=$(jget "$W/list.json" "hosts.$idx.external")
    la=$(jget "$W/list.json" "hosts.$idx.link_address")
    if [ "$ext" = true ] && [ -n "$la" ] && [ "$la" != "$MYADDR" ]; then
        step_note "$host is already an external host at $la (another machine)."
        if ! ask_yn "Point it at this PiDP-11 ($MYADDR) instead?" n; then
            finish_screen "Left the zoo unchanged." ""
            return 0
        fi
    fi

    others=$(python3 - "$STATE" "$sys" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    d = {}
for one, e in (d.get('systems') or {}).items():
    if one != sys.argv[2]:
        print('%s:%s' % (one, e.get('host') or '?'))
PY
)
    if [ -n "$others" ]; then
        step_note "Also set up at this PiDP-11: $(printf '%s' "$others" | sed 's/:/ (/; s/$/)/' | tr '\n' ' ')"
        step_note "${DIM}(one host can be booted at a time; the zoo shows the others down)${RESET}"
        if ! ask_yn "Keep them set up too?" y; then
            emit "release them first, then run this again:"
            for o in $others; do emit "  pidp11-2-zoo.sh --undo ${o%%:*}"; done
            finish_screen "Left everything unchanged."
            return 0
        fi
    fi

    # 3 -------------------------------------------------------------- plan
    imp=$(jget "$W/list.json" "hosts.$idx.address.imp")
    step_begin 3 5 "Plan"
    step_note "- Copy $host's disk images from the zoo to this Pi"
    step_note "- Tell the zoo to send $host's traffic to this PiDP-11 ($MYADDR)"
    step_note "- Restart IMP ${imp:-?} there: its other hosts return in about two minutes"
    step_note "Type y to go ahead."
    if [ "$DRY" = 0 ]; then
        if ! ask_yn "Go ahead?" y; then
            finish_screen "Left everything unchanged."
            return 0
        fi
    fi

    # 4 ------------------------------------------------------- disk images
    step_begin 4 5 "Disk images"
    sync_images "$sys" "$host" "$idx"

    if [ "$DRY" = 1 ]; then
        step_begin 5 5 "Setting up the zoo link"
        emit "[dry-run] would make $host ($(printf '0%s' "$oct")) external at $MYADDR on the zoo:"
        emit "  zoo: arpa external $host $MYADDR $( [ "$(conf_get "$sys" old_telnet)" = yes ] && echo '--old-telnet ' )--json"
        emit "  zoo: restart IMP from the zoo's response (only that IMP; its hosts)"
        emit "  Pi:  write systems/$sys/zoo-imp.do (the attach line from the zoo)"
        finish_screen "${YELLOW}[dry-run] nothing was changed.${RESET}" \
            "Would set up $host ($(printf '0%s' "$oct")) at $MYADDR on the zoo." \
            "See the lines above for the exact commands."
        return 0
    fi

    # 5 ----------------------------------------------------- zoo link
    step_begin 5 5 "Setting up the zoo link"
    ensure_zoo_host_stopped "$host" "arpa external wants a host that is stopped there."

    cmd="external $host $MYADDR"
    [ "$(conf_get "$sys" old_telnet)" = yes ] && cmd="$cmd --old-telnet"
    [ -n "${IMPADDR_OPT:-}" ] && cmd="$cmd --imp-address $IMPADDR_OPT"
    cmd="$cmd --json"
    emit "zoo: ./arpa $cmd"
    if ! zssh "cd $zpath && ./arpa $cmd" > "$W/ext.json" 2> "$W/ext.err"; then
        while IFS= read -r line; do emit "$line"; done < "$W/ext.err"
        die "the zoo refused 'arpa $cmd' (see above); nothing on this Pi was changed"
    fi
    imp=$(jget "$W/ext.json" imp); hi=$(jget "$W/ext.json" hi)
    hp=$(jget "$W/ext.json" host_port); ip=$(jget "$W/ext.json" imp_port)
    impaddr=$(jget "$W/ext.json" imp_address); ipfrom=$(jget "$W/ext.json" imp_address_from)
    [ -n "$hp" ] && [ -n "$ip" ] && [ -n "$impaddr" ] || die "the zoo's arpa external gave no link numbers; check the zoo (nothing written here yet)"
    line="att $(conf_get "$sys" device) $hp:$impaddr:$ip"
    step_item "$host is an external host on the zoo at $MYADDR"
    emit "zoo: $host is external at $MYADDR: IMP $imp hi$hi; host port $hp, IMP port $ip"
    emit "zoo: the real machine sends to $impaddr ($ipfrom)"
    emit "zoo: this Pi's simulator line: $line"

    # the Pi's side: the attach line, from the zoo's JSON numbers
    {
        echo "; $host: the arpanet-zoo link line, written by pidp11-2-zoo.sh"
        echo "; zoo: $target $zpath (profile $profile), host $(printf '0%s' "$oct"), IMP $imp hi$hi"
        echo "; set up $TODAY; this Pi's address $MYADDR; the zoo sends from $impaddr"
        echo "$line"
    } > "$P/systems/$sys/zoo-imp.do" || die "cannot write systems/$sys/zoo-imp.do"
    step_item "Wrote systems/$sys/zoo-imp.do"
    emit "Pi:  systems/$sys/zoo-imp.do:  $line"
    state_edit system "$sys" "$W/ext.json" "$profile" "$MYADDR" "$line"

    if [ "$(jget "$W/ext.json" imp_running)" = true ]; then
        step_note "IMP $imp is running on the zoo; it takes the new address after a restart."
        if ask_yn "Restart IMP $imp now (its hosts reconnect by themselves)?" y; then
            restart_imp "$imp" "$host"
            step_item "IMP $imp restarted on the zoo"
            step_note "${DIM}Its other hosts are back in about two minutes — no need to restart them.${RESET}"
        else
            step_note "${YELLOW}Not restarted: on the zoo run arpa down imp$imp and arpa up imp$imp.${RESET}"
        fi
    else
        step_note "IMP $imp is not running; it will use the new address when the zoo starts."
    fi

    finish_next_steps "$sys"
}

do_undo() {
    local sys host oct idx ext la myaddr was_ext=0 impno line
    sys=$(resolve_sys "${1:-}") || die "usage: pidp11-2-zoo.sh --undo <system> (known: $(list_systems | tr '\n' ' '))"
    host=$(conf_get "$sys" host); oct=$(conf_get "$sys" octal)
    [ -n "$host" ] || die "systems/$sys/zoo.conf has no host="

    require_tools ssh python3
    local running
    running=$(ps -eo comm= | grep -Ex 'pidp11br' | head -1)
    [ -z "$running" ] || die "the PiDP-11 is running ($running): stop it first (pdp11control stop); to look without changing anything use --check"

    [ -n "$W" ] && { rm -rf "$W"; W=""; }
    W=$(mktemp -d "${TMPDIR:-/tmp}/pidp11-zoo.XXXXXX") || die "cannot make a temporary directory"
    LOG_ON=1; STEP_TITLE=""; BUF=()
    emit "pidp11-2-zoo.sh --undo $sys  $TODAY  (transcript: $LOG)"

    # 1 ---------------------------------------------------- connect to zoo
    step_begin 1 3 "Getting ready"
    priv_offer
    connect_zoo auto
    if ! zoo_build_check ask; then
        finish_screen "${YELLOW}Stopped: update the zoo first.${RESET}" \
            "On the zoo: cd ~/arpanet-zoo && ./arpa build" \
            "Then run this script again."
        return 0
    fi
    get_zoo
    step_item "Zoo profile: $profile"
    myaddr=$(jget "$STATE" "systems.$sys.my_address")

    # 2 -------------------------------------------------------------- plan
    step_begin 2 3 "Plan"
    idx=$(idx_of_host "$W/list.json" "$host")
    [ -n "$idx" ] || die "the zoo's profile '$profile' has no host $host"
    ext=$(jget "$W/list.json" "hosts.$idx.external")
    la=$(jget "$W/list.json" "hosts.$idx.link_address")
    if [ "$ext" != true ]; then
        step_item "$host is not an external host on the zoo"
        step_note "${DIM}Only the link on this PiDP-11 is removed.${RESET}"
    else
        if [ -n "$myaddr" ] && [ "$la" != "$myaddr" ]; then
            die "$host is external at $la, not at this Pi ($myaddr): not removing that"
        fi
        step_note "- Give $host back to the zoo: arpa external $host --remove"
        step_note "- Restart only $host's IMP on the zoo"
        step_note "- Remove this PiDP-11's zoo link (systems/$sys/zoo-imp.do)"
        if [ "$DRY" = 1 ]; then
            emit "[dry-run] would remove $host's external entry and systems/$sys/zoo-imp.do"
            finish_screen "${YELLOW}[dry-run] nothing was changed.${RESET}"
            return 0
        fi
        if ! ask_yn "Continue?" y; then
            finish_screen "Left everything unchanged."
            return 0
        fi
        was_ext=1
    fi
    if [ "$DRY" = 1 ]; then
        finish_screen "${YELLOW}[dry-run] nothing was changed.${RESET}"
        return 0
    fi

    # 3 ----------------------------------------------------- give back
    step_begin 3 3 "Giving $host back to the zoo"
    if [ "$was_ext" = 1 ]; then
        emit "zoo: ./arpa external $host --remove --json"
        if ! zssh "cd $zpath && ./arpa external $host --remove --json" > "$W/ext.json" 2> "$W/ext.err"; then
            while IFS= read -r line; do emit "$line"; done < "$W/ext.err"
            die "the zoo refused 'arpa external $host --remove' (see above)"
        fi
        step_item "$host is the zoo's own host again (not external)"
        if [ "$(jget "$W/ext.json" imp_running)" = true ]; then
            impno=$(python3 - "$W/list.json" "$idx" <<'PY'
import json, sys
h = json.load(open(sys.argv[1]))['hosts'][int(sys.argv[2])]
print((h.get('address') or {}).get('imp', ''))
PY
)
            step_note "IMP $impno is running: it must be restarted to send to the zoo's own host."
            if ask_yn "Restart IMP $impno now (its hosts reconnect by themselves)?" y; then
                restart_imp "$impno" "$host"
                step_item "IMP $impno restarted on the zoo"
                step_note "${DIM}Its other hosts are back in about two minutes — no need to restart them.${RESET}"
            else
                step_note "${YELLOW}Not restarted: on the zoo run arpa down imp$impno and arpa up imp$impno.${RESET}"
            fi
        fi
    fi
    rm -f "$P/systems/$sys/zoo-imp.do"
    step_item "Removed systems/$sys/zoo-imp.do"
    emit "Pi:  removed systems/$sys/zoo-imp.do"
    state_edit delsystem "$sys"
    if [ "$was_ext" = 1 ]; then
        if ask_yn "Start the zoo's own $host again now (arpa up $host)?" y; then
            emit "zoo: ./arpa up $host"
            if zssh "cd $zpath && ./arpa up $host" > "$W/up.out" 2>&1; then
                while IFS= read -r line; do emit "  $line"; done < <(sed -n '1,3p' "$W/up.out")
                step_item "$host is starting again as the zoo's own host"
            else
                while IFS= read -r line; do emit "$line"; done < <(sed -n '1,8p' "$W/up.out")
                step_item "Could not start $host on the zoo — start it there by hand" bad
            fi
        else
            step_note "${YELLOW}Not started: on the zoo run cd $zpath && ./arpa up $host when you want it back.${RESET}"
        fi
    fi

    finish_screen "${GREEN}$host ($(printf '0%s' "$oct")) is back with the zoo.${RESET}" \
        "" \
        "This PiDP-11 no longer has a zoo link for $host." \
        "Run pidp11-2-zoo.sh to set up a host again."
}

do_status() {
    local sys host myaddr
    require_tools ssh python3
    LOG_ON=0
    step_begin 1 1 "Zoo status"
    if [ ! -f "$STATE" ]; then
        step_note "${YELLOW}No zoo state yet: nothing is configured${RESET}"
        finish_screen "${DIM}Run pidp11-2-zoo.sh to set up a host.${RESET}"
        return 0
    fi
    step_item "Zoo server: $(jget "$STATE" ssh.target)  $(jget "$STATE" ssh.path)"
    for sys in $(list_systems); do
        host=$(jget "$STATE" "systems.$sys.host")
        [ -n "$host" ] || continue
        myaddr=$(jget "$STATE" "systems.$sys.my_address")
        step_item "$sys ($host, $(jget "$STATE" "systems.$sys.octal")): $myaddr"
        emit "$sys: $host ($(jget "$STATE" "systems.$sys.octal")) on zoo profile $(jget "$STATE" "systems.$sys.profile")"
        emit "  this Pi's address: $myaddr (zoo sends from $(jget "$STATE" "systems.$sys.imp_address"))"
        emit "  IMP $(jget "$STATE" "systems.$sys.imp") hi$(jget "$STATE" "systems.$sys.hi"): host port $(jget "$STATE" "systems.$sys.host_port"), IMP port $(jget "$STATE" "systems.$sys.imp_port")"
        emit "  line: $(jget "$STATE" "systems.$sys.line")   set up $(jget "$STATE" "systems.$sys.when")"
        emit "  zoo-imp.do: $( [ -f "$P/systems/$sys/zoo-imp.do" ] && echo present || echo MISSING )"
        emit "  images: $(jget "$STATE" "images.$sys.release") $(jget "$STATE" "images.$sys.sha256")"
    done
    step_note "${DIM}At the zoo:${RESET}"
    [ -n "$W" ] && { rm -rf "$W"; W=""; }
    W=$(mktemp -d "${TMPDIR:-/tmp}/pidp11-zoo.XXXXXX") || die "cannot make a temporary directory"
    connect_zoo auto
    zoo_build_check warn || true
    get_zoo
    step_item "Zoo profile: $profile"
    for sys in $(list_systems); do
        host=$(jget "$STATE" "systems.$sys.host")
        [ -n "$host" ] || continue
        local st ev
        st=$(status_state "$host"); ev=$(status_evidence "$host")
        step_item "$host: ${st:-?}"
        [ -n "$ev" ] && emit "$host: ${st:-?} — $ev"
    done
    step_hint
    return 0
}

do_check() {
    local sys host myaddr line file l2 i ext la il stt ev fail=0 first=1
    require_tools ssh python3
    [ -f "$STATE" ] || die "no $STATE: nothing configured (run pidp11-2-zoo.sh first)"
    [ -n "$W" ] && { rm -rf "$W"; W=""; }
    W=$(mktemp -d "${TMPDIR:-/tmp}/pidp11-zoo.XXXXXX") || die "cannot make a temporary directory"
    LOG_ON=0
    step_begin 1 1 "Checking the zoo link"
    connect_zoo auto
    zoo_build_check warn || true
    get_zoo
    step_item "Zoo: $target ($zpath), profile $profile"
    for sys in $(list_systems); do
        host=$(jget "$STATE" "systems.$sys.host")
        [ -n "$host" ] || continue
        first=0
        myaddr=$(jget "$STATE" "systems.$sys.my_address")
        line=$(jget "$STATE" "systems.$sys.line")
        local ok=1 msgs=''
        file="$P/systems/$sys/zoo-imp.do"
        if [ ! -f "$file" ]; then msgs="$msgs; zoo-imp.do is MISSING"; ok=0
        else
            l2=$(grep -E '^att (imp|ii) ' "$file" | tail -1)
            if [ "$l2" != "$line" ]; then msgs="$msgs; zoo-imp.do has '$l2' (state: '$line')"; ok=0; fi
        fi
        i=$(idx_of_host "$W/list.json" "$host")
        if [ -z "$i" ]; then msgs="$msgs; $host is not in the zoo profile"; ok=0
        else
            ext=$(jget "$W/list.json" "hosts.$i.external")
            la=$(jget "$W/list.json" "hosts.$i.link_address")
            il=''
            ihp=$(jget "$W/list.json" "hosts.$i.imp_link.host_port")
            iia=$(jget "$W/list.json" "hosts.$i.imp_link.imp_address")
            iip=$(jget "$W/list.json" "hosts.$i.imp_link.imp_port")
            [ -n "$ihp" ] && il="att $(conf_get "$sys" device) $ihp:$iia:$iip"
            [ "$ext" = true ] || { msgs="$msgs; the zoo does not have it external"; ok=0; }
            [ "$la" = "$myaddr" ] || { msgs="$msgs; the zoo sends to '$la', not $myaddr"; ok=0; }
            if [ -n "$il" ] && [ "$il" != "$line" ]; then msgs="$msgs; the zoo's line is '$il'"; ok=0; fi
        fi
        stt=$(status_state "$host"); [ -n "$stt" ] || stt='?'
        ev=$(status_evidence "$host")
        if [ "$ok" = 1 ]; then
            step_item "OK   $sys ($host): external at $myaddr; state $stt"
        else
            step_item "FAIL $sys ($host):$msgs; state $stt" bad
            fail=1
        fi
        [ -n "$ev" ] && emit "$sys ($host): $ev"
    done
    [ "$first" = 1 ] && step_note "${YELLOW}Nothing is configured in $STATE${RESET}"
    if ! priv_missing; then
        step_note "${YELLOW}Simulator privileges missing: $PRIV_MISSING${RESET}"
        emit "run pidp11-2-zoo.sh or install/install.sh to restore its capabilities (cap_sys_nice, cap_net_raw, cap_net_admin)"
    fi
    if [ "$fail" = 1 ]; then
        finish_screen "${RED}Problems found above.${RESET}" \
            "Check the zoo and this PiDP-11, then run --check again." \
            "To set the link up again: pidp11-2-zoo.sh <host>"
    else
        finish_screen "${GREEN}The zoo link is fine.${RESET}"
    fi
    return $fail
}

# --- menu and intro (when called without arguments) -------------------------
intro_screen() {
    if [ "$PLAIN" = 1 ]; then
        printf '\n\nPiDP-11 to ARPANET ZOO\n\n' >&3
        printf 'Makes this PiDP-11 a host of an arpanet-zoo: Unix V6 at\n' >&3
        printf "ILLINOIS, or ELF at the zoo's ELF host.  The zoo runs on\n" >&3
        printf 'another machine; this PiDP-11 talks to it over ssh.\n\n' >&3
        printf 'Please see the arpanet-zoo documentation for the zoo side.\n\n' >&3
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
    printf '%s│%s│\n' "$ind" "$(boxrow 'PiDP-11  ->  ARPANET ZOO' c)" >&3
    printf '%s│%s│\n' "$ind" "$(boxrow '')" >&3
    printf '%s│%s│\n' "$ind" "$(boxrow '  Makes this PiDP-11 a host of an arpanet-zoo:')" >&3
    printf '%s│%s│\n' "$ind" "$(boxrow '  Unix V6 at ILLINOIS, or ELF.')" >&3
    printf '%s│%s│\n' "$ind" "$(boxrow '  The zoo runs on another machine.')" >&3
    printf '%s│%s│\n' "$ind" "$(boxrow '')" >&3
    printf '%s│%s│\n' "$ind" "$(boxrow '[ Enter ] to continue' c)" >&3
    printf '%s│%s│\n' "$ind" "$(boxrow '')" >&3
    printf '%s└%s┘\n' "$ind" "$hl" >&3
    if [ -t 0 ]; then
        printf '\n  Press Enter to continue... ' >&3
        read -r _ || exit 0
    fi
    printf '\n' >&3
}

menu_undo_choice() {
    local s num ans sys
    LOG_ON=0
    step_begin 1 1 "Give a host back to the zoo"
    step_note "Which host should the zoo have for itself again?"
    num=0
    for s in $(list_systems); do
        num=$((num + 1))
        step_note "$num) $s"
    done
    ask "Number or name" "" "system number or name"
    ans=$REPLY
    case "$ans" in
        '') return 0 ;;
        *[!0-9]*) sys=$(resolve_sys "$ans") || { step_note "${YELLOW}not a known system: $ans${RESET}"; sleep 1; return 0; } ;;
        *) [ "$ans" -ge 1 ] && [ "$ans" -le "$num" ] || { step_note "${YELLOW}choose 1..$num${RESET}"; sleep 1; return 0; }
           sys=$(list_systems | sed -n "${ans}p") ;;
    esac
    [ -n "$sys" ] && do_undo "$sys"
}

menu_main() {
    local choice
    intro_screen
    while :; do
        ui_clear
        if [ "$PLAIN" = 1 ]; then
            printf '\nPiDP-11 -> ARPANET ZOO\n' >&3
        else
            printf '\n%sPiDP-11  ->  ARPANET ZOO%s\n' "$BOLD" "$RESET" >&3
        fi
        printf '\nWhat would you like to do?\n\n' >&3
        printf '  1) Connect this PiDP-11 to a zoo host\n' >&3
        printf '  2) Check the zoo link\n' >&3
        printf '  3) Show the zoo status\n' >&3
        printf '  4) Give a host back to the zoo (undo)\n' >&3
        printf '  5) Exit\n\n' >&3
        printf 'Choice [1-5]: ' >&3
        read -r choice || exit 0
        printf '\n' >&3
        case "$choice" in
            1) do_configure "" ;;
            2) do_check || true ;;
            3) do_status ;;
            4) menu_undo_choice ;;
            5) ui_clear; printf '\n  Exiting — nothing else was changed.\n\n' >&3; exit 0 ;;
            *) printf '%s  Please enter 1, 2, 3, 4 or 5.%s\n' "$YELLOW" "$RESET" >&3; sleep 1 ;;
        esac
    done
}

# --------------------------------------------------------------------------
DRY=0
IMPADDR_OPT=""
TODAY=$(date +%Y-%m-%d)
mode=configure
arg=""
MENU_MODE=0
[ $# -eq 0 ] && MENU_MODE=1
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY=1 ;;
        --imp-address) shift; [ $# -gt 0 ] || die "--imp-address needs an address"; IMPADDR_OPT=$1 ;;
        --status) mode=status ;;
        --check) mode=check ;;
        --undo) mode=undo; shift; [ $# -gt 0 ] || die "--undo needs a system name"; arg=$1 ;;
        --help|-h) usage; exit 0 ;;
        -*) die "unknown option $1 (try --help)" ;;
        *) arg=$1 ;;
    esac
    shift
done

if [ "$MENU_MODE" = 1 ]; then
    menu_main
    exit 0
fi

case "$mode" in
    configure)
        do_configure "$arg"
        ;;
    undo)
        do_undo "$arg"
        ;;
    status)
        NO_FINISH_WAIT=1
        do_status
        ;;
    check)
        NO_FINISH_WAIT=1
        do_check || exit 1
        ;;
esac
