#!/usr/bin/env swift

// calls-bridge.swift
// A small CLI bridge for Claude Code to read the macOS call history.
// Reads ~/Library/Application Support/CallHistoryDB/CallHistory.storedata READ-ONLY.
// Copyright © 2026 Tobias Stöger (tstoegi). Licensed under the MIT License.
// Usage:
//   calls-bridge recent [count]        - Most recent calls (default: 20)
//   calls-bridge missed [days]         - Missed incoming calls of the last N days (default: 7)
//   calls-bridge today                 - Today's calls
//   calls-bridge search <name|number>  - Calls matching a contact name or number
//   calls-bridge from <name>           - Calls with one contact, resolved via Contacts
//
// Permissions: Full Disk Access for the terminal (to read CallHistory.storedata).
// This bridge NEVER writes: it opens the database read-only and has no command
// that deletes or changes a call.

import Contacts
import Foundation
import SQLite3

// MARK: - Database access

let dbPath = NSString(string: "~/Library/Application Support/CallHistoryDB/CallHistory.storedata")
    .expandingTildeInPath

/// Opens the call history read-only. The file lives in a protected directory, so
/// the usual failure is a terminal without Full Disk Access — say that instead of
/// letting SQLite's error stand on its own.
func openDB() -> OpaquePointer {
    var db: OpaquePointer?
    let opened = sqlite3_open_v2("file:\(dbPath)?mode=ro", &db,
                                 SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
    guard opened == SQLITE_OK, let handle = db else {
        fputs("""
        Error: cannot open the call history at
          \(dbPath)
        The terminal running this tool most likely lacks Full Disk Access.
        Grant it in System Settings > Privacy & Security > Full Disk Access,
        then restart the terminal and try again.

        """, stderr)
        exit(1)
    }
    // Opening can succeed while reading is still denied — probe a real query.
    var probe: OpaquePointer?
    if sqlite3_prepare_v2(handle, "SELECT Z_PK FROM ZCALLRECORD LIMIT 1", -1, &probe, nil) != SQLITE_OK {
        let detail = String(cString: sqlite3_errmsg(handle))
        fputs("""
        Error: the call history is not readable (\(detail)).
        Grant Full Disk Access to your terminal in System Settings >
        Privacy & Security > Full Disk Access, then restart the terminal.

        """, stderr)
        exit(1)
    }
    sqlite3_finalize(probe)
    return handle
}

let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

func query(_ db: OpaquePointer, _ sql: String, _ binds: [Any] = [],
           row: (OpaquePointer) -> Bool) {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
        fputs("SQL error: \(String(cString: sqlite3_errmsg(db)))\n", stderr)
        return
    }
    defer { sqlite3_finalize(s) }
    for (i, bind) in binds.enumerated() {
        let idx = Int32(i + 1)
        switch bind {
        case let v as String: sqlite3_bind_text(s, idx, v, -1, SQLITE_TRANSIENT)
        case let v as Double: sqlite3_bind_double(s, idx, v)
        case let v as Int64:  sqlite3_bind_int64(s, idx, v)
        case let v as Int:    sqlite3_bind_int64(s, idx, Int64(v))
        default:              sqlite3_bind_null(s, idx)
        }
    }
    while sqlite3_step(s) == SQLITE_ROW {
        if !row(s) { break }
    }
}

func colText(_ s: OpaquePointer, _ i: Int32) -> String? {
    guard let c = sqlite3_column_text(s, i) else { return nil }
    return String(cString: c)
}

func colInt(_ s: OpaquePointer, _ i: Int32) -> Int64 { sqlite3_column_int64(s, i) }
func colDouble(_ s: OpaquePointer, _ i: Int32) -> Double { sqlite3_column_double(s, i) }

// MARK: - Dates

let stampFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm"
    return f
}()

/// ZDATE counts seconds from the Apple epoch (2001-01-01) and is a FLOAT here,
/// unlike the nanosecond integers in chat.db.
func callDate(_ raw: Double) -> Date? {
    guard raw != 0 else { return nil }
    return Date(timeIntervalSinceReferenceDate: raw)
}

func stamp(_ raw: Double) -> String {
    guard let d = callDate(raw) else { return "—" }
    return stampFormatter.string(from: d)
}

/// Seconds as m:ss, or h:mm:ss once it passes an hour. A call that never
/// connected has no duration worth printing.
func durationText(_ seconds: Double) -> String {
    let total = Int(seconds.rounded())
    guard total > 0 else { return "—" }
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

// MARK: - Contacts

var contactCache: [String: String]?

/// Phone numbers are written a dozen ways; compare on the last 9 digits.
func normPhone(_ s: String) -> String {
    let digits = s.filter(\.isNumber)
    return digits.count > 9 ? String(digits.suffix(9)) : digits
}

func contactIndex() -> [String: String] {
    if let cached = contactCache { return cached }
    var map: [String: String] = [:]
    let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey,
                CNContactPhoneNumbersKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
    do {
        try CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { c, _ in
            let person = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
            let label = person.isEmpty ? c.organizationName : person
            guard !label.isEmpty else { return }
            for phone in c.phoneNumbers {
                let key = normPhone(phone.value.stringValue)
                if !key.isEmpty { map[key] = label }
            }
            for mail in c.emailAddresses {
                map[(mail.value as String).lowercased()] = label
            }
        }
    } catch {
        // No Contacts permission is not fatal: the numbers still tell the story.
        contactCache = [:]
        return [:]
    }
    contactCache = map
    return map
}

/// The call history almost never fills ZNAME (4 of 1587 rows on this machine), so
/// the name comes from Contacts and ZNAME is only the fallback.
func displayName(address: String?, storedName: String?) -> String {
    if let address, !address.isEmpty {
        let key = address.contains("@") ? address.lowercased() : normPhone(address)
        if let hit = contactIndex()[key] { return hit }
    }
    if let storedName, !storedName.isEmpty { return storedName }
    return "—"
}

/// Every phone number and email of the contacts matching a name, so `from` finds
/// calls on the mobile AND the landline.
func addressesOfContact(named name: String) -> [String] {
    let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey,
                CNContactPhoneNumbersKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
    do {
        let predicate = CNContact.predicateForContacts(matchingName: name)
        let contacts = try CNContactStore().unifiedContacts(matching: predicate, keysToFetch: keys)
        var out: [String] = []
        for c in contacts {
            out.append(contentsOf: c.phoneNumbers.map { $0.value.stringValue })
            out.append(contentsOf: c.emailAddresses.map { $0.value as String })
        }
        return out
    } catch {
        return []
    }
}

// MARK: - Rows

struct Call {
    let date: Double
    let duration: Double
    let address: String?
    let storedName: String?
    let originated: Int64
    let answered: Int64
    let callType: Int64
    let provider: String?

    /// ZORIGINATED says who placed the call, ZANSWERED whether it was picked up.
    /// An outgoing call always has ZANSWERED = 0 (it records MY answering), so
    /// "missed" can only ever describe an incoming one.
    var direction: String {
        if originated == 1 { return "out" }
        return answered == 1 ? "in" : "missed"
    }

    /// Provider tells telephony from FaceTime; inside FaceTime the call type
    /// separates video (8) from audio (16). Mapping inferred from this machine's
    /// data, not from documentation — treat an unknown type as plain FaceTime.
    var service: String {
        guard let provider, provider.contains("FaceTime") else { return "Phone" }
        switch callType {
        case 8:  return "FaceTime Video"
        case 16: return "FaceTime Audio"
        default: return "FaceTime"
        }
    }
}

func readCall(_ s: OpaquePointer) -> Call {
    Call(date: colDouble(s, 0), duration: colDouble(s, 1), address: colText(s, 2),
         storedName: colText(s, 3), originated: colInt(s, 4), answered: colInt(s, 5),
         callType: colInt(s, 6), provider: colText(s, 7))
}

let selectColumns = """
SELECT ZDATE, ZDURATION, ZADDRESS, ZNAME, ZORIGINATED, ZANSWERED, ZCALLTYPE, ZSERVICE_PROVIDER
FROM ZCALLRECORD
"""

func printCall(_ call: Call) {
    let name = displayName(address: call.address, storedName: call.storedName)
    let paddedName = name.count >= 22 ? String(name.prefix(21)) + "…" : name.padding(toLength: 22, withPad: " ", startingAt: 0)
    let direction = call.direction.padding(toLength: 6, withPad: " ", startingAt: 0)
    let duration = durationText(call.duration).leftPadded(to: 7)
    let address = call.address ?? "—"
    print("\(stamp(call.date))  \(direction) \(duration)  \(paddedName) \(address)  [\(call.service)]")
}

extension String {
    func leftPadded(to width: Int) -> String {
        count >= width ? self : String(repeating: " ", count: width - count) + self
    }
}

func printCalls(_ calls: [Call], empty: String) {
    if calls.isEmpty { print(empty); return }
    print("\(calls.count) call(s):")
    print(String(repeating: "-", count: 40))
    calls.forEach(printCall)
}

// MARK: - Commands

func recentCalls(count: Int) {
    let db = openDB()
    defer { sqlite3_close(db) }
    var calls: [Call] = []
    query(db, "\(selectColumns) ORDER BY ZDATE DESC LIMIT ?", [count]) { s in
        calls.append(readCall(s)); return true
    }
    printCalls(calls, empty: "No calls in the history.")
}

func missedCalls(days: Int) {
    let db = openDB()
    defer { sqlite3_close(db) }
    let cutoff = Date().addingTimeInterval(-Double(days) * 86400).timeIntervalSinceReferenceDate
    var calls: [Call] = []
    query(db, "\(selectColumns) WHERE ZORIGINATED = 0 AND ZANSWERED = 0 AND ZDATE >= ? ORDER BY ZDATE DESC",
          [cutoff]) { s in
        calls.append(readCall(s)); return true
    }
    printCalls(calls, empty: "No missed calls in the last \(days) day(s).")
}

func todaysCalls() {
    let db = openDB()
    defer { sqlite3_close(db) }
    let startOfDay = Calendar.current.startOfDay(for: Date()).timeIntervalSinceReferenceDate
    var calls: [Call] = []
    query(db, "\(selectColumns) WHERE ZDATE >= ? ORDER BY ZDATE DESC", [startOfDay]) { s in
        calls.append(readCall(s)); return true
    }
    printCalls(calls, empty: "No calls today.")
}

/// Matches a number (on digits, so +49 151 … finds 0151…) or a contact name. A
/// name is matched against the resolved display name, because the history itself
/// stores no names.
func searchCalls(term: String, limit: Int) {
    let db = openDB()
    defer { sqlite3_close(db) }
    let digits = term.filter(\.isNumber)
    let needle = term.lowercased()
    var calls: [Call] = []
    query(db, "\(selectColumns) ORDER BY ZDATE DESC") { s in
        let call = readCall(s)
        let address = call.address ?? ""
        let byNumber = digits.count >= 3 && normPhone(address).contains(normPhone(digits))
        let byName = displayName(address: call.address, storedName: call.storedName)
            .lowercased().contains(needle)
        let byAddress = address.lowercased().contains(needle)
        if byNumber || byName || byAddress { calls.append(call) }
        return calls.count < limit
    }
    printCalls(calls, empty: "No calls matching '\(term)'.")
}

/// Calls with one contact, across every number and address that contact has.
func callsFrom(name: String, limit: Int) {
    let addresses = addressesOfContact(named: name)
    guard !addresses.isEmpty else {
        fputs("No contact matching '\(name)', or no phone number stored for it.\n", stderr)
        exit(1)
    }
    let keys = Set(addresses.map { $0.contains("@") ? $0.lowercased() : normPhone($0) }
        .filter { !$0.isEmpty })

    let db = openDB()
    defer { sqlite3_close(db) }
    var calls: [Call] = []
    query(db, "\(selectColumns) ORDER BY ZDATE DESC") { s in
        let call = readCall(s)
        guard let address = call.address, !address.isEmpty else { return true }
        let key = address.contains("@") ? address.lowercased() : normPhone(address)
        if keys.contains(key) { calls.append(call) }
        return calls.count < limit
    }
    printCalls(calls, empty: "No calls with '\(name)'.")
}

// MARK: - Main

let args = CommandLine.arguments

guard args.count >= 2 else {
    print("Usage:")
    print("  calls-bridge recent [count]          Most recent calls (default: 20)")
    print("  calls-bridge missed [days]           Missed incoming calls, last N days (default: 7)")
    print("  calls-bridge today                   Today's calls")
    print("  calls-bridge search <name|number>    Calls matching a name or number")
    print("  calls-bridge from <name> [count]     Calls with one contact (all their numbers)")
    print("")
    print("  Reads the call history READ-ONLY. Needs Full Disk Access for the terminal,")
    print("  and Contacts access to put names to numbers.")
    exit(0)
}

switch args[1] {
case "recent":
    let count = args.count >= 3 ? Int(args[2]) ?? 0 : 20
    guard count >= 1 else { fputs("Usage: calls-bridge recent [count] — count must be ≥ 1.\n", stderr); exit(1) }
    recentCalls(count: count)

case "missed":
    let days = args.count >= 3 ? Int(args[2]) ?? 0 : 7
    guard days >= 1 else { fputs("Usage: calls-bridge missed [days] — days must be ≥ 1.\n", stderr); exit(1) }
    missedCalls(days: days)

case "today":
    todaysCalls()

case "search":
    guard args.count >= 3 else { fputs("Usage: calls-bridge search <name|number>\n", stderr); exit(1) }
    let limit = args.count >= 4 ? Int(args[3]) ?? 50 : 50
    searchCalls(term: args[2], limit: limit)

case "from":
    guard args.count >= 3 else { fputs("Usage: calls-bridge from <name> [count]\n", stderr); exit(1) }
    let limit = args.count >= 4 ? Int(args[3]) ?? 50 : 50
    callsFrom(name: args[2], limit: limit)

default:
    fputs("Unknown command: \(args[1])\n", stderr)
    exit(1)
}
