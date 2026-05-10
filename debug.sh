#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

ELF="$SCRIPT_DIR/build/main.elf"
OCD_CFG="$SCRIPT_DIR/openocd.cfg"
OCD_LOG="$SCRIPT_DIR/openocd.log"
GDB_DASHBOARD="$SCRIPT_DIR/debug/gdb-dashboard.gdb"
GDB_INIT="$SCRIPT_DIR/debug/debug.gdb"
SESSION="stm32dbg"

OCD_PID=""
TMPGDB=""
SENTINEL=""
SENTINEL_PID=""

# ── Cleanup ───────────────────────────────────────────────────────────────────
# Single authoritative cleanup — runs on EXIT, INT, TERM.
# Every command is idempotent; safe to call more than once.
cleanup() {
    # Remove temp files first so no second trigger fires
    [[ -n "$SENTINEL" ]] && rm -f "$SENTINEL"
    [[ -n "$TMPGDB"   ]] && rm -f "$TMPGDB"

    # Stop the sentinel poller background job
    if [[ -n "$SENTINEL_PID" ]]; then
        kill "$SENTINEL_PID" 2>/dev/null || true
        wait "$SENTINEL_PID" 2>/dev/null || true
    fi

    # Kill OpenOCD and remove its log
    if [[ -n "$OCD_PID" ]]; then
        kill "$OCD_PID" 2>/dev/null || true
        wait "$OCD_PID" 2>/dev/null || true
    fi
    rm -f "$OCD_LOG"

    # Kill the tmux session — takes every pane's child process with it
    tmux kill-session -t "$SESSION" 2>/dev/null || true

    # Restore terminal: show cursor, reset all attributes.
    # Do NOT clear the screen — leave the last GDB output visible.
    tput cnorm 2>/dev/null || true
    tput sgr0  2>/dev/null || true
    echo  # ensure the shell prompt lands on a fresh line
}
trap cleanup EXIT INT TERM

# ── Sanity checks ─────────────────────────────────────────────────────────────
[[ -f "$ELF"     ]] || { echo "ERROR: $ELF not found — run 'make' first." >&2; exit 1; }
[[ -f "$OCD_CFG" ]] || { echo "ERROR: $OCD_CFG not found." >&2; exit 1; }

# ── Start OpenOCD ─────────────────────────────────────────────────────────────
echo ">> Starting OpenOCD..."
openocd -f "$OCD_CFG" > "$OCD_LOG" 2>&1 &
OCD_PID=$!

echo ">> Waiting for OpenOCD (up to 5 s)..."
READY=0
for _i in $(seq 1 50); do
    if ! kill -0 "$OCD_PID" 2>/dev/null; then
        echo "ERROR: OpenOCD exited unexpectedly. Log:" >&2
        cat "$OCD_LOG" >&2
        exit 1
    fi
    if grep -q "Listening on port 3333" "$OCD_LOG" 2>/dev/null; then
        READY=1
        break
    fi
    sleep 0.1
done

if [[ "$READY" -eq 0 ]]; then
    echo "ERROR: OpenOCD did not become ready within 5 s. Log:" >&2
    cat "$OCD_LOG" >&2
    exit 1
fi
echo ">> OpenOCD ready (pid $OCD_PID)"

# ── Fallback: no tmux ─────────────────────────────────────────────────────────
if ! command -v tmux &>/dev/null; then
    echo ">> WARNING: tmux not found — falling back to plain GDB."
    EXTRA_INIT=()
    [[ -s "$GDB_DASHBOARD" ]] && EXTRA_INIT=(-x "$GDB_DASHBOARD")
    arm-none-eabi-gdb "$ELF" -q \
        -ex "set auto-load safe-path $SCRIPT_DIR" \
        "${EXTRA_INIT[@]}" \
        -x "$GDB_INIT"
    exit 0
fi

# ── Sentinel file ─────────────────────────────────────────────────────────────
# GDB's hook-quit touches this file so the outer script knows GDB has finished
# cleanly. We poll for it in a background subshell and detach tmux when it
# appears. This avoids the race where hook-quit kills the session while GDB is
# still alive inside the hook.
SENTINEL=$(mktemp /tmp/stm32-quit-XXXXXX)
rm -f "$SENTINEL"   # start absent — GDB creates it on quit

# ── Temp GDB init file ────────────────────────────────────────────────────────
TMPGDB=$(mktemp /tmp/stm32-gdb-XXXXXX.gdb)

# ── Build tmux layout ─────────────────────────────────────────────────────────
tmux kill-session -t "$SESSION" 2>/dev/null || true

# Create detached session with explicit dimensions.
# 220×50 is a safe bootstrap size; tmux resizes to the real terminal on attach.
tmux new-session -d -s "$SESSION" -x 220 -y 50
sleep 0.2   # let the event loop initialise the session

# ─── Pane creation ────────────────────────────────────────────────────────────
#
# All pane IDs (#{pane_id} = %N) are stable — they never renumber after splits.
# We use -l N% (tmux ≥3.1) for predictable absolute percentages.
#
# Split sequence:
#   1.  Full window                → P_GDB  (left-top:  GDB prompt + source)
#   2.  Split P_GDB right  58%    → P_ASM  (right col, top: assembly)
#   3.  Split P_GDB bottom 35%    → P_STACK (left-bottom: call stack)
#   4.  Split P_ASM  bottom 70%   → P_REGS (right; P_ASM keeps top ~30%)
#   5.  Split P_REGS bottom 71%   → P_LOC  (right; P_REGS keeps top ~29%)
#   6.  Split P_LOC  bottom 50%   → P_WATCH (right; P_LOC keeps top 50%)
#
# Final proportions (approximate, right column):
#   assembly   ~30%   registers ~20%   locals ~25%   watch ~25%

P_GDB=$(tmux display-message -p -t "${SESSION}:0" '#{pane_id}')

# Right column — 58% of total width
P_ASM=$(tmux split-window -h -t "$P_GDB"  -l '58%' -P -F '#{pane_id}')

# Left-bottom — call stack, 35% of left column height
P_STACK=$(tmux split-window -v -t "$P_GDB" -l '35%' -P -F '#{pane_id}')

# Right column subdivisions (top-down)
P_REGS=$( tmux split-window -v -t "$P_ASM"  -l '70%' -P -F '#{pane_id}')
P_LOC=$(  tmux split-window -v -t "$P_REGS" -l '71%' -P -F '#{pane_id}')
P_WATCH=$(tmux split-window -v -t "$P_LOC"  -l '50%' -P -F '#{pane_id}')

tmux select-pane -t "$P_GDB"

# ── Grab TTY paths ────────────────────────────────────────────────────────────
tty_of() { tmux display-message -p -t "$1" '#{pane_tty}'; }

TTY_ASM=$(  tty_of "$P_ASM")
TTY_REGS=$( tty_of "$P_REGS")
TTY_LOC=$(  tty_of "$P_LOC")
TTY_WATCH=$(tty_of "$P_WATCH")
TTY_STACK=$(tty_of "$P_STACK")

# ── Start listeners in secondary panes ────────────────────────────────────────
# Each pane hides its cursor then loops cat on its own TTY path.
# gdb-dashboard writes rendered panel output directly to these TTY paths.
# The while loop is purely defensive — cat on a character-device TTY does not
# return on its own under normal use.
start_listener() {
    local pane=$1 tty=$2
    tmux send-keys -t "$pane" \
        "tput civis; while :; do cat '$tty' 2>/dev/null; done" \
        Enter
}

start_listener "$P_ASM"   "$TTY_ASM"
start_listener "$P_REGS"  "$TTY_REGS"
start_listener "$P_LOC"   "$TTY_LOC"
start_listener "$P_WATCH" "$TTY_WATCH"
start_listener "$P_STACK" "$TTY_STACK"

# Let listener shells reach the cat call before GDB starts writing
sleep 0.6

# ── Write temp GDB init ───────────────────────────────────────────────────────
{
    if [[ -s "$GDB_DASHBOARD" ]]; then
        echo "source $GDB_DASHBOARD"
        echo ""

        # Enable exactly the modules we have panes for.
        # 'source' renders inline in the GDB pane — no -output redirect for it.
        echo "dashboard -layout source assembly registers variables expressions stack"
        echo ""

        # Route each module to its dedicated pane TTY.
        echo "dashboard assembly    -output $TTY_ASM"
        echo "dashboard registers   -output $TTY_REGS"
        echo "dashboard variables   -output $TTY_LOC"
        echo "dashboard expressions -output $TTY_WATCH"
        echo "dashboard stack       -output $TTY_STACK"
        echo ""

        # Style
        echo "dashboard assembly -style context 20"
        echo "dashboard -style divider-fill-char ─"
        echo ""
    fi

    # hook-quit: write the sentinel file only — do NOT kill the tmux session
    # here. GDB is still alive inside the hook at this point; killing the
    # session now races with GDB's own cleanup and leaves the terminal broken.
    # The outer script's sentinel poller detaches tmux after GDB has returned,
    # letting the EXIT trap run cleanup exactly once.
    cat <<HOOK
define hook-quit
  shell touch '$SENTINEL'
end
HOOK
    echo ""

    # Connect to OpenOCD, load the firmware, break at main
    echo "source $GDB_INIT"

} > "$TMPGDB"

# ── Launch GDB in the primary pane ───────────────────────────────────────────
# printf %q safely shell-quotes each path for the bash command tmux will send.
GDB_CMD=$(printf \
    "arm-none-eabi-gdb %q -q -ex 'set auto-load safe-path %q' -x %q" \
    "$ELF" "$SCRIPT_DIR" "$TMPGDB")

tmux send-keys -t "$P_GDB" "$GDB_CMD" Enter

# ── Sentinel poller ───────────────────────────────────────────────────────────
# Runs in the background. When hook-quit writes the sentinel file we detach
# the tmux client so attach-session returns in the parent, which triggers the
# EXIT trap and runs cleanup exactly once.
(
    while [[ ! -f "$SENTINEL" ]]; do
        sleep 0.25
    done
    tmux detach-client -s "$SESSION" 2>/dev/null || true
) &
SENTINEL_PID=$!

# ── Attach ────────────────────────────────────────────────────────────────────
# Blocks until the session is detached (sentinel fired) or destroyed (terminal
# closed / external kill). Either way the EXIT trap fires on return.
tmux attach-session -t "$SESSION" 2>/dev/null || true

# EXIT trap → cleanup() runs here
