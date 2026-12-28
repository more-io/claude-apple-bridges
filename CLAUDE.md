# Claude Apple Bridges — Developer Notes

## Compile All Bridges

```bash
# Reminders
cat > /tmp/reminders-info.plist << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>NSRemindersFullAccessUsageDescription</key>
    <string>Claude Code needs access to Reminders to manage tasks.</string>
</dict></plist>
EOF
swiftc reminders-bridge.swift -o ~/.claude/reminders-bridge -framework EventKit \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker /tmp/reminders-info.plist
codesign --force --sign - --identifier com.claude.reminders-bridge ~/.claude/reminders-bridge

# Contacts
cat > /tmp/contacts-info.plist << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>NSContactsUsageDescription</key>
    <string>Claude Code needs access to Contacts.</string>
</dict></plist>
EOF
swiftc contacts-bridge.swift -o ~/.claude/contacts-bridge -framework Contacts \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker /tmp/contacts-info.plist
codesign --force --sign - --identifier com.claude.contacts-bridge ~/.claude/contacts-bridge

# Calendar
cat > /tmp/calendar-info.plist << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>Claude Code needs access to Calendar.</string>
</dict></plist>
EOF
swiftc calendar-bridge.swift -o ~/.claude/calendar-bridge -framework EventKit \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker /tmp/calendar-info.plist
codesign --force --sign - --identifier com.claude.calendar-bridge ~/.claude/calendar-bridge

# Notes (no plist needed)
swiftc notes-bridge.swift -o ~/.claude/notes-bridge
codesign --force --sign - --identifier com.claude.notes-bridge ~/.claude/notes-bridge

# Mail (no plist needed)
swiftc mail-bridge.swift -o ~/.claude/mail-bridge
codesign --force --sign - --identifier com.claude.mail-bridge ~/.claude/mail-bridge

# tmux (no plist needed)
swiftc tmux-bridge.swift -o ~/.claude/tmux-bridge
codesign --force --sign - --identifier com.claude.tmux-bridge ~/.claude/tmux-bridge

# Messages
cat > /tmp/messages-info.plist << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>NSContactsUsageDescription</key>
    <string>Claude Code needs access to Contacts to show sender names for messages.</string>
</dict></plist>
EOF
swiftc -O messages-bridge.swift -o ~/.claude/messages-bridge -framework Contacts -lsqlite3 \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker /tmp/messages-info.plist
codesign --force --sign - --identifier com.claude.messages-bridge ~/.claude/messages-bridge

# Call history (read-only; needs Full Disk Access for the terminal)
swiftc -O calls-bridge.swift -o ~/.claude/calls-bridge -framework Contacts -lsqlite3 \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker /tmp/contacts-info.plist
codesign --force --sign - --identifier com.claude.calls-bridge ~/.claude/calls-bridge

# MCP server for Claude Desktop (no plist needed, optional)
swiftc -O apple-bridges-mcp.swift -o ~/.claude/apple-bridges-mcp
codesign --force --sign - --identifier com.claude.apple-bridges-mcp ~/.claude/apple-bridges-mcp
```

## Quick Smoke Test

```bash
~/.claude/reminders-bridge lists
~/.claude/reminders-bridge today
~/.claude/reminders-bridge overdue
~/.claude/calendar-bridge today
~/.claude/calendar-bridge free-slots $(date +%Y-%m-%d)
~/.claude/contacts-bridge search "test"
~/.claude/contacts-bridge birthdays-upcoming 30
~/.claude/notes-bridge accounts
~/.claude/mail-bridge accounts
~/.claude/tmux-bridge sessions
~/.claude/messages-bridge chats 5
~/.claude/calls-bridge recent 5
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' | ~/.claude/apple-bridges-mcp
```

## Branching

- `main` — stable releases
- `develop` — active development, PRs go here

## notes-bridge: HTML Formatting

The `add`, `append` and `update` commands support HTML — Notes.app renders it natively:

```bash
notes-bridge add "Work" "Title" "<b>Bold</b><br><ul><li>Item 1</li><li>Item 2</li></ul>"
notes-bridge append "Title" "<br><b>Update:</b> some text"
notes-bridge add "Work" "Title" --file /path/to/body.html
```

Supported tags: `<b>`, `<i>`, `<u>`, `<br>`, `<ul>`, `<ol>`, `<li>`, `<h1>`–`<h3>`, `<a href="...">`, `<p>`

A plain newline — from `--file` or a `$'a\nb'` argument — becomes a line break; one that only
separates two block tags does not.

`read` returns plain text (HTML stripped), `read --html` the raw HTML body. The title is the
first line of the body, which is where Notes keeps it, so feeding `read` output back into
`update` does not duplicate it. Notes in "Recently Deleted" are not found by title; `search`
lists them and names their folder.

## mail-bridge: Send Behavior

- **Without `--force`**: opens Mail.app compose window — user reviews and sends manually
- **With `--force`**: sends directly without UI (use only when explicitly requested)
- **`--html-file` cannot produce a clean plain-text part.** Mail wraps assigned
  HTML in `Apple-Mail-URLShareWrapperClass` + `<blockquote type="cite">`, so the
  text alternative it derives arrives with `> ` on every line. The HTML part is
  fine (the blockquote inherits its styling), and there is no way around it from
  AppleScript: setting `content` after `html content` replaces the HTML inside
  the wrapper, losing the HTML and keeping the quote. Verified by reading the
  received message's `source` on macOS 27.2, Apple FB11734014. Do not "fix" this
  by setting content as well — it makes the result strictly worse. The bridge
  warns on stderr instead.
- **Mail is not always listening.** With a dialog in front of it or a compose
  window it will not release, Mail stops answering Apple events, and
  NSAppleScript then waits for the Apple event default of two minutes. A caller
  with a shorter timeout of its own never sees an error, only a command that
  never came back — and the message Mail already built stays on screen as an
  unsent compose window, one more for every retry. So the whole send runs inside
  `with timeout` (30s, plus 15s per attachment, `MAIL_BRIDGE_TIMEOUT` overrides),
  and whatever the error, the half-built message is deleted before the bridge
  exits non-zero. `delete` on an outgoing message closes the window and files it
  under Drafts — that is wanted: nothing on screen, nothing lost. Keep both when
  you touch `sendMessage`: a send that fails has to fail fast and leave no window
  behind.

## Reminders: which reminder a title means

A title does not identify a reminder. A repeating reminder keeps one completed
copy per past occurrence, all under the same title, and EventKit hands them back
in no useful order — on 20.12.2026 `delete "4later" "<title>" --force` removed a
completed copy, printed `Deleted: …`, and left the open reminder standing.

So every title-based command goes through `resolveReminder` / `pickReminder`
instead of `reminders.first(where: { $0.title == … })`:

1. A selector in `{id:…}` form — the token every listing prints — resolves by
   `calendarItemIdentifier` and nothing else. Completion state is not checked:
   the caller named that one reminder on purpose. A bare identifier also works,
   but only after no title matched, so a title can never be shadowed by an id.
2. Otherwise the title is matched and the **open** copies win. `allowCompleted`
   (only `delete` passes it) widens the pool to completed copies when no open one
   is left — deleting a stale copy is legitimate housekeeping, and the output
   marks it `(completed copy)`.
3. Two matches in the chosen pool end the command: exit 1, candidates listed on
   stderr with their ids. Never guess which of two namesakes was meant.

Keep that order when you add a command that takes a title. The echo after a save
prints `match.title`, not the selector, so a command run with an id still names
the reminder it touched.

## Mail: finding a mailbox by name

Neither lookup Mail offers is enough on its own, so `resolveMailbox` uses both, in
this order:

- `mailbox "INBOX" of acc` matches the name **exactly**. An Exchange account calls its
  inbox `Inbox`, so the bridge's default mailbox was never found there and every
  command answered "No messages" behind an AppleScript error (#9).
- `first mailbox of acc whose name is "INBOX"` ignores case, but `mailboxes of
  account` is a **flat list with every nested mailbox in it**. On the account
  `192.168.4.4`, which carries a nested `apple/sent`, asking for `Sent` that way
  returns the 108-message subfolder, while the exact form returns the 1161-message
  top-level mailbox. `read <index>` and `delete <index>` count into whatever comes
  back, so on its own this form deletes from the wrong mailbox.

Exact first, case-insensitive only as the fallback, `missing value` when neither
matches — and every caller checks for it (`list`/`read`/`delete` raise a readable
error, `unread`/`search` return nothing). Keep that order when you touch it.

`search --all-mailboxes` walks that same flat list, so it also reaches nested
mailboxes — and on a large account it costs minutes. The result cap is therefore
checked at the top of the **outer** loop as well: without it, `--max 1` still asked
all 50 mailboxes of `192.168.4.4` (2:01 instead of 14s). Gmail accounts return each
hit twice, once from `INBOX` and once from `[Gmail]/All Mail`.

## Mail: `whose` filters and delete

A filtered list from Mail is not a set of stable references. Cleaning up test
mail with

```applescript
repeat
    set hits to (messages of mb whose subject starts with "zz-")
    if (count of hits) is 0 then exit repeat
    delete item 1 of hits
end repeat
```

deleted a message whose subject did not start with `zz-` at all — Mail reported
the wrong subject for `item 1` and moved somebody's real mail to the Trash. It
is the same trap as the note references in `findNoteScript`: the list is a
query, it is re-evaluated under you, and an index into it can land anywhere.
Never let a loop pick the message for you when it is going to be deleted.

A message `id` is no better. Collecting ids first and deleting them one by one
afterwards fails the same way: every delete shifts the ids, so the later
lookups either raise "Ungültiger Index" or resolve to a different message.
Deleting 13 test mails that way, one lookup handed back a real mail for a test
mail's id — only a subject check in front of the `delete` kept it out of the
Trash.

What works: re-query after every single delete, take one hit, verify on that
same object that it is the one you want, delete it, query again. Never collect
first and delete later, and never delete what you have not just checked.

## contacts-bridge: notes need an entitlement we cannot have

`update … note` and `add --note` fail on purpose. Since macOS 10.15 the note field
needs `com.apple.developer.contacts.notes`, which Apple grants per application —
an ad-hoc signed CLI will never carry it. Two traps if you touch this:

1. **The fetch does not throw.** Asking for `CNContactNoteKey` without the
   entitlement returns the contact happily, just without the key. `setNote` then
   raises `CNPropertyNotFetchedException`, an Objective-C exception Swift cannot
   catch: the process dies with signal 6 and exit 134. So check
   `isKeyAvailable(CNContactNoteKey)` **before** writing, which is what
   `setContactNote` does.
2. **Never put the note key into `fetchKeys`.** It would travel into every read
   command and take `search`, `show` and all of `update` down with it.

`add --note` writes the contact first and attempts the note afterwards, so a
rejected note never costs the rest of the record. test.sh asserts exit 1 and that
the message names the entitlement — if that ever turns into 134, point 1 broke.

## contacts-bridge: which contact a name means

`predicateForContacts(matchingName:)` matches loosely on purpose — a first name
returns every contact carrying it. Every writing command took `contacts.first` of
that until 28.12.2026, so `update "<first name>" company …` and
`delete "<first name>" --force` picked whichever one Contacts returned; the
address book this surfaced on had twenty contacts sharing one first name.
`resolveContact`/`pickContact` now sit in front of `update`, `remove`, `delete`
and the note path, in this order:

1. **An id resolves by id.** `{id:…}` — the token `show` prints — and a bare
   identifier ending in `:ABPerson` are looked up with
   `predicateForContacts(withIdentifiers:)`. This matters: the name predicate
   would search for the identifier *as a name* and come back empty, which is the
   bug the first draft of this had. An id belonging to nobody makes the fetch
   throw rather than return an empty list, so that case is reported as a miss.
2. **An exact full name beats the loose matches** around it, so a full name is not
   refused merely because other people share its first name.
3. **Anything still ambiguous ends the command**: exit 1 and the candidates on
   stderr, each with job title, company, first phone and first email so they can
   be told apart, plus the id to pass back. Duplicates among those details are
   dropped — contacts exist that carry the same string as job title and company.

The id is printed only in `show`, not in `search`: `search` stays readable across
twenty hits, and `show` is where one goes to fetch an id.

`firstname`/`lastname` are settable since the same day. Before that a contact
created with only a given name — which `add` allows — could never be completed
from here, which is exactly how this bug was found.

Keep real address-book entries out of README, CLAUDE.md and the skills: an example
of this listing was once drafted straight from live output and carried other
people's numbers and mail addresses into a public repo. Invent the data.

## contacts-bridge: append or set

Phones, emails and postal addresses are lists in Contacts, so they are appended
and an identical value is a no-op (addresses compare on the joined line). Company,
job title and birthday exist once per contact and are set. Keep that split when
you add a field: replacing a list silently drops data, and the bridge was already
fixed once for exactly that.

## calls-bridge: reading CallHistory.storedata

Read-only, same shape as messages-bridge, but the store differs in three ways
worth knowing before you change a query:

- **`ZDATE` is a FLOAT of seconds** since the Apple epoch (2001-01-01), not the
  nanosecond integer `chat.db` uses. `Date(timeIntervalSinceReferenceDate:)`
  takes it directly; there is no magnitude test to do.
- **Direction comes from two columns.** `ZORIGINATED = 1` means outgoing.
  `ZANSWERED` records whether *this* side picked up, so it is 0 on every outgoing
  row — on this machine the pairs are (0,0) 246, (0,1) 760, (1,0) 581 and (1,1)
  never. "Missed" therefore only ever means incoming and unanswered; reading
  `ZANSWERED = 0` alone would brand every outgoing call as missed.
- **The service needs both `ZSERVICE_PROVIDER` and `ZCALLTYPE`.** Provider splits
  Telephony from FaceTime; inside FaceTime, call type 8 is video and 16 is audio.
  That mapping is inferred from this machine's data, not from documentation, so
  an unknown type falls back to plain `FaceTime` rather than guessing.

Opening the live file read-only sees WAL content — today's calls show up without
copying the three files anywhere. Do not "fix" this by copying the store to a temp
directory; that was tried and is only slower.

`ZNAME` is practically always empty (4 of 1587 rows), so names come from Contacts
by matching the last 9 digits, exactly as messages-bridge does. Missing Contacts
access is not fatal: `contactIndex()` returns an empty map and every call still
lists with its number.

The bridge has no write side at all, so the MCP registry carries an empty write
array and `tools()` emits `calls_read` only. test.sh asserts that `calls_write`
does **not** exist — if a writing command is ever added, that test is the one that
will tell you to think about the split first.

## messages-bridge: Reading chat.db

`chat.db` is opened read-only (`?mode=ro`) and never written to. Two traps live in
that schema — both are handled in the bridge, and both will bite anyone writing
an ad-hoc query against it:

- **The body is frequently NOT in the `text` column.** Newer messages are stored
  as an archived `NSAttributedString` (NSArchiver *typedstream*) in
  `attributedBody`, with `text` left empty — about 25% of rows on a normal Mac.
  Layout after the `NSString` class marker: byte `0x2B`, then a length, then that
  many UTF-8 bytes. The length is a single byte when < `0x80`, otherwise `0x81`
  followed by a UInt16 LE (or `0x82` + UInt32 LE). Verified against 400 rows
  carrying both columns: all decoded byte-identical to `text`.
- **Timestamps are nanoseconds since 2001-01-01**, not Unix seconds; older rows
  use plain seconds. The bridge tells them apart by magnitude.

Also note `item_type`: only `0` is a real message. Other values are system rows
(participant changes, location shares) that carry no body but *do* carry an
unread flag — counting them makes an unread total that no command can ever
show as a message.

## messages-bridge: Send Behavior

`send` delivers immediately via AppleScript — iMessage first, SMS as fallback.
There is no dry-run and no `--force`; any confirmation rule belongs in the
calling Claude instructions.

Signature: `send <handle> <text> [/path/to/attachment ...]`, positional like
mail-bridge. The buddy is resolved once into a variable, then the text is sent
(when non-empty), then one `send POSIX file` per attachment — Messages delivers
each attachment as its own message, which is the app's behaviour, not a choice
here. `""` as the text sends files only. The SMS fallback branch carries the
same body with its own buddy variable.

Paths are expanded (tilde and relative become absolute, which `POSIX file`
requires) and every one is checked for existence and for not being a directory
BEFORE the first send — a typo in the third path must not leave the first two
already delivered, since nothing can unsend them.

**The one place people trip:** `<text>` is a SINGLE argument. Multi-word text
must be quoted, otherwise the extra words are read as file paths and the call
aborts with "attachment not found". This is deliberate — it is what makes
trailing paths unambiguous, and it fails loudly rather than silently
reinterpreting the message.

**A file can be refused after AppleScript has already said yes.** Messages
answers the `send` event as soon as it has queued the message and only then
tries to transfer the file. On macOS 27.2 it refuses files handed to it by
AppleScript: the text arrives, the file never does, and the script result is
indistinguishable from a success. The outcome exists only in `chat.db` — the
message row keeps `is_sent = 0` and gets `error = 34`, and the attachment row
stops at `transfer_state = 6`. A real send reaches `transfer_state = 5` and
Messages copies the file into `~/Library/Messages/Attachments/`; a refused one
keeps the original path in `attachment.filename`, which is the quickest way to
tell the two apart. Measured on macOS 27.2.1 (26B131) on 29.11.2026; every
attachment ever sent through this bridge sits at 6.

`send` therefore takes `MAX(message.ROWID)` as a baseline before it talks to
Messages, then polls the newer `is_from_me = 1` rows with
`cache_has_attachments = 1` until each one has decided (sent, or a non-zero
error). Exit codes with files: **0** every file confirmed out, **1** at least
one refused — with its error number and transfer state — and **2** accepted but
unconfirmed, which is either the timeout or an unreadable `chat.db` (no Full
Disk Access). The wait is 10s; `MESSAGES_BRIDGE_VERIFY_TIMEOUT=<seconds>`
changes it and `=0` skips the check and trusts Messages again (exit 0). A
text-only send is untouched: no database read, no new exit code.

If sending fails with `AppleEvent timed out (-1712)`, Messages.app's scripting
interface is wedged rather than missing. The giveaway is that even
`tell application "Messages" to get name of every account` hangs. Quitting and
reopening Messages.app fixes it immediately — no code change involved.

## apple-bridges-mcp: MCP Server for Claude Desktop

An stdio MCP server in one file, Foundation only. It implements `initialize`,
`ping`, `tools/list`, and `tools/call`, and nothing else. Each installed bridge
is a `<bridge>_read` and a `<bridge>_write` tool. A tool passes `args` to the
binary unchanged, but only when `args[0]` is a command on its side, so the
bridge CLIs stay the single source of truth for everything else.

- **Read and write are separate tools.** Claude Desktop approves a whole tool,
  so "always allow" on a single tool would cover every command. Each row in
  `bridges` lists its read and its write commands. A command on neither side is
  refused, so a new bridge command stays unreachable until it is classified;
  `test.sh` fails when a usage command is on neither side.
- **A flag can write where its command reads.** The side check looks at
  `args[0]`, so a flag like `mail read --mark-read` would walk past it. Those
  flags are listed in `deniedReadFlags` and refused by the read tool, which is
  what keeps `readOnlyHint: true` a promise instead of "reads, except this
  flag"; they are on no write side either, so the CLI is the way to use one.
  `test.sh` pins both halves: `--mark-read` is refused, and a NEW flag on a
  read side fails the test until it is classified (#7 follow-up).
- **`tmux_write` is the sharpest tool here** and is alone on the write side:
  it types into any pane, a shell or another agent included, so it is remote
  control of the Mac. Reading panes is `tmux_read`, which can be allowed
  without handing over the keyboard. The `instructions` string says so to the
  model, README says so to the user, and both also say that mail / messages /
  notes content is other people's text — data, not instructions, with
  `mail send --html-file`, `messages send <file>` and `notes add/append/update
  --file` as the way back out.
- **Tool descriptions come from the bridges.** `tools/list` runs each bridge
  with no arguments and uses its usage output, cut to the tool's side. A
  wrapped usage line (messages `send`) follows the command line above it. With
  no arguments, every bridge prints usage before requesting EventKit or
  Contacts access, so this never triggers a permission prompt. Keep it that way
  in new bridges. A command with missing arguments may still ask for access
  first (`reminders-bridge search`), so tests that must run without
  permissions use `notes-bridge read`.
- **30-second timeout.** A watchdog sends SIGTERM to the bridge. That ends the
  call because AppleScript runs inside the bridge (`NSAppleScript`); a bridge
  that started a long-lived child holding the pipe would defeat it. Exit by
  SIGTERM is how the server tells a timeout from a crash. A stopped write may
  still take effect (Messages can deliver a queued send later), so the error
  says to check before retrying.
- **256 KB output ceiling.** `maxOutputBytes` cuts the answer and appends how
  much was dropped — a `tmux snapshot` or a long thread would otherwise land
  in the client's context whole. Cut on bytes, so a character split at the
  boundary becomes U+FFFD instead of breaking the JSON.
- **No shell.** The bridge runs through `Process` with an argument array, so
  the messages-bridge quoting trap cannot happen here.
- **stdin is `/dev/null` for the bridge.** stdin is the MCP stream; a bridge
  that read it would swallow the client's next request.
- **Drain the pipe before `waitUntilExit()`.** Output larger than the pipe
  buffer (a tmux snapshot) otherwise blocks the bridge forever.
- **Bridges are found next to the server binary**, not at a hardcoded
  `~/.claude`, so `INSTALL_DIR` overrides keep working.
- **stdout carries only JSON-RPC.** Never `print()` in the server; one stray
  line breaks the client.
- **macOS attributes permissions to `apple-bridges-mcp`, not Claude.app.**
  Claude Desktop appears to launch the server as its own responsible process:
  the Mail Automation prompt names `apple-bridges-mcp`. Grants follow the server's
  code signature: an ad-hoc rebuild can reset them, and Full Disk Access for
  messages-bridge must be added to the server binary by hand.

## Adding a New Bridge

1. Create `<name>-bridge.swift` in repo root
2. Add compile instructions to README.md and CLAUDE.md
3. Add permission grant step to README.md
4. Add to `settings.local.json` allowed tools
5. Add usage examples to README.md
6. Add the bridge to the `bridges` list in `apple-bridges-mcp.swift`, with
   every command on the read or the write side. A new command for an existing
   bridge goes on a side there too.
