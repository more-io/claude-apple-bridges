#!/usr/bin/env swift

// mail-bridge.swift
// A small CLI bridge for Claude Code to access Apple Mail via NSAppleScript.
// Copyright © 2026 Tobias Stöger (tstoegi). Licensed under the MIT License.
// Usage:
//   mail-bridge accounts                               - List all accounts
//   mail-bridge mailboxes [account]                    - List mailboxes (default: first account)
//   mail-bridge list [mailbox] [account] [count]       - List recent messages (default: INBOX, 20)
//   mail-bridge unread [mailbox] [account]             - List unread messages (default: INBOX)
//   mail-bridge search <query> [account]               - Search subject/sender in INBOX, or every mailbox with --all-mailboxes
//   mail-bridge read <index> [mailbox] [account]       - Read message by index
//   mail-bridge read --mid <message-id> [account]      - Read by RFC822 message-id (from search output)
//   mail-bridge send <to> <subject> <body>             - Send a new email (plain text)
//   mail-bridge send <to> <subject> --html-file <path>  - Send HTML email from file
//   mail-bridge delete <index> [mailbox] [account] [--force]  - Move message to Trash

import Foundation

// MARK: - String Helpers

// Escape strings for safe interpolation inside AppleScript double-quoted strings.
func escapeForAppleScript(_ string: String) -> String {
    string
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
}

/// AppleScript statements that resolve a mailbox of `acc` into the variable `mb`.
///
/// Two lookups, in this order, because each one alone is wrong. `mailbox "X" of acc`
/// matches the name exactly, so an Exchange account whose inbox is called `Inbox` is
/// never found when the bridge asks for `INBOX` (#9). `first mailbox of acc whose name
/// is "X"` ignores case, but an account's `mailboxes` is a FLAT list with every nested
/// mailbox in it: on an account that carries a nested `apple/sent`, that form answers
/// "Sent" with the 108-message subfolder instead of the 1161-message top-level mailbox
/// the exact form returns — and `read`/`delete` index into whatever comes back. So the
/// exact name wins and the case-insensitive search is only the fallback. `mb` stays
/// `missing value` when neither finds anything; every caller checks for it.
func resolveMailbox(_ mailbox: String) -> String {
    let name = escapeForAppleScript(mailbox)
    return """
    set mb to missing value
            try
                set mb to mailbox "\(name)" of acc
            on error
                try
                    set mb to first mailbox of acc whose name is "\(name)"
                end try
            end try
    """
}

// Parse --since values like "7", "7d", "1w", "1m" or a YYYY-MM-DD date.
// Returns number of days (0 = no filter). Anything unparseable yields 0.
func parseDaysArg(_ raw: String) -> Int {
    let trimmed = raw.trimmingCharacters(in: .whitespaces).lowercased()
    if trimmed.isEmpty { return 0 }
    // Bare integer or with suffix d/w/m
    if let n = Int(trimmed) { return max(0, n) }
    let suffix = trimmed.last!
    let body = String(trimmed.dropLast())
    if let n = Int(body) {
        switch suffix {
        case "d": return max(0, n)
        case "w": return max(0, n * 7)
        case "m": return max(0, n * 30)
        default: break
        }
    }
    // YYYY-MM-DD → days between then and today (never negative).
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd"
    formatter.timeZone = .current
    if let d = formatter.date(from: trimmed) {
        let days = Calendar.current.dateComponents([.day], from: d, to: Date()).day ?? 0
        return max(0, days)
    }
    return 0
}

// Normalize typographic quotes to ASCII equivalents for reliable matching.
func normalizeQuotes(in string: String) -> String {
    string
        .replacingOccurrences(of: "\u{2018}", with: "'")
        .replacingOccurrences(of: "\u{2019}", with: "'")
        .replacingOccurrences(of: "\u{201C}", with: "\"")
        .replacingOccurrences(of: "\u{201D}", with: "\"")
}

// MARK: - AppleScript Runner

func runScript(_ source: String) -> NSAppleEventDescriptor? {
    var errorInfo: NSDictionary?
    guard let script = NSAppleScript(source: source) else { return nil }
    let result = script.executeAndReturnError(&errorInfo)
    if let error = errorInfo {
        let message = error[NSAppleScript.errorMessage] as? String ?? "Unknown error"
        fputs("AppleScript error: \(message)\n", stderr)
        return nil
    }
    return result
}

func descriptorToStrings(_ descriptor: NSAppleEventDescriptor?) -> [String] {
    guard let desc = descriptor else { return [] }
    if desc.numberOfItems > 0 {
        var items: [String] = []
        for i in 1...desc.numberOfItems {
            if let item = desc.atIndex(i)?.stringValue {
                items.append(item)
            }
        }
        return items
    }
    if let value = desc.stringValue, !value.isEmpty {
        return [value]
    }
    return []
}

// MARK: - Commands

func listAccounts() {
    let result = runScript("""
        tell application "Mail"
            set out to {}
            repeat with acc in accounts
                set end of out to name of acc
            end repeat
            return out
        end tell
    """)
    let accounts = descriptorToStrings(result)
    if accounts.isEmpty {
        print("No accounts found.")
    } else {
        accounts.forEach { print($0) }
    }
}

func listMailboxes(account: String) {
    let accountClause = account.isEmpty
        ? "item 1 of accounts"
        : "account \"\(escapeForAppleScript(account))\""
    let result = runScript("""
        tell application "Mail"
            set out to {}
            repeat with mb in mailboxes of \(accountClause)
                set end of out to name of mb
            end repeat
            return out
        end tell
    """)
    let mailboxes = descriptorToStrings(result)
    if mailboxes.isEmpty {
        fputs("No mailboxes found\(account.isEmpty ? "" : " for '\(account)'")\n", stderr)
        exit(1)
    }
    mailboxes.forEach { print($0) }
}

func listMessages(mailbox: String, account: String, count: Int) {
    let accountClause = account.isEmpty
        ? "item 1 of accounts"
        : "account \"\(escapeForAppleScript(account))\""
    let result = runScript("""
        tell application "Mail"
            set out to {}
            set acc to \(accountClause)
            \(resolveMailbox(mailbox))
            if mb is missing value then error "Can't find a mailbox called '\(escapeForAppleScript(mailbox))' in this account"
            set msgs to messages of mb
            set msgCount to count of msgs
            if msgCount is 0 then return out
            set endIdx to \(count)
            if endIdx > msgCount then set endIdx to msgCount
            repeat with i from 1 to endIdx
                set m to item i of msgs
                set isRead to read status of m
                set readMark to ""
                if isRead is false then set readMark to " [UNREAD]"
                set d to date received of m
                set mo to month of d as integer as string
                set da to day of d as string
                set entry to (i as text) & ". " & subject of m & readMark & " — " & sender of m & " (" & mo & "/" & da & ")"
                set end of out to entry
            end repeat
            return out
        end tell
    """)
    let messages = descriptorToStrings(result)
    if messages.isEmpty {
        print("No messages in '\(mailbox)'.")
    } else {
        messages.forEach { print($0) }
    }
}

// Ask Mail.app to filter unread messages itself via `whose read status is false`
// instead of iterating and checking every message from Swift. For large INBOXes
// this is orders of magnitude faster — each AppleScript property access is an
// IPC round-trip, so the old approach scaled linearly with total mail count.
// Batch-fetches subject/sender/date as lists so we pay 3 round-trips total.
func listUnreadForAccount(mailbox: String, accountClause: String, maxResults: Int, sinceDays: Int, accountPrefix: String) -> [String] {
    let dateFilter = sinceDays > 0
        ? " and date received ≥ ((current date) - \(sinceDays) * days)"
        : ""
    let prefixLiteral = accountPrefix.isEmpty ? "" : "[\(escapeForAppleScript(accountPrefix))] "

    let result = runScript("""
        tell application "Mail"
            set out to {}
            try
                set acc to \(accountClause)
            on error
                return out
            end try
            \(resolveMailbox(mailbox))
            if mb is missing value then return out
            try
                set unreadMsgs to (messages of mb whose read status is false\(dateFilter))
            on error
                return out
            end try
            set n to count of unreadMsgs
            if n is 0 then return out
            set endIdx to \(maxResults)
            if endIdx > n then set endIdx to n
            -- Iterate the already-filtered list. Batch property fetch via
            -- `subject of unreadMsgs` would be fewer round-trips, but Mail's
            -- AppleScript dictionary throws on some IMAP accounts when you
            -- ask for a property of a whose-specifier — iterating is robust.
            repeat with i from 1 to endIdx
                try
                    set m to item i of unreadMsgs
                    set d to date received of m
                    set mo to month of d as integer as string
                    set da to day of d as string
                    set entry to "\(prefixLiteral)" & subject of m & " — " & sender of m & " (" & mo & "/" & da & ")"
                    set end of out to entry
                end try
            end repeat
            return out
        end tell
    """)
    return descriptorToStrings(result)
}

func listUnread(mailbox: String, account: String, maxResults: Int, sinceDays: Int, allAccounts: Bool) {
    let limit = maxResults > 0 ? maxResults : 50
    let sinceNote = sinceDays > 0 ? " (last \(sinceDays)d)" : ""

    if allAccounts {
        var all: [String] = []
        for accName in accountNames {
            let clause = "account \"\(escapeForAppleScript(accName))\""
            let rows = listUnreadForAccount(mailbox: mailbox, accountClause: clause, maxResults: limit, sinceDays: sinceDays, accountPrefix: accName)
            all.append(contentsOf: rows)
            if all.count >= limit { break }
        }
        let shown = Array(all.prefix(limit))
        if shown.isEmpty {
            print("No unread messages in '\(mailbox)' across all accounts\(sinceNote).")
        } else {
            print("Unread in '\(mailbox)' — all accounts (\(shown.count)):")
            shown.forEach { print("  " + $0) }
        }
        return
    }

    let accountClause = account.isEmpty
        ? "item 1 of accounts"
        : "account \"\(escapeForAppleScript(account))\""
    let messages = listUnreadForAccount(mailbox: mailbox, accountClause: accountClause, maxResults: limit, sinceDays: sinceDays, accountPrefix: "")
    if messages.isEmpty {
        print("No unread messages in '\(mailbox)'\(sinceNote).")
    } else {
        print("Unread in '\(mailbox)' (\(messages.count)):")
        messages.forEach { print("  " + $0) }
    }
}

// Per-account search using a Mail.app `whose` filter. Same reasoning as
// listUnread: let Mail.app filter internally instead of iterating every
// message in Swift with per-property IPC calls. Supports optional
// --unread and --since date filters stacked into the same whose clause.
func searchMessagesForAccount(query: String, accountClause: String, maxResults: Int, onlyUnread: Bool, sinceDays: Int, accountLabel: String, allMailboxes: Bool) -> [String] {
    // Resolving INBOX goes through resolveMailbox for the same reason `list` does; with
    // --all-mailboxes the account's flat mailbox list is exactly what is wanted.
    let boxes = allMailboxes
        ? "set mbs to {}\n            try\n                set mbs to every mailbox of acc\n            end try"
        : "\(resolveMailbox("INBOX"))\n            if mb is missing value then return out\n            set mbs to {mb}"
    let boxSuffix = allMailboxes ? " & \" [\" & name of mb & \"]\"" : ""
    let escapedQuery = escapeForAppleScript(query)
    let unreadFilter = onlyUnread ? " and read status is false" : ""
    let dateFilter = sinceDays > 0
        ? " and date received ≥ ((current date) - \(sinceDays) * days)"
        : ""
    let prefixLiteral = accountLabel.isEmpty ? "" : "[\(escapeForAppleScript(accountLabel))] "

    let result = runScript("""
        tell application "Mail"
            set out to {}
            try
                set acc to \(accountClause)
            on error
                return out
            end try
            \(boxes)
            repeat with mb in mbs
                -- The cap belongs here too: asking every mailbox of a large account costs
                -- minutes (two of them for `--max 1` on a 50-mailbox account), and a search
                -- that already has its results has no reason to pay for the rest.
                if (count of out) ≥ \(maxResults) then exit repeat
                set matches to {}
                try
                    set matches to (messages of mb whose (subject contains "\(escapedQuery)" or sender contains "\(escapedQuery)")\(unreadFilter)\(dateFilter))
                end try
                repeat with m in matches
                    if (count of out) ≥ \(maxResults) then exit repeat
                    try
                        set d to date received of m
                        set mo to month of d as integer as string
                        set da to day of d as string
                        set mid to ""
                        try
                            set mid to message id of m
                        end try
                        set entry to "\(prefixLiteral)<mid:" & mid & "> " & subject of m & " — " & sender of m & " (" & mo & "/" & da & ")"\(boxSuffix)
                        set end of out to entry
                    end try
                end repeat
            end repeat
            return out
        end tell
    """)
    return descriptorToStrings(result)
}

func searchMessages(query: String, account: String, maxResults: Int, onlyUnread: Bool, sinceDays: Int, allMailboxes: Bool) {
    let limit = maxResults > 0 ? maxResults : 50
    let filterNote = [
        onlyUnread ? "unread" : nil,
        sinceDays > 0 ? "last \(sinceDays)d" : nil
    ].compactMap { $0 }.joined(separator: ", ")
    let suffix = filterNote.isEmpty ? "" : " (\(filterNote))"

    if account.isEmpty {
        var all: [String] = []
        for accName in accountNames {
            let clause = "account \"\(escapeForAppleScript(accName))\""
            let rows = searchMessagesForAccount(query: query, accountClause: clause, maxResults: limit, onlyUnread: onlyUnread, sinceDays: sinceDays, accountLabel: accName, allMailboxes: allMailboxes)
            all.append(contentsOf: rows)
            if all.count >= limit { break }
        }
        let shown = Array(all.prefix(limit))
        if shown.isEmpty {
            print("No messages matching '\(query)'\(suffix) across all accounts.")
        } else {
            print("Found \(shown.count) message(s)\(suffix):")
            shown.forEach { print("  " + $0) }
        }
    } else {
        let clause = "account \"\(escapeForAppleScript(account))\""
        let matches = searchMessagesForAccount(query: query, accountClause: clause, maxResults: limit, onlyUnread: onlyUnread, sinceDays: sinceDays, accountLabel: "", allMailboxes: allMailboxes)
        if matches.isEmpty {
            print("No messages matching '\(query)'\(suffix).")
        } else {
            print("Found \(matches.count) message(s)\(suffix):")
            matches.forEach { print("  " + $0) }
        }
    }
}

func readMessage(index: Int, mailbox: String, account: String, markRead: Bool, raw: Bool) {
    let accountClause = account.isEmpty
        ? "item 1 of accounts"
        : "account \"\(escapeForAppleScript(account))\""
    let markReadScript = markRead ? "set read status of m to true" : ""
    let bodyProp = raw ? "source of m" : "content of m"
    let result = runScript("""
        tell application "Mail"
            set acc to \(accountClause)
            \(resolveMailbox(mailbox))
            if mb is missing value then error "Can't find a mailbox called '\(escapeForAppleScript(mailbox))' in this account"
            set msgs to messages of mb
            set msgCount to count of msgs
            if \(index) < 1 or \(index) > msgCount then
                return "INDEX_OUT_OF_RANGE"
            end if
            set m to item \(index) of msgs
            set d to date received of m
            set dateStr to date string of d & " " & time string of d
            set msgContent to "From: " & sender of m & "\\nDate: " & dateStr & "\\nSubject: " & subject of m & "\\n---\\n" & (\(bodyProp))
            \(markReadScript)
            return msgContent
        end tell
    """)
    guard let text = result?.stringValue else {
        fputs("Error reading message.\n", stderr)
        exit(1)
    }
    if text == "INDEX_OUT_OF_RANGE" {
        fputs("Message index \(index) is out of range.\n", stderr)
        exit(1)
    }
    print(text)
}

// Read a message by its RFC822 message-id (as returned by `search`).
// Triggers Mail.app to fetch the full body if it's only partial — the
// `source of m` property forces a download. Searches across all mailboxes
// of the given account (or first account if none given).
func readMessageByMid(messageId: String, account: String, markRead: Bool, raw: Bool) {
    let accountClause = account.isEmpty
        ? "item 1 of accounts"
        : "account \"\(escapeForAppleScript(account))\""
    let markReadScript = markRead ? "set read status of m to true" : ""
    let bodyProp = raw ? "source of m" : "content of m"
    let escapedMid = escapeForAppleScript(messageId)
    let result = runScript("""
        tell application "Mail"
            set acc to \(accountClause)
            set foundMsg to missing value
            repeat with mb in (every mailbox of acc)
                try
                    set candidates to (messages of mb whose message id is "\(escapedMid)")
                    if (count of candidates) > 0 then
                        set foundMsg to item 1 of candidates
                        exit repeat
                    end if
                end try
            end repeat
            if foundMsg is missing value then
                return "MID_NOT_FOUND"
            end if
            set m to foundMsg
            set d to date received of m
            set dateStr to date string of d & " " & time string of d
            set msgContent to "From: " & sender of m & "\\nDate: " & dateStr & "\\nSubject: " & subject of m & "\\n---\\n" & (\(bodyProp))
            \(markReadScript)
            return msgContent
        end tell
    """)
    guard let text = result?.stringValue else {
        fputs("Error reading message.\n", stderr)
        exit(1)
    }
    if text == "MID_NOT_FOUND" {
        fputs("Message with id \(messageId) not found.\n", stderr)
        exit(1)
    }
    print(text)
}

func getDefaultSenderEmail() -> String {
    let result = runScript("""
        tell application "Mail"
            set acc to item 1 of accounts
            set addrs to email addresses of acc
            if (count of addrs) > 0 then
                return item 1 of addrs
            end if
            return ""
        end tell
    """)
    return result?.stringValue ?? ""
}

func sendMessage(to recipient: String, subject: String, body: String, attachmentPaths: [String], fromEmail: String, force: Bool, htmlFilePath: String) {
    for path in attachmentPaths {
        if !FileManager.default.fileExists(atPath: path) {
            fputs("Attachment not found: \(path)\n", stderr)
            exit(1)
        }
    }
    if !htmlFilePath.isEmpty && !FileManager.default.fileExists(atPath: htmlFilePath) {
        fputs("HTML file not found: \(htmlFilePath)\n", stderr)
        exit(1)
    }
    // Mail does not hand the assigned HTML to the message as it is. It wraps it in
    // `Apple-Mail-URLShareWrapperClass` and a `<blockquote type="cite">`, and the
    // plain-text alternative it derives from that blockquote arrives with every
    // line prefixed "> ". The HTML part itself is fine — the blockquote is styled
    // to inherit, so an HTML client shows no quote — and AppleScript cannot set
    // the text part (assigning `content` after `html content` replaces the HTML
    // inside the wrapper instead of adding a text alternative). Measured on
    // macOS 27.2, Apple's FB11734014. Nothing to fix here, so say it out loud
    // rather than let a caller wonder why their mail looks quoted.
    if !htmlFilePath.isEmpty {
        fputs("Note: Mail wraps assigned HTML in its own quote block. HTML clients render it normally, but the plain-text alternative arrives with \"> \" in front of every line.\n", stderr)
        if !body.isEmpty {
            fputs("Note: --html-file supplies the body; the body argument is ignored.\n", stderr)
        }
    }
    let sender = fromEmail.isEmpty ? getDefaultSenderEmail() : fromEmail
    let senderProp = sender.isEmpty ? "" : ", sender:\"\(escapeForAppleScript(sender))\""
    let visibleProp = force ? "" : ", visible:true"

    // Mail can stop answering Apple events — a modal dialog in front of it, a
    // compose window it will not let go of. NSAppleScript then waits for the
    // Apple event default of two minutes, so a caller with its own timeout (the
    // Xcode monitor kills us after 120s) never sees an error: it only sees a
    // command that never returned, and Mail keeps the half-built message as an
    // open compose window — one more per retry, every one of them unsent.
    // So the whole conversation with Mail runs under an explicit timeout, and
    // whatever goes wrong, the message is discarded instead of staying on
    // screen. MAIL_BRIDGE_TIMEOUT overrides the seconds; attachments get extra
    // time because Mail builds them into the message before it answers.
    let defaultTimeout = 30 + 15 * attachmentPaths.count
    let sendTimeout = Int(ProcessInfo.processInfo.environment["MAIL_BRIDGE_TIMEOUT"] ?? "").map { max(1, $0) } ?? defaultTimeout

    // When using --html-file, read HTML from file inside AppleScript to avoid escaping issues.
    // The content property is set to empty string; html content overrides it.
    let contentValue = htmlFilePath.isEmpty ? escapeForAppleScript(body) : ""
    var script = """
        tell application "Mail"
            set newMsg to missing value
            try
                with timeout of \(sendTimeout) seconds
                    set newMsg to make new outgoing message with properties {subject:"\(escapeForAppleScript(subject))", content:"\(contentValue)"\(senderProp)\(visibleProp)}
                    tell newMsg
                        make new to recipient with properties {address:"\(escapeForAppleScript(recipient))"}
        """
    if !htmlFilePath.isEmpty {
        script += "\n                set html content of newMsg to (do shell script \"cat \" & quoted form of \"\(escapeForAppleScript(htmlFilePath))\")"
    }
    // Multiple attachments — one `make new attachment` line per file.
    // Mail.app appends them in order, so each shows up in the compose window.
    for path in attachmentPaths {
        script += "\n                make new attachment with properties {file name:POSIX file \"\(escapeForAppleScript(path))\"}"
    }
    script += force ? """

                    end tell
                    send newMsg
        """ : """

                    end tell
                    activate
        """
    // On any error — a timeout above all — the message must not be left behind
    // as a compose window. `delete` closes it and Mail files the unsent message
    // under Drafts, which is the point: nothing on screen, nothing lost. The
    // cleanup talks to the same unresponsive Mail, so it gets a short timeout of
    // its own and may fail too.
    script += """

                end timeout
            on error errMsg number errNum
                if newMsg is not missing value then
                    try
                        with timeout of 10 seconds
                            delete newMsg
                        end timeout
                    end try
                end if
                return "FAILED:" & (errNum as text) & ": " & errMsg
            end try
            return "\(force ? "SENT" : "OPENED")"
        end tell
        """
    let result = runScript(script)
    let status = result?.stringValue
    if status == "SENT" {
        let sentAttach = attachmentPaths.isEmpty ? "" : ", with \(attachmentPaths.count) attachment\(attachmentPaths.count == 1 ? "" : "s")"
        let sentFrom = sender.isEmpty ? "" : " from \(sender)"
        print("Message sent to \(recipient)\(sentFrom)\(sentAttach).")
    } else if status == "OPENED" {
        let openAttach = attachmentPaths.isEmpty ? "" : " with \(attachmentPaths.count) attachment\(attachmentPaths.count == 1 ? "" : "s")"
        print("Compose window opened\(openAttach) — review and send manually in Mail.app.")
    } else if let status, status.hasPrefix("FAILED:") {
        let detail = String(status.dropFirst("FAILED:".count))
        fputs("Failed to \(force ? "send" : "compose") message: \(detail)\n", stderr)
        if detail.hasPrefix("-1712") {
            fputs("Mail did not answer within \(sendTimeout)s — it may be waiting on a dialog.\n", stderr)
        }
        fputs("No compose window was left open; Mail keeps the unsent message in Drafts.\n", stderr)
        exit(1)
    } else {
        fputs("Failed to compose message.\n", stderr)
        exit(1)
    }
}

func deleteMessage(index: Int, mailbox: String, account: String, force: Bool) {
    if !force {
        print("Dry-run: would move message #\(index) in '\(mailbox)' to Trash. Use --force to actually delete.")
        exit(0)
    }
    let accountClause = account.isEmpty
        ? "item 1 of accounts"
        : "account \"\(escapeForAppleScript(account))\""
    let result = runScript("""
        tell application "Mail"
            set acc to \(accountClause)
            \(resolveMailbox(mailbox))
            if mb is missing value then error "Can't find a mailbox called '\(escapeForAppleScript(mailbox))' in this account"
            set msgs to messages of mb
            set msgCount to count of msgs
            if \(index) < 1 or \(index) > msgCount then
                return "INDEX_OUT_OF_RANGE"
            end if
            delete item \(index) of msgs
            return "OK"
        end tell
    """)
    let status = result?.stringValue
    if status == "INDEX_OUT_OF_RANGE" {
        fputs("Message index \(index) is out of range.\n", stderr)
        exit(1)
    } else if status == "OK" {
        print("Moved message #\(index) to Trash.")
    } else {
        fputs("Failed to delete message.\n", stderr)
        exit(1)
    }
}

// MARK: - Main

let args = CommandLine.arguments

guard args.count >= 2 else {
    print("Usage:")
    print("  mail-bridge accounts")
    print("  mail-bridge mailboxes [account]")
    print("  mail-bridge list [mailbox] [account] [count]")
    print("  mail-bridge unread [mailbox] [account] [--all] [--max N] [--since <Nd|YYYY-MM-DD>]")
    print("  mail-bridge search <query> [max_results] [account] [--unread] [--since <Nd|YYYY-MM-DD>] [--max N] [--all-mailboxes]")
    print("  mail-bridge read <index> [mailbox] [account] [--mark-read] [--raw]")
    print("  mail-bridge read --mid <message-id> [account] [--mark-read] [--raw]")
    print("  mail-bridge send <to> <subject> <body> [/path/to/attachment ...] [--from <email>] [--html-file <path>] [--force]")
    print("  mail-bridge delete <index> [mailbox] [account] [--force]")
    exit(0)
}

let command = args[1]
let defaultMailbox = "INBOX"

// Get all account names for smart argument detection
func getAccountNames() -> [String] {
    let result = runScript("""
        tell application "Mail"
            set out to {}
            repeat with acc in accounts
                set end of out to name of acc
            end repeat
            return out
        end tell
    """)
    return descriptorToStrings(result)
}

let accountNames = getAccountNames()

// Check if a string is an account name (not a mailbox)
func isAccountName(_ name: String) -> Bool {
    let normalized = normalizeQuotes(in: name)
    return accountNames.contains(where: { normalizeQuotes(in: $0) == normalized })
}

switch command {

case "accounts":
    listAccounts()

case "mailboxes":
    let account = args.count >= 3 ? args[2] : ""
    listMailboxes(account: account)

case "list":
    var mailbox = defaultMailbox
    var account = ""
    var count = 20
    if args.count >= 3 {
        if let num = Int(args[2]) {
            // list <count>
            count = num
        } else if isAccountName(args[2]) {
            // list <account> [count]
            account = args[2]
            count = args.count >= 4 ? (Int(args[3]) ?? 20) : 20
        } else {
            // list <mailbox> [count | account] [count]
            mailbox = args[2]
            if args.count >= 4 {
                if let num = Int(args[3]) {
                    count = num
                } else if isAccountName(args[3]) {
                    account = args[3]
                    count = args.count >= 5 ? (Int(args[4]) ?? 20) : 20
                }
            }
        }
    }
    listMessages(mailbox: mailbox, account: account, count: count)

case "unread":
    var mailbox = defaultMailbox
    var account = ""
    var unreadMax = 50
    var unreadSinceDays = 0
    var allAccounts = false
    // Parse flags and strip them so positional detection below still works.
    var unreadPositional: [String] = []
    var i = 2
    while i < args.count {
        let a = args[i]
        switch a {
        case "--all":
            allAccounts = true
            i += 1
        case "--max":
            if i + 1 < args.count, let n = Int(args[i + 1]) { unreadMax = n }
            i += 2
        case "--since":
            if i + 1 < args.count { unreadSinceDays = parseDaysArg(args[i + 1]) }
            i += 2
        default:
            unreadPositional.append(a)
            i += 1
        }
    }
    if let first = unreadPositional.first {
        if isAccountName(first) {
            account = first
        } else {
            mailbox = first
            if unreadPositional.count >= 2 { account = unreadPositional[1] }
        }
    }
    listUnread(mailbox: mailbox, account: account, maxResults: unreadMax, sinceDays: unreadSinceDays, allAccounts: allAccounts)

case "search":
    guard args.count >= 3 else {
        fputs("Usage: mail-bridge search <query> [max_results] [account] [--unread] [--since <Nd|YYYY-MM-DD>] [--all-mailboxes]\n", stderr)
        exit(1)
    }
    var searchAccount = ""
    var searchMax = 50
    var searchUnread = false
    var searchAllMailboxes = false
    var searchSinceDays = 0
    // Parse flags first, then treat the remaining positional args as before.
    var searchPositional: [String] = [args[2]]
    var j = 3
    while j < args.count {
        let a = args[j]
        switch a {
        case "--unread":
            searchUnread = true
            j += 1
        case "--all-mailboxes":
            searchAllMailboxes = true
            j += 1
        case "--max":
            if j + 1 < args.count, let n = Int(args[j + 1]) { searchMax = n }
            j += 2
        case "--since":
            if j + 1 < args.count { searchSinceDays = parseDaysArg(args[j + 1]) }
            j += 2
        default:
            searchPositional.append(a)
            j += 1
        }
    }
    // Legacy positional form: search <query> [max_results] [account]
    if searchPositional.count >= 2 {
        if let num = Int(searchPositional[1]) {
            searchMax = num
            if searchPositional.count >= 3 { searchAccount = searchPositional[2] }
        } else if isAccountName(searchPositional[1]) {
            searchAccount = searchPositional[1]
        }
    }
    searchMessages(query: searchPositional[0], account: searchAccount, maxResults: searchMax, onlyUnread: searchUnread, sinceDays: searchSinceDays, allMailboxes: searchAllMailboxes)

case "read":
    let markRead = args.contains("--mark-read")
    let raw = args.contains("--raw")
    // --mid <message-id>: lookup directly via RFC822 message-id (from `search` output)
    if let midIdx = args.firstIndex(of: "--mid"), midIdx + 1 < args.count {
        let mid = args[midIdx + 1]
        // optional account positional: any arg after args[1]="read" that isn't a known flag/value
        var midAccount = ""
        let skipNext = ["--mid"]
        var i = 2
        while i < args.count {
            let a = args[i]
            if skipNext.contains(a) { i += 2; continue }
            if a == "--mark-read" || a == "--raw" { i += 1; continue }
            midAccount = a
            break
        }
        readMessageByMid(messageId: mid, account: midAccount, markRead: markRead, raw: raw)
        break
    }
    guard args.count >= 3, let index = Int(args[2]) else {
        fputs("Usage: mail-bridge read <index> [mailbox] [account] [--mark-read] [--raw]\n", stderr)
        fputs("       mail-bridge read --mid <message-id> [account] [--mark-read] [--raw]\n", stderr)
        exit(1)
    }
    let readArgs = args.filter { $0 != "--mark-read" && $0 != "--raw" }
    let mailbox = readArgs.count >= 4 ? readArgs[3] : defaultMailbox
    let account = readArgs.count >= 5 ? readArgs[4] : ""
    readMessage(index: index, mailbox: mailbox, account: account, markRead: markRead, raw: raw)

case "send":
    let force = args.contains("--force")
    var fromEmail = ""
    if let fromIdx = args.firstIndex(of: "--from"), fromIdx + 1 < args.count {
        fromEmail = args[fromIdx + 1]
    }
    var htmlFilePath = ""
    if let htmlIdx = args.firstIndex(of: "--html-file"), htmlIdx + 1 < args.count {
        htmlFilePath = args[htmlIdx + 1]
    }
    // With --html-file, body is optional (only to/subject required)
    let minArgs = htmlFilePath.isEmpty ? 5 : 4
    guard args.count >= minArgs else {
        fputs("Usage: mail-bridge send <to> <subject> [body] [/path/to/attachment ...] [--from <email>] [--html-file <path>] [--force]\n", stderr)
        exit(1)
    }
    // args[4] is the body — unless the caller left it out and a flag landed in its
    // place. `send <to> <subject> --html-file <path> --force` used to take
    // "--html-file" for the body, and `send <to> <subject> --force` sent a message
    // whose body was the word "--force".
    let sendFlags: Set<String> = ["--force", "--from", "--html-file"]
    let body = (args.count >= 5 && !sendFlags.contains(args[4])) ? args[4] : ""
    guard !body.isEmpty || !htmlFilePath.isEmpty else {
        fputs("Usage: mail-bridge send <to> <subject> <body> [/path/to/attachment ...] [--from <email>] [--html-file <path>] [--force]\n", stderr)
        fputs("A body is required unless --html-file provides one.\n", stderr)
        exit(1)
    }
    let flagArgs = Set(["--force", "--from", fromEmail, "--html-file", htmlFilePath].filter { !$0.isEmpty })
    // Alle positionalen Args nach to/subject/body sind Attachment-Pfade
    // (mehrere möglich, z.B. `send to subj body f1.pdf f2.pdf f3.pdf --force`).
    let positional = args.dropFirst(min(5, args.count)).filter { !flagArgs.contains($0) }
    let attachmentPaths = Array(positional)
    sendMessage(to: args[2], subject: args[3], body: body, attachmentPaths: attachmentPaths, fromEmail: fromEmail, force: force, htmlFilePath: htmlFilePath)

case "delete":
    guard args.count >= 3, let index = Int(args[2]) else {
        fputs("Usage: mail-bridge delete <index> [mailbox] [account] [--force]\n", stderr)
        exit(1)
    }
    let force = args.contains("--force")
    let filteredArgs = args.filter { $0 != "--force" }
    let mailbox = filteredArgs.count >= 4 ? filteredArgs[3] : defaultMailbox
    let account = filteredArgs.count >= 5 ? filteredArgs[4] : ""
    deleteMessage(index: index, mailbox: mailbox, account: account, force: force)

default:
    fputs("Unknown command: \(command)\n", stderr)
    exit(1)
}
