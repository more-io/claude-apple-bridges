#!/bin/bash
# test.sh
# Copyright © 2026 Tobias Stöger (tstoegi). Licensed under the MIT License.
# Integration tests for claude-apple-bridges.
# Run via: make test  or  bash test.sh

BRIDGE_DIR="${BRIDGE_DIR:-$HOME/.claude}"  # override to test a build without touching the live install
PASS=0
FAIL=0

green='\033[0;32m'
red='\033[0;31m'
reset='\033[0m'

check() {
    local description="$1"
    local expected_exit="$2"
    shift 2
    local cmd=("$@")

    output=$("${cmd[@]}" 2>&1)
    actual_exit=$?

    if [ "$actual_exit" -eq "$expected_exit" ]; then
        echo -e "  ${green}✓${reset} $description"
        PASS=$((PASS + 1))
    else
        echo -e "  ${red}✗${reset} $description"
        echo "    → exit $actual_exit (expected $expected_exit)"
        echo "    → output: $output"
        FAIL=$((FAIL + 1))
    fi
}

check_contains() {
    local description="$1"
    local needle="$2"
    shift 2
    local cmd=("$@")

    output=$("${cmd[@]}" 2>&1)
    actual_exit=$?

    if [ "$actual_exit" -eq 0 ] && echo "$output" | grep -qi "$needle"; then
        echo -e "  ${green}✓${reset} $description"
        PASS=$((PASS + 1))
    else
        echo -e "  ${red}✗${reset} $description"
        echo "    → exit $actual_exit, looking for: '$needle'"
        echo "    → output: $output"
        FAIL=$((FAIL + 1))
    fi
}

check_lacks() {
    local description="$1"
    local needle="$2"
    shift 2
    local cmd=("$@")

    output=$("${cmd[@]}" 2>&1)
    actual_exit=$?

    if [ "$actual_exit" -eq 0 ] && ! echo "$output" | grep -qi "$needle"; then
        echo -e "  ${green}✓${reset} $description"
        PASS=$((PASS + 1))
    else
        echo -e "  ${red}✗${reset} $description"
        echo "    → exit $actual_exit, must not contain: '$needle'"
        echo "    → output: $output"
        FAIL=$((FAIL + 1))
    fi
}

# ─── reminders-bridge ────────────────────────────────────────────

echo ""
echo "reminders-bridge"
echo "────────────────"

RB="$BRIDGE_DIR/reminders-bridge"

check        "lists: exits 0"                  0  "$RB" lists
check_contains "lists: returns at least one list" "." "$RB" lists
check        "today: exits 0"                  0  "$RB" today
check        "overdue: exits 0"                0  "$RB" overdue
check_contains "search nonexistent: exits 0, no results" "No reminders" "$RB" search "xyzzy_nonexistent_42"
check        "incomplete missing arg: exits 1" 1  "$RB" incomplete
check        "items missing arg: exits 1"      1  "$RB" items
check        "add missing arg: exits 1"        1  "$RB" add
check        "set-due missing arg: exits 1"    1  "$RB" set-due
check        "complete missing arg: exits 1"   1  "$RB" complete
check        "delete missing arg: exits 1"     1  "$RB" delete
check        "unknown command: exits 1"        1  "$RB" xyzzy
check        "set-repeat missing arg: exits 1" 1  "$RB" set-repeat

# Write round trip for repeat rules, in a throwaway list of our own. It syncs
# via iCloud for the few seconds the test runs, and is removed at the end —
# also if the script is interrupted (trap).
RB_LIST="bridge-selftest-$$"
rb_cleanup() { "$RB" delete-list "$RB_LIST" >/dev/null 2>&1; }
trap rb_cleanup EXIT INT TERM
if "$RB" create-list "$RB_LIST" >/dev/null 2>&1; then
    "$RB" add "$RB_LIST" "no-due" >/dev/null 2>&1
    "$RB" add "$RB_LIST" "has-due" >/dev/null 2>&1
    "$RB" set-due "$RB_LIST" "has-due" "2030-01-07 09:00" >/dev/null 2>&1

    check          "set-repeat without due date: exits 1"  1  "$RB" set-repeat "$RB_LIST" "no-due" weekly
    check          "set-repeat unknown title: exits 1"     1  "$RB" set-repeat "$RB_LIST" "xyzzy_nonexistent_42" weekly
    check          "set-repeat invalid frequency: exits 1" 1  "$RB" set-repeat "$RB_LIST" "has-due" hourly
    check          "set-repeat weekly: exits 0"            0  "$RB" set-repeat "$RB_LIST" "has-due" weekly
    check_contains "set-repeat weekly: reads back"   "repeats: weekly"      "$RB" incomplete "$RB_LIST"
    check          "set-repeat monthly 2: exits 0"         0  "$RB" set-repeat "$RB_LIST" "has-due" monthly 2
    check_contains "set-repeat interval: reads back" "monthly (every 2)"    "$RB" incomplete "$RB_LIST"
    check          "set-repeat none: exits 0"              0  "$RB" set-repeat "$RB_LIST" "has-due" none
    if "$RB" incomplete "$RB_LIST" 2>&1 | grep -q "repeats:"; then
        echo -e "  ${red}✗${reset} set-repeat none: rule removed"; FAIL=$((FAIL + 1))
    else
        echo -e "  ${green}✓${reset} set-repeat none: rule removed"; PASS=$((PASS + 1))
    fi
    # A miss must never look like success — every mutating command exits 1
    # when the title does not exist (they used to print to stderr and exit 0).
    check          "set-due unknown title: exits 1"        1  "$RB" set-due   "$RB_LIST" "xyzzy_nonexistent_42" "2030-01-01 09:00"
    check          "set-notes unknown title: exits 1"      1  "$RB" set-notes "$RB_LIST" "xyzzy_nonexistent_42" "n"
    check          "rename unknown title: exits 1"         1  "$RB" rename    "$RB_LIST" "xyzzy_nonexistent_42" "x"
    check          "complete unknown title: exits 1"       1  "$RB" complete  "$RB_LIST" "xyzzy_nonexistent_42"
    check          "delete unknown title: exits 1"         1  "$RB" delete    "$RB_LIST" "xyzzy_nonexistent_42" --force
    check          "delete dry-run on a hit: exits 0"      0  "$RB" delete    "$RB_LIST" "has-due"
    check          "add --repeat without --due: exits 1"   1  "$RB" add "$RB_LIST" "half" --repeat weekly
    check_contains "add --due --repeat in one call"  "repeats weekly"       "$RB" add "$RB_LIST" "one-call" --due "2030-01-06 09:00" --repeat weekly
    check_contains "add --due --repeat: reads back"  "repeats: weekly"      "$RB" incomplete "$RB_LIST"

    # A title is not unique: a repeating reminder leaves a completed copy behind
    # for every past occurrence. delete used to take whichever copy EventKit
    # returned first and could remove a completed one while the open one stayed
    # (20.12.2026, list "4later"). The open copy must win, a tie must be refused,
    # and the {id:…} from a listing must work as a selector.
    "$RB" add "$RB_LIST" "dup" >/dev/null 2>&1
    "$RB" complete "$RB_LIST" "dup" >/dev/null 2>&1
    "$RB" add "$RB_LIST" "dup" >/dev/null 2>&1
    check          "delete with a completed namesake: exits 0"  0  "$RB" delete "$RB_LIST" "dup" --force
    if "$RB" incomplete "$RB_LIST" 2>&1 | grep -q "dup"; then
        echo -e "  ${red}✗${reset} delete took the open copy, not the completed one"; FAIL=$((FAIL + 1))
    else
        echo -e "  ${green}✓${reset} delete took the open copy, not the completed one"; PASS=$((PASS + 1))
    fi
    check_contains "the completed copy survived"   "\[x\] dup"       "$RB" items "$RB_LIST"
    check_contains "delete then takes the completed copy" "completed copy" "$RB" delete "$RB_LIST" "dup" --force

    "$RB" add "$RB_LIST" "twin" >/dev/null 2>&1
    "$RB" add "$RB_LIST" "twin" >/dev/null 2>&1
    check          "delete on two open namesakes: exits 1"  1  "$RB" delete   "$RB_LIST" "twin" --force
    check          "complete on two open namesakes: exits 1" 1 "$RB" complete "$RB_LIST" "twin"
    if "$RB" delete "$RB_LIST" "twin" --force 2>&1 | grep -q "matches 2 reminders"; then
        echo -e "  ${green}✓${reset} a tie lists the candidates instead of guessing"; PASS=$((PASS + 1))
    else
        echo -e "  ${red}✗${reset} a tie lists the candidates instead of guessing"; FAIL=$((FAIL + 1))
    fi
    RB_ID=$("$RB" incomplete "$RB_LIST" 2>/dev/null | sed -n 's/.*{id:\([^}]*\)}.*/\1/p' | head -1)
    check          "complete by {id:…}: exits 0"      0  "$RB" complete "$RB_LIST" "{id:$RB_ID}"
    check          "delete by {id:…}: exits 0"        0  "$RB" delete   "$RB_LIST" "{id:$RB_ID}" --force
    check          "unknown id: exits 1"              1  "$RB" delete   "$RB_LIST" "{id:xyzzy-no-such-id}" --force

    rb_cleanup
else
    echo "  (skipped repeat round trip: could not create a test list)"
fi
trap - EXIT INT TERM

# ─── calendar-bridge ─────────────────────────────────────────────

echo ""
echo "calendar-bridge"
echo "───────────────"

CB="$BRIDGE_DIR/calendar-bridge"
TODAY=$(date +%Y-%m-%d)

check        "calendars: exits 0"              0  "$CB" calendars
check_contains "calendars: returns results"    "." "$CB" calendars
check        "today: exits 0"                  0  "$CB" today
check        "tomorrow: exits 0"               0  "$CB" tomorrow
check        "week: exits 0"                   0  "$CB" week
check        "events today: exits 0"           0  "$CB" events "$TODAY"
check        "free-slots today: exits 0"       0  "$CB" free-slots "$TODAY"
check_contains "free-slots: shows time range"  "–" "$CB" free-slots "$TODAY"
check_contains "search nonexistent: no results" "No events" "$CB" search "xyzzy_nonexistent_42"
check        "events missing arg: exits 1"     1  "$CB" events
check        "add missing arg: exits 1"        1  "$CB" add
check        "delete missing arg: exits 1"     1  "$CB" delete
check        "unknown command: exits 1"        1  "$CB" xyzzy

# ─── contacts-bridge ─────────────────────────────────────────────

echo ""
echo "contacts-bridge"
echo "───────────────"

KB="$BRIDGE_DIR/contacts-bridge"

check_contains "search nonexistent: no results" "No contacts" "$KB" search "xyzzy_nonexistent_42"
check        "birthdays-today: exits 0"        0  "$KB" birthdays-today
check        "birthdays-upcoming 30: exits 0"  0  "$KB" birthdays-upcoming 30
check        "search missing arg: exits 1"     1  "$KB" search
check        "show missing arg: exits 1"       1  "$KB" show
check        "add missing arg: exits 1"        1  "$KB" add
check        "update missing arg: exits 1"     1  "$KB" update
check        "delete missing arg: exits 1"     1  "$KB" delete
check        "birthdays-upcoming missing arg: exits 1" 1 "$KB" birthdays-upcoming
check        "unknown command: exits 1"        1  "$KB" xyzzy

# Write round trip for the fields added on 28.12.2026, in a throwaway contact of
# our own. The name is deliberately unmistakable, and the contact is removed at
# the end — also if the script is interrupted (trap).
KB_NAME="zz-bridge-selftest-$$"
kb_cleanup() {
    "$KB" show "$KB_NAME" 2>/dev/null | sed -n 's/.*{id:\([^}]*\)}.*/\1/p' | while read -r id; do
        [ -n "$id" ] && "$KB" delete "{id:$id}" --force >/dev/null 2>&1
    done
}
trap kb_cleanup EXIT INT TERM
if "$KB" add "$KB_NAME" "Throwaway" --company "ACME GmbH" --jobtitle "Head of Nothing" \
        --birthday "1980-03-07" --street "Teststr. 1" --zip "80331" --city "München" \
        --country "Deutschland" --label work >/dev/null 2>&1; then
    check_contains "add --company: reads back"      "ACME GmbH"       "$KB" show "$KB_NAME"
    check_contains "add --jobtitle: reads back"     "Head of Nothing" "$KB" show "$KB_NAME"
    check_contains "add --birthday: reads back"     "7.3.1980"        "$KB" show "$KB_NAME"
    check_contains "add address flags: read back"   "Teststr. 1"      "$KB" show "$KB_NAME"
    check_contains "address keeps its label"        "work"            "$KB" show "$KB_NAME"

    check          "update company: exits 0"        0  "$KB" update "$KB_NAME" company "Neue Firma AG"
    check_contains "update company: reads back"     "Neue Firma AG"   "$KB" show "$KB_NAME"
    check          "update jobtitle: exits 0"       0  "$KB" update "$KB_NAME" jobtitle "CTO"
    check_contains "update jobtitle: reads back"    "CTO"             "$KB" show "$KB_NAME"
    check          "update birthday dotted: exits 0" 0 "$KB" update "$KB_NAME" birthday "24.12.1979"
    check_contains "update birthday: reads back"    "24.12.1979"      "$KB" show "$KB_NAME"
    check          "update birthday year-less: exits 0" 0 "$KB" update "$KB_NAME" birthday "12-24"
    check          "update invalid birthday: exits 1"   1 "$KB" update "$KB_NAME" birthday "garbage"

    # A second address must be appended, never replace the first one.
    check          "append a second address: exits 0" 0 "$KB" update "$KB_NAME" address \
                       --street "Zweitweg 9" --zip "10115" --city "Berlin" --label home
    check_contains "second address is there"        "Zweitweg 9"      "$KB" show "$KB_NAME"
    check_contains "first address survived"         "Teststr. 1"      "$KB" show "$KB_NAME"
    check_contains "a duplicate address is a no-op" "already present" "$KB" update "$KB_NAME" address \
                       --street "Zweitweg 9" --zip "10115" --city "Berlin" --label home

    check          "unknown option: exits 1"        1  "$KB" update "$KB_NAME" company "X" --bogus y
    check          "option without a value: exits 1" 1 "$KB" update "$KB_NAME" address --street
    check          "address without a field: exits 1" 1 "$KB" update "$KB_NAME" address --label work
    check          "unknown update field: exits 1"  1  "$KB" update "$KB_NAME" xyzzy "v"

    # The name itself is settable since 28.12.2026 — a contact added with only a
    # given name could not be completed from here before.
    check          "update lastname: exits 0"       0  "$KB" update "$KB_NAME" lastname "Renamed"
    check_contains "update lastname: reads back"    "Renamed"  "$KB" show "$KB_NAME"
    check          "update firstname: exits 0"      0  "$KB" update "$KB_NAME" firstname "$KB_NAME"
    # `show` prints the id, and that token has to work in place of the name.
    KB_ID=$("$KB" show "$KB_NAME" 2>/dev/null | sed -n 's/.*{id:\([^}]*\)}.*/\1/p' | head -1)
    check          "update by {id:…}: exits 0"      0  "$KB" update "{id:$KB_ID}" jobtitle "By Id"
    check_contains "update by {id:…}: reads back"   "By Id"    "$KB" show "$KB_NAME"
    check          "unknown id: exits 1"            1  "$KB" update "{id:xyzzy-no-such-id}" jobtitle "x"
    # A loose name match must never pick for a writing command. A shared family or
    # first name is the real case; here two throwaway contacts stand in for it.
    if "$KB" add "$KB_NAME" "Twin" >/dev/null 2>&1; then
        check      "two namesakes: update exits 1"  1  "$KB" update "$KB_NAME" jobtitle "ambiguous"
        check      "two namesakes: delete exits 1"  1  "$KB" delete "$KB_NAME" --force
        if "$KB" update "$KB_NAME" jobtitle "ambiguous" 2>&1 | grep -q "matches 2 contacts"; then
            echo -e "  ${green}✓${reset} a tie lists the candidates instead of guessing"; PASS=$((PASS + 1))
        else
            echo -e "  ${red}✗${reset} a tie lists the candidates instead of guessing"; FAIL=$((FAIL + 1))
        fi
        # An exact full name still wins over the loose matches around it.
        check      "exact full name wins: exits 0"  0  "$KB" update "$KB_NAME Twin" jobtitle "Exact"
        "$KB" delete "$KB_NAME Twin" --force >/dev/null 2>&1
    else
        echo "  (skipped namesake checks: could not create the second test contact)"
    fi
    # Notes need com.apple.developer.contacts.notes, which an ad-hoc signed binary
    # cannot hold. It has to fail cleanly, not abort the process (signal 6).
    check          "note refuses with exit 1, not a crash" 1 "$KB" update "$KB_NAME" note "n"
    if "$KB" update "$KB_NAME" note "n" 2>&1 | grep -q "entitlement"; then
        echo -e "  ${green}✓${reset} note names the entitlement"; PASS=$((PASS + 1))
    else
        echo -e "  ${red}✗${reset} note names the entitlement"; FAIL=$((FAIL + 1))
    fi
    kb_cleanup
    check_contains "throwaway contact is gone"      "No contacts"     "$KB" search "$KB_NAME"
else
    echo "  (skipped contacts write round trip: could not create a test contact)"
fi
trap - EXIT INT TERM

# ─── calls-bridge ────────────────────────────────────────────────

echo ""
echo "calls-bridge"
echo "────────────"

CA="$BRIDGE_DIR/calls-bridge"

# Read-only by construction: there is no command that writes, so everything here
# is a read or an argument check.
check          "recent: exits 0"                 0  "$CA" recent 5
check          "recent default count: exits 0"   0  "$CA" recent
check          "today: exits 0"                  0  "$CA" today
check          "missed: exits 0"                 0  "$CA" missed 30
check          "missed default days: exits 0"    0  "$CA" missed
check_contains "search nonexistent: no results"  "No calls matching" "$CA" search "xyzzy_nonexistent_42"
check          "from unknown contact: exits 1"   1  "$CA" from "xyzzy_nonexistent_42"
check          "search missing arg: exits 1"     1  "$CA" search
check          "from missing arg: exits 1"       1  "$CA" from
check          "recent 0: exits 1"               1  "$CA" recent 0
check          "missed 0: exits 1"               1  "$CA" missed 0
check          "unknown command: exits 1"        1  "$CA" xyzzy
# A direction has to be one of three words, and every row carries a service tag.
if "$CA" recent 20 2>/dev/null | grep -qE "(in|out|missed) +"; then
    echo -e "  ${green}✓${reset} recent: rows carry a direction"; PASS=$((PASS + 1))
else
    echo -e "  ${red}✗${reset} recent: rows carry a direction"; FAIL=$((FAIL + 1))
fi
if "$CA" recent 20 2>/dev/null | grep -qE "\[(Phone|FaceTime( Video| Audio)?)\]"; then
    echo -e "  ${green}✓${reset} recent: rows carry a service tag"; PASS=$((PASS + 1))
else
    echo -e "  ${red}✗${reset} recent: rows carry a service tag"; FAIL=$((FAIL + 1))
fi

# ─── notes-bridge ────────────────────────────────────────────────

echo ""
echo "notes-bridge"
echo "────────────"

NB="$BRIDGE_DIR/notes-bridge"

check        "accounts: exits 0"                    0  "$NB" accounts
check_contains "accounts: returns iCloud"           "iCloud" "$NB" accounts
check        "folders: exits 0"                     0  "$NB" folders
check_contains "folders: returns at least one"      "." "$NB" folders
check        "list: exits 0"                        0  "$NB" list
check_contains "search nonexistent: no results"     "No notes" "$NB" search "xyzzy_nonexistent_42"
check        "search missing arg: exits 1"          1  "$NB" search
check        "read missing arg: exits 1"            1  "$NB" read
check        "add missing arg: exits 1"             1  "$NB" add
check        "append missing arg: exits 1"          1  "$NB" append
check        "update missing arg: exits 1"          1  "$NB" update
check        "move missing arg: exits 1"            1  "$NB" move
check        "delete missing arg: exits 1"          1  "$NB" delete
check_contains "delete dry-run: no --force"        "Dry-run" "$NB" delete "xyzzy_nonexistent_42"
check        "unknown command: exits 1"             1  "$NB" xyzzy

# ─── mail-bridge ──────────────────────────────────────────────────

echo ""
echo "mail-bridge"
echo "───────────"

MB="$BRIDGE_DIR/mail-bridge"

check        "accounts: exits 0"                   0  "$MB" accounts
check_contains "accounts: returns at least one"    "." "$MB" accounts
check        "mailboxes: exits 0"                  0  "$MB" mailboxes
check_contains "mailboxes: returns INBOX"          "INBOX" "$MB" mailboxes
check        "list: exits 0"                       0  "$MB" list
check        "unread: exits 0"                     0  "$MB" unread
# #9 — Mail matches `mailbox "X" of acc` exactly, so a mailbox written in another case
# (Exchange calls its inbox `Inbox`) used to come back as an AppleScript error that the
# bridge then reported as "No messages". The name is resolved exactly first and only then
# case-insensitively, so a lower-case name must now reach the same mailbox silently.
check_lacks  "list with a lower-case mailbox name"  "AppleScript error" "$MB" list inbox
check_lacks  "unread with a lower-case mailbox name" "AppleScript error" "$MB" unread inbox
check_contains "list with an unknown mailbox says so" "Can't find a mailbox" "$MB" list "Zzyzx_nonexistent_42"
check_contains "search nonexistent: no results"   "No messages" "$MB" search "xyzzy_nonexistent_42"
check_contains "search --all-mailboxes: no results" "No messages" "$MB" search "xyzzy_nonexistent_42" --all-mailboxes
check        "search missing arg: exits 1"         1  "$MB" search
check        "read missing arg: exits 1"           1  "$MB" read
check        "send missing arg: exits 1"           1  "$MB" send
# `send` without --force opens a compose window in Mail for review — nothing here
# can close it again, so that path is not exercised automatically. What is: a send
# that cannot go through must fail fast and take its half-built message with it,
# instead of hanging until the caller gives up and leaving the compose window
# behind (--html-file on a directory makes Mail's `cat` fail after the message was
# already created).
check        "send that fails: exits 1"            1  "$MB" send "test@test.com" "Subject" --html-file "/tmp" --force
# A flag standing where the body should be is not a body: this used to send a
# message whose body was the word "--force".
check        "send without a body: exits 1"         1  "$MB" send "test@test.com" "Subject" --force
check        "delete missing arg: exits 1"         1  "$MB" delete
check_contains "delete dry-run: no --force"       "Dry-run" "$MB" delete "1"
check        "unknown command: exits 1"            1  "$MB" xyzzy

# ─── messages-bridge ──────────────────────────────────────────────

echo ""
echo "messages-bridge"
echo "───────────────"

SB="$BRIDGE_DIR/messages-bridge"

check        "chats: exits 0"                      0  "$SB" chats 3
check        "unread: exits 0"                     0  "$SB" unread 3
check_contains "search nonexistent: no results"    "No messages" "$SB" search "xyzzy_nonexistent_42"
check        "list missing arg: exits 1"           1  "$SB" list
check        "read missing arg: exits 1"           1  "$SB" read
check        "send missing arg: exits 1"           1  "$SB" send
# Nothing in here may send a real message, so `send` is only exercised on the
# paths that refuse BEFORE Messages is asked: no content, a file that is not
# there, a directory in place of a file, and a name no contact carries.
check        "send with nothing to send: exits 1"  1  "$SB" send "test@test.com"
check        "send with a missing file: exits 1"   1  "$SB" send "test@test.com" "text" "/nonexistent/x.png"
check        "send with a directory: exits 1"      1  "$SB" send "test@test.com" "text" "/tmp"
check        "send to an unknown name: exits 1"    1  "$SB" send "Zzyzx Nonexistent Person" "text"
check        "unknown command: exits 1"            1  "$SB" xyzzy

# ─── tmux-bridge ──────────────────────────────────────────────────

echo ""
echo "tmux-bridge"
echo "───────────"

TB="$BRIDGE_DIR/tmux-bridge"

check        "sessions: exits 0"                  0  "$TB" sessions
check        "windows: exits 0"                   0  "$TB" windows
check        "panes: exits 0"                     0  "$TB" panes
check        "read missing arg: exits 1"          1  "$TB" read
check        "unknown command: exits 1"           1  "$TB" xyzzy

# Regression 18.09.2026: shell() waited for tmux before reading its pipe, so any
# capture larger than the pipe buffer (16–64 KB) deadlocked forever. Build a
# pane with well over 64 KB of scrollback and require read/snapshot to return.
# perl's alarm is the timeout (macOS has no `timeout`); a hang exits 142.
TB_TEST_SESSION="bridge-selftest-$$"
if tmux new-session -d -s "$TB_TEST_SESSION" -x 220 -y 50 2>/dev/null; then
    tmux send-keys -t "$TB_TEST_SESSION" \
        "clear; for i in \$(seq 1 1500); do printf 'Zeile %04d %0180d\\n' \$i 0; done" Enter
    sleep 3
    check    "read >64 KB pane: no pipe deadlock"  0  perl -e 'alarm shift; exec @ARGV' 10 "$TB" read "$TB_TEST_SESSION"
    check    "snapshot >64 KB: no pipe deadlock"   0  perl -e 'alarm shift; exec @ARGV' 10 "$TB" snapshot "$TB_TEST_SESSION"
    tmux kill-session -t "$TB_TEST_SESSION" 2>/dev/null
else
    echo "  (skipped large-pane test: could not start a tmux session)"
fi

# ─── apple-bridges-mcp ───────────────────────────────────────────

echo ""
echo "apple-bridges-mcp"
echo "─────────────────"

MCP="$BRIDGE_DIR/apple-bridges-mcp"
MCP_INIT='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test.sh","version":"0"}}}'

# Sends the initialize handshake, then one request, the way an MCP client would
mcp() {
    printf '%s\n' "$MCP_INIT" '{"jsonrpc":"2.0","method":"notifications/initialized"}' "$1" | "$MCP"
}

check_contains "initialize: echoes supported protocol" '"protocolVersion":"2025-11-25"' mcp '{"jsonrpc":"2.0","id":2,"method":"ping"}'
check_contains "tools/list: lists reminders_read"  '"name":"reminders_read"' mcp '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
check_contains "tools/list: lists reminders_write" '"name":"reminders_write"' mcp '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
check_contains "tools/list: marks read tools"      '"readOnlyHint":true' mcp '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
# notes-bridge checks a command's arguments before any AppleScript, so this needs no permission
check_contains "tools/call: runs the bridge"       'notes-bridge read' mcp '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"notes_read","arguments":{"args":["read"]}}}'
check_contains "tools/call unknown tool: -32602"   '"code":-32602' mcp '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"xyzzy","arguments":{"args":[]}}}'
check_contains "tools/call args not array: -32602" '"code":-32602' mcp '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"reminders_read","arguments":{"args":"lists"}}}'
check_contains "unknown method: -32601"            '"code":-32601' mcp '{"jsonrpc":"2.0","id":2,"method":"xyzzy"}'

# The server refuses a command from the other side before the bridge runs. The list
# name does not exist, so even a broken check could not delete anything.
check_contains "read tool refuses a write command" 'belongs to reminders_write' mcp '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"reminders_read","arguments":{"args":["delete-list","bridge-selftest-nonexistent"]}}}'
check_contains "write tool refuses a read command" 'belongs to reminders_read'  mcp '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"reminders_write","arguments":{"args":["lists"]}}}'
check_contains "tool refuses an unknown command"   'Unknown command'            mcp '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"reminders_read","arguments":{"args":["xyzzy"]}}}'
check_contains "tool refuses empty args"           'No command given'           mcp '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"reminders_read","arguments":{"args":[]}}}'

# #7 follow-up — tmux is split like every other bridge. `write` types into any pane, so it
# stays alone on the write side and reading a pane no longer needs that approval.
check_contains "tools/list: lists calls_read"      '"name":"calls_read"'  mcp '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
check_lacks    "tools/list: has no calls_write"    '"name":"calls_write"' mcp '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
check_contains "calls_read runs the bridge"        'call'                 mcp '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"calls_read","arguments":{"args":["recent","3"]}}}'
check_contains "tools/list: lists tmux_read"       '"name":"tmux_read"'   mcp '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
check_contains "tmux_read refuses write"           'belongs to tmux_write' mcp '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"tmux_read","arguments":{"args":["write"]}}}'
check_contains "tmux_write refuses snapshot"       'belongs to tmux_read'  mcp '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"tmux_write","arguments":{"args":["snapshot"]}}}'

# #7 follow-up — a flag that writes, on a command that reads: the side check looks at args[0]
# only, so `--mark-read` would walk past it. Refused before the bridge runs, so no mail is
# touched by this test.
check_contains "read tool refuses a writing flag"  'changes data'          mcp '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"mail_read","arguments":{"args":["read","1","INBOX","--mark-read"]}}}'
check_contains "the flag is named in the refusal"  'mark-read'             mcp '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"mail_read","arguments":{"args":["read","1","--mark-read"]}}}'

# Every command in a bridge's usage must be on a side; one on neither side is unreachable over MCP
MCP_TOOLS=$(mcp '{"jsonrpc":"2.0","id":2,"method":"tools/list"}')
MCP_MISSING=""
for bin in "$BRIDGE_DIR"/*-bridge; do
    name=$(basename "$bin")
    for cmd in $("$bin" 2>&1 | awk -v b="$name" '$1 == b { print $2 }' | sort -u); do
        echo "$MCP_TOOLS" | grep -qE "$name $cmd( |\\\\n|\")" || MCP_MISSING="$MCP_MISSING $name:$cmd"
    done
done
if [ -z "$MCP_MISSING" ]; then
    echo -e "  ${green}✓${reset} tools/list: every bridge command is on a side"; PASS=$((PASS + 1))
else
    echo -e "  ${red}✗${reset} tools/list: every bridge command is on a side"
    echo "    → missing:$MCP_MISSING"; FAIL=$((FAIL + 1))
fi

# A usage line belongs to one side only, wrapped lines included (messages `send` spans two)
MCP_SHARED=$(echo "$MCP_TOOLS" | perl -MJSON::PP -ne '
    my $r = eval { decode_json($_) } or next;
    my %desc = map { $_->{name} => $_->{description} } @{ $r->{result}{tools} || [] };
    for my $read (grep { /_read$/ } keys %desc) {
        (my $write = $read) =~ s/_read$/_write/;
        my %on_write = map { $_ => 1 } grep { /^\s/ } split /\n/, ($desc{$write} // "");
        print "$read: $_\n" for grep { $on_write{$_} } split /\n/, $desc{$read};
    }')
if [ -z "$MCP_SHARED" ]; then
    echo -e "  ${green}✓${reset} tools/list: no usage line on both sides"; PASS=$((PASS + 1))
else
    echo -e "  ${red}✗${reset} tools/list: no usage line on both sides"
    echo "$MCP_SHARED" | sed 's/^/    → /'; FAIL=$((FAIL + 1))
fi

# #7 follow-up — every flag on a read side must be a known read-only one. The command lists
# are tested above, but a flag is what gets past them: `--mark-read` did. A new flag on a read
# command fails here until it is either listed as read-only or refused in `deniedReadFlags`.
MCP_READ_FLAGS_OK="--all --all-mailboxes --max --since --unread --raw --mid --html"   # read-only flags of the read sides
MCP_READ_FLAGS_DENIED="--mark-read"                            # writing flags, refused by the server
MCP_FLAGS=$(echo "$MCP_TOOLS" | perl -MJSON::PP -ne '
    my $r = eval { decode_json($_) } or next;
    for my $t (grep { $_->{name} =~ /_read$/ } @{ $r->{result}{tools} || [] }) {
        while ($t->{description} =~ /(--[a-z][a-z-]*)/g) { print "$t->{name} $1\n" }
    }' | sort -u)
MCP_UNKNOWN_FLAGS=""
MCP_UNREFUSED=""
while read -r tool flag; do
    [ -z "$flag" ] && continue
    case " $MCP_READ_FLAGS_OK " in *" $flag "*) continue ;; esac
    case " $MCP_READ_FLAGS_DENIED " in
        *" $flag "*)
            # Listed as writing: the server must refuse it on this read tool.
            refusal=$(mcp "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"$tool\",\"arguments\":{\"args\":[\"read\",\"1\",\"$flag\"]}}}")
            echo "$refusal" | grep -q "changes data" || MCP_UNREFUSED="$MCP_UNREFUSED $tool $flag"
            continue ;;
    esac
    MCP_UNKNOWN_FLAGS="$MCP_UNKNOWN_FLAGS $tool $flag"
done <<EOF
$MCP_FLAGS
EOF
if [ -z "$MCP_UNKNOWN_FLAGS" ] && [ -z "$MCP_UNREFUSED" ]; then
    echo -e "  ${green}✓${reset} tools/list: every flag on a read side is read-only or refused"; PASS=$((PASS + 1))
else
    echo -e "  ${red}✗${reset} tools/list: every flag on a read side is read-only or refused"
    [ -n "$MCP_UNKNOWN_FLAGS" ] && echo "    → unclassified:$MCP_UNKNOWN_FLAGS"
    [ -n "$MCP_UNREFUSED" ] && echo "    → listed as writing but NOT refused:$MCP_UNREFUSED"
    FAIL=$((FAIL + 1))
fi

# #7 follow-up — the 256 KB ceiling. Needs a bridge that talks too much, so this runs against a
# throwaway directory with a fake notes-bridge beside a copy of the server; the real bridges and
# the real install are untouched.
MCP_BIG_DIR=$(mktemp -d)
cp "$MCP" "$MCP_BIG_DIR/" 2>/dev/null
cat > "$MCP_BIG_DIR/notes-bridge" <<'FAKE'
#!/bin/bash
[ $# -eq 0 ] && { printf 'Usage:\n  notes-bridge read <title>\n'; exit 0; }
perl -e 'print "x" x 300000'
FAKE
chmod +x "$MCP_BIG_DIR/notes-bridge"
MCP_BIG=$(printf '%s\n' "$MCP_INIT" '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"notes_read","arguments":{"args":["read","x"]}}}' \
    | "$MCP_BIG_DIR/apple-bridges-mcp" | tail -1)
MCP_BIG_LEN=${#MCP_BIG}
if echo "$MCP_BIG" | grep -q "Output cut after 256 KB" && [ "$MCP_BIG_LEN" -lt 280000 ]; then
    echo -e "  ${green}✓${reset} tools/call: output over 256 KB is cut and says so"; PASS=$((PASS + 1))
else
    echo -e "  ${red}✗${reset} tools/call: output over 256 KB is cut and says so"
    echo "    → response was $MCP_BIG_LEN chars, cut notice: $(echo "$MCP_BIG" | grep -c 'Output cut')"
    FAIL=$((FAIL + 1))
fi
rm -rf "$MCP_BIG_DIR"

# ─── Summary ─────────────────────────────────────────────────────

echo ""
echo "────────────────────────────────"
TOTAL=$((PASS + FAIL))
if [ "$FAIL" -eq 0 ]; then
    echo -e "${green}All $TOTAL tests passed.${reset}"
    exit 0
else
    echo -e "${red}$FAIL/$TOTAL tests failed.${reset}"
    exit 1
fi
