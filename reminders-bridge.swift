#!/usr/bin/env swift

// reminders-bridge.swift
// Copyright © 2026 Tobias Stöger (tstoegi). Licensed under the MIT License.
// A small CLI bridge for Claude Code to access Apple Reminders via EventKit.
// Usage:
//   reminders-bridge lists                              - List all reminder lists
//   reminders-bridge create-list <listName>             - Create a new list
//   reminders-bridge items <listName>                   - List all reminders in a list
//   reminders-bridge incomplete <listName>              - Show incomplete reminders in a list
//   reminders-bridge today                              - Show reminders due today (all lists)
//   reminders-bridge overdue                            - Show overdue reminders (all lists)
//   reminders-bridge search <query>                     - Search reminders by title/notes (all lists)
//   reminders-bridge add <listName> <title> [notes] [--due <datetime>] [--repeat <freq>] [--interval <n>]
//                                                       - Add a new reminder (optionally due + repeating)
//   reminders-bridge set-due <listName> <title> <datetime> - Set due date (YYYY-MM-DD HH:mm)
//   reminders-bridge set-repeat <listName> <title> <daily|weekly|monthly|yearly|none> [interval]
//                                                       - Set or remove the repeat rule (needs a due date)
//   reminders-bridge set-notes <listName> <title> <notes>  - Set or update notes
//   reminders-bridge complete <listName> <title>        - Mark a reminder as complete
//   reminders-bridge delete <listName> <title>          - Delete a reminder
// Anywhere <title> is taken, the "{id:…}" a listing prints works too, and is
// the way to single out one of several reminders sharing a title.

import EventKit
import Foundation

let store = EKEventStore()

// Set by any command that hit a miss or an error inside an async fetch callback.
// Those callbacks cannot exit() cleanly mid-semaphore, so main checks this after
// the command returns and exits 1 — a miss must never look like success.
var commandFailed = false

func requestAccess() async -> Bool {
    do {
        return try await store.requestFullAccessToReminders()
    } catch {
        fputs("Error requesting access: \(error.localizedDescription)\n", stderr)
        return false
    }
}

// MARK: - String Normalization

// Normalize typographic quotes to ASCII equivalents for reliable matching.
// Apple apps (e.g. Reminders shared lists) often use smart quotes like U+2019
// which don't match the ASCII apostrophe (U+0027) typed from the keyboard.
func normalizeQuotes(in string: String) -> String {
    string
        .replacingOccurrences(of: "\u{2018}", with: "'")  // left single quote
        .replacingOccurrences(of: "\u{2019}", with: "'")  // right single quote
        .replacingOccurrences(of: "\u{201C}", with: "\"") // left double quote
        .replacingOccurrences(of: "\u{201D}", with: "\"") // right double quote
}

func findCalendar(named listName: String) -> EKCalendar? {
    let normalized = normalizeQuotes(in: listName)
    return store.calendars(for: .reminder).first(where: {
        normalizeQuotes(in: $0.title) == normalized
    })
}

// MARK: - Formatting

func dueSuffix(_ reminder: EKReminder) -> String {
    guard let due = reminder.dueDateComponents,
          let date = Calendar.current.date(from: due) else { return "" }
    let formatter = DateFormatter()
    formatter.dateStyle = .short
    formatter.timeStyle = .short
    return " (due: \(formatter.string(from: date)))"
}

func formatReminder(_ reminder: EKReminder) {
    let status = reminder.isCompleted ? "[x]" : "[ ]"
    let dueStr = dueSuffix(reminder)
    let priority: String
    switch reminder.priority {
    case 1...4: priority = " !!"
    case 5:     priority = " !"
    default:    priority = ""
    }
    let recurrenceStr: String
    if let rules = reminder.recurrenceRules, let rule = rules.first {
        let freq: String
        switch rule.frequency {
        case .daily:   freq = "daily"
        case .weekly:  freq = "weekly"
        case .monthly: freq = "monthly"
        case .yearly:  freq = "yearly"
        @unknown default: freq = "unknown"
        }
        let interval = rule.interval > 1 ? " (every \(rule.interval))" : ""
        recurrenceStr = " [repeats: \(freq)\(interval)]"
    } else {
        recurrenceStr = ""
    }
    let listStr = " [\(reminder.calendar.title)]"
    let idStr = " {id:\(reminder.calendarItemIdentifier)}"
    let notesStr = (reminder.notes != nil && !reminder.notes!.isEmpty) ? "\n     Notes: \(reminder.notes!)" : ""
    print("\(status) \(reminder.title ?? "(no title)")\(priority)\(dueStr)\(recurrenceStr)\(listStr)\(idStr)\(notesStr)")
}

// MARK: - Picking the Right Reminder

// Every mutating command takes a title, and a title is not unique. A repeating
// reminder leaves a completed copy behind for each past occurrence, and nothing
// stops two open reminders from sharing a name. Matching on the title alone took
// whichever hit EventKit happened to return first: on 20.12.2026 `delete --force`
// removed a completed copy of a daily reminder in "4later" and left the open one
// standing, while still reporting "Deleted: …". So an id wins over a title, open
// copies come before completed ones, and a real tie is refused, never guessed.
enum ReminderMatch {
    case one(EKReminder)
    case miss
    case ambiguous([EKReminder])
}

// Listings print "{id:…}" after every reminder. Both that whole token and the
// bare identifier inside it work as a selector, so one can be copied straight
// out of `incomplete`, `items`, `search`, `today` or `overdue`.
func resolveReminder(_ reminders: [EKReminder], selector: String,
                     allowCompleted: Bool) -> ReminderMatch {
    if selector.hasPrefix("{id:") && selector.hasSuffix("}") {
        let id = String(selector.dropFirst(4).dropLast())
        // An id names exactly one reminder, so its completion state is not
        // second-guessed — the caller picked that one on purpose.
        if let hit = reminders.first(where: { $0.calendarItemIdentifier == id }) { return .one(hit) }
        return .miss
    }
    let byTitle = reminders.filter { $0.title == selector }
    if byTitle.isEmpty,
       let hit = reminders.first(where: { $0.calendarItemIdentifier == selector }) {
        // A bare identifier, only once no title matched: a title can never be
        // shadowed by an id this way.
        return .one(hit)
    }
    let open = byTitle.filter { !$0.isCompleted }
    let pool = (open.isEmpty && allowCompleted) ? byTitle : open
    switch pool.count {
    case 0:  return .miss
    case 1:  return .one(pool[0])
    default: return .ambiguous(pool)
    }
}

// Resolves, or reports why it could not and marks the command failed. Callers
// treat nil as "stop here"; the exit code follows from commandFailed.
func pickReminder(_ reminders: [EKReminder], selector: String, listName: String,
                  allowCompleted: Bool = false) -> EKReminder? {
    switch resolveReminder(reminders, selector: selector, allowCompleted: allowCompleted) {
    case .one(let reminder):
        return reminder
    case .miss:
        fputs(allowCompleted
                ? "Reminder '\(selector)' not found.\n"
                : "Reminder '\(selector)' not found or already completed.\n", stderr)
        commandFailed = true
        return nil
    case .ambiguous(let matches):
        fputs("'\(selector)' matches \(matches.count) reminders in '\(listName)'. "
              + "Repeat the command with one of these ids instead of the title:\n", stderr)
        for reminder in matches {
            let status = reminder.isCompleted ? "[x]" : "[ ]"
            fputs("  \(status) \(reminder.title ?? "(no title)")\(dueSuffix(reminder))"
                  + " {id:\(reminder.calendarItemIdentifier)}\n", stderr)
        }
        commandFailed = true
        return nil
    }
}

// MARK: - Fetch Helpers

func fetchAll(from calendars: [EKCalendar], completion: @escaping ([EKReminder]) -> Void) {
    let predicate = store.predicateForReminders(in: calendars)
    store.fetchReminders(matching: predicate) { reminders in
        completion(reminders ?? [])
    }
}

// MARK: - Due date / repeat helpers

func parseDueDate(_ string: String) -> Date? {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    formatter.locale = Locale(identifier: "en_US_POSIX")
    return formatter.date(from: string)
}

func dueComponents(_ date: Date) -> DateComponents {
    Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
}

/// "none" -> .some(nil) (remove), a valid frequency -> .some(freq), anything else -> nil (invalid).
func parseRepeat(_ string: String) -> EKRecurrenceFrequency?? {
    switch string.lowercased() {
    case "none":    return .some(nil)
    case "daily":   return .some(.daily)
    case "weekly":  return .some(.weekly)
    case "monthly": return .some(.monthly)
    case "yearly":  return .some(.yearly)
    default:        return nil
    }
}

/// Same wording as formatReminder's "[repeats: …]", so output and read-back match.
func repeatLabel(_ frequency: EKRecurrenceFrequency?, interval: Int) -> String {
    guard let frequency else { return "none" }
    let name: String
    switch frequency {
    case .daily:   name = "daily"
    case .weekly:  name = "weekly"
    case .monthly: name = "monthly"
    case .yearly:  name = "yearly"
    @unknown default: name = "unknown"
    }
    return interval > 1 ? "\(name) (every \(interval))" : name
}

/// Replaces whatever repeat rules the reminder had. The weekday/day-of-month of
/// the repetition follows from the due date, so no daysOfTheWeek are needed.
func applyRepeat(to reminder: EKReminder, frequency: EKRecurrenceFrequency?, interval: Int) {
    reminder.recurrenceRules?.forEach { reminder.removeRecurrenceRule($0) }
    if let frequency {
        reminder.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: frequency, interval: interval, end: nil))
    }
}

// MARK: - Commands

func listAllLists() {
    let calendars = store.calendars(for: .reminder)
    for calendar in calendars.sorted(by: { $0.title < $1.title }) {
        print(calendar.title)
    }
}

func listItems(listName: String, onlyIncomplete: Bool = false) {
    guard let calendar = findCalendar(named: listName) else {
        fputs("List '\(listName)' not found.\n\nAvailable lists:\n", stderr)
        store.calendars(for: .reminder).sorted(by: { $0.title < $1.title }).forEach {
            fputs("  \(normalizeQuotes(in: $0.title))\n", stderr)
        }
        exit(1)
    }
    let semaphore = DispatchSemaphore(value: 0)
    fetchAll(from: [calendar]) { reminders in
        let filtered = onlyIncomplete ? reminders.filter { !$0.isCompleted } : reminders
        let sorted = filtered.sorted { ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast) }
        sorted.forEach { formatReminder($0) }
        semaphore.signal()
    }
    semaphore.wait()
}

func showToday() {
    let calendars = store.calendars(for: .reminder)
    let semaphore = DispatchSemaphore(value: 0)
    fetchAll(from: calendars) { reminders in
        let today = Calendar.current.startOfDay(for: Date())
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today)!
        let due = reminders.filter { reminder in
            guard !reminder.isCompleted,
                  let comps = reminder.dueDateComponents,
                  let date = Calendar.current.date(from: comps) else { return false }
            return date >= today && date < tomorrow
        }.sorted { ($0.dueDateComponents.flatMap { Calendar.current.date(from: $0) } ?? .distantFuture)
                 < ($1.dueDateComponents.flatMap { Calendar.current.date(from: $0) } ?? .distantFuture) }
        if due.isEmpty {
            print("No reminders due today.")
        } else {
            print("\(due.count) reminder(s) due today:")
            due.forEach { formatReminder($0) }
        }
        semaphore.signal()
    }
    semaphore.wait()
}

func showOverdue() {
    let calendars = store.calendars(for: .reminder)
    let semaphore = DispatchSemaphore(value: 0)
    fetchAll(from: calendars) { reminders in
        let now = Date()
        let overdue = reminders.filter { reminder in
            guard !reminder.isCompleted,
                  let comps = reminder.dueDateComponents,
                  let date = Calendar.current.date(from: comps) else { return false }
            return date < now
        }.sorted { ($0.dueDateComponents.flatMap { Calendar.current.date(from: $0) } ?? .distantPast)
                 < ($1.dueDateComponents.flatMap { Calendar.current.date(from: $0) } ?? .distantPast) }
        if overdue.isEmpty {
            print("No overdue reminders.")
        } else {
            print("\(overdue.count) overdue reminder(s):")
            overdue.forEach { formatReminder($0) }
        }
        semaphore.signal()
    }
    semaphore.wait()
}

func searchReminders(query: String) {
    let calendars = store.calendars(for: .reminder)
    let semaphore = DispatchSemaphore(value: 0)
    let lower = query.lowercased()
    fetchAll(from: calendars) { reminders in
        let matches = reminders.filter { reminder in
            (reminder.title?.lowercased().contains(lower) ?? false) ||
            (reminder.notes?.lowercased().contains(lower) ?? false)
        }.sorted { ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast) }
        if matches.isEmpty {
            print("No reminders found for '\(query)'.")
        } else {
            print("\(matches.count) result(s) for '\(query)':")
            matches.forEach { formatReminder($0) }
        }
        semaphore.signal()
    }
    semaphore.wait()
}

func createList(listName: String) {
    let calendar = EKCalendar(for: .reminder, eventStore: store)
    calendar.title = listName
    calendar.source = store.defaultCalendarForNewReminders()?.source
    do {
        try store.saveCalendar(calendar, commit: true)
        print("Created list: \(listName)")
    } catch {
        fputs("Error creating list: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

func renameList(oldName: String, newName: String) {
    guard let calendar = findCalendar(named: oldName) else {
        fputs("List '\(oldName)' not found.\n\nAvailable lists:\n", stderr)
        store.calendars(for: .reminder).sorted(by: { $0.title < $1.title }).forEach {
            fputs("  \(normalizeQuotes(in: $0.title))\n", stderr)
        }
        exit(1)
    }
    // Guard against an accidental collision with an existing list of the same name
    if findCalendar(named: newName) != nil {
        fputs("Error: a list named '\(newName)' already exists.\n", stderr)
        exit(1)
    }
    calendar.title = newName
    do {
        try store.saveCalendar(calendar, commit: true)
        print("Renamed list: \(oldName) → \(newName)")
    } catch {
        fputs("Error renaming list: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

func deleteList(listName: String) {
    guard let calendar = findCalendar(named: listName) else {
        fputs("List '\(listName)' not found.\n", stderr)
        exit(1)
    }
    do {
        try store.removeCalendar(calendar, commit: true)
        print("Deleted list: \(listName)")
    } catch {
        fputs("Error deleting list: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

func addReminder(listName: String, title: String, notes: String? = nil,
                 due: Date? = nil, repeatFrequency: EKRecurrenceFrequency? = nil, interval: Int = 1) {
    guard let calendar = findCalendar(named: listName) else {
        fputs("List '\(listName)' not found.\n\nAvailable lists:\n", stderr)
        store.calendars(for: .reminder).sorted(by: { $0.title < $1.title }).forEach {
            fputs("  \(normalizeQuotes(in: $0.title))\n", stderr)
        }
        exit(1)
    }
    let reminder = EKReminder(eventStore: store)
    reminder.title = title
    reminder.notes = notes
    reminder.calendar = calendar
    if let due { reminder.dueDateComponents = dueComponents(due) }
    if let repeatFrequency { applyRepeat(to: reminder, frequency: repeatFrequency, interval: interval) }
    do {
        try store.save(reminder, commit: true)
        var extras: [String] = []
        if let due { extras.append("due \(DateFormatter.localizedString(from: due, dateStyle: .short, timeStyle: .short))") }
        if let repeatFrequency { extras.append("repeats \(repeatLabel(repeatFrequency, interval: interval))") }
        print("Added: \(title)" + (extras.isEmpty ? "" : " (\(extras.joined(separator: ", ")))"))
    } catch {
        fputs("Error saving reminder: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

func setDueDate(listName: String, title: String, dateString: String) {
    guard let calendar = findCalendar(named: listName) else {
        fputs("List '\(listName)' not found.\n\nAvailable lists:\n", stderr)
        store.calendars(for: .reminder).sorted(by: { $0.title < $1.title }).forEach {
            fputs("  \(normalizeQuotes(in: $0.title))\n", stderr)
        }
        exit(1)
    }
    guard let date = parseDueDate(dateString) else {
        fputs("Invalid date format. Use: YYYY-MM-DD HH:mm\n", stderr)
        exit(1)
    }
    let semaphore = DispatchSemaphore(value: 0)
    fetchAll(from: [calendar]) { reminders in
        guard let match = pickReminder(reminders, selector: title, listName: listName) else {
            semaphore.signal()
            return
        }
        let shown = match.title ?? title
        match.dueDateComponents = dueComponents(date)
        do {
            try store.save(match, commit: true)
            print("Updated due date: \(shown) → \(dateString)")
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            commandFailed = true
        }
        semaphore.signal()
    }
    semaphore.wait()
}

func setRepeat(listName: String, title: String, frequency: EKRecurrenceFrequency?, interval: Int) {
    guard let calendar = findCalendar(named: listName) else {
        fputs("List '\(listName)' not found.\n\nAvailable lists:\n", stderr)
        store.calendars(for: .reminder).sorted(by: { $0.title < $1.title }).forEach {
            fputs("  \(normalizeQuotes(in: $0.title))\n", stderr)
        }
        exit(1)
    }
    let semaphore = DispatchSemaphore(value: 0)
    fetchAll(from: [calendar]) { reminders in
        defer { semaphore.signal() }
        guard let match = pickReminder(reminders, selector: title, listName: listName) else { return }
        // EventKit ties a repetition to the due date; without one there is
        // nothing to repeat from. Refuse instead of saving a rule that means nothing.
        if frequency != nil && match.dueDateComponents == nil {
            fputs("Reminder '\(title)' has no due date — a repeat needs one. Set it first:\n", stderr)
            fputs("  reminders-bridge set-due \"\(listName)\" \"\(title)\" \"YYYY-MM-DD HH:mm\"\n", stderr)
            commandFailed = true
            return
        }
        let shown = match.title ?? title
        applyRepeat(to: match, frequency: frequency, interval: interval)
        do {
            try store.save(match, commit: true)
            print("Updated repeat: \(shown) → \(repeatLabel(frequency, interval: interval))")
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            commandFailed = true
        }
    }
    semaphore.wait()
}

func setNotes(listName: String, title: String, notes: String) {
    guard let calendar = findCalendar(named: listName) else {
        fputs("List '\(listName)' not found.\n\nAvailable lists:\n", stderr)
        store.calendars(for: .reminder).sorted(by: { $0.title < $1.title }).forEach {
            fputs("  \(normalizeQuotes(in: $0.title))\n", stderr)
        }
        exit(1)
    }
    let semaphore = DispatchSemaphore(value: 0)
    fetchAll(from: [calendar]) { reminders in
        guard let match = pickReminder(reminders, selector: title, listName: listName) else {
            semaphore.signal()
            return
        }
        let shown = match.title ?? title
        match.notes = notes
        do {
            try store.save(match, commit: true)
            print("Updated notes: \(shown)")
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            commandFailed = true
        }
        semaphore.signal()
    }
    semaphore.wait()
}

func renameItem(listName: String, oldTitle: String, newTitle: String) {
    guard let calendar = findCalendar(named: listName) else {
        fputs("List '\(listName)' not found.\n\nAvailable lists:\n", stderr)
        store.calendars(for: .reminder).sorted(by: { $0.title < $1.title }).forEach {
            fputs("  \(normalizeQuotes(in: $0.title))\n", stderr)
        }
        exit(1)
    }
    let semaphore = DispatchSemaphore(value: 0)
    fetchAll(from: [calendar]) { reminders in
        guard let match = pickReminder(reminders, selector: oldTitle, listName: listName) else {
            semaphore.signal()
            return
        }
        let shown = match.title ?? oldTitle
        match.title = newTitle
        do {
            try store.save(match, commit: true)
            print("Renamed: \(shown) → \(newTitle)")
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            commandFailed = true
        }
        semaphore.signal()
    }
    semaphore.wait()
}

func completeReminder(listName: String, title: String) {
    guard let calendar = findCalendar(named: listName) else {
        fputs("List '\(listName)' not found.\n\nAvailable lists:\n", stderr)
        store.calendars(for: .reminder).sorted(by: { $0.title < $1.title }).forEach {
            fputs("  \(normalizeQuotes(in: $0.title))\n", stderr)
        }
        exit(1)
    }
    let semaphore = DispatchSemaphore(value: 0)
    fetchAll(from: [calendar]) { reminders in
        guard let match = pickReminder(reminders, selector: title, listName: listName) else {
            semaphore.signal()
            return
        }
        let shown = match.title ?? title
        match.isCompleted = true
        do {
            try store.save(match, commit: true)
            print("Completed: \(shown)")
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            commandFailed = true
        }
        semaphore.signal()
    }
    semaphore.wait()
}

func deleteReminder(listName: String, title: String, force: Bool) {
    guard let calendar = findCalendar(named: listName) else {
        fputs("List '\(listName)' not found.\n\nAvailable lists:\n", stderr)
        store.calendars(for: .reminder).sorted(by: { $0.title < $1.title }).forEach {
            fputs("  \(normalizeQuotes(in: $0.title))\n", stderr)
        }
        exit(1)
    }
    let semaphore = DispatchSemaphore(value: 0)
    fetchAll(from: [calendar]) { reminders in
        // Deleting a completed copy is legitimate housekeeping, so unlike the
        // other mutators delete falls back to them — but only when no open
        // reminder carries the title, and it says so in the output.
        guard let match = pickReminder(reminders, selector: title, listName: listName,
                                       allowCompleted: true) else {
            semaphore.signal()
            return
        }
        let shown = match.title ?? title
        let state = match.isCompleted ? " (completed copy)" : ""
        guard force else {
            print("Would delete: \(shown)\(state) (list: \(listName)) {id:\(match.calendarItemIdentifier)}")
            print("Re-run with --force to actually delete.")
            semaphore.signal()
            return
        }
        do {
            try store.remove(match, commit: true)
            print("Deleted: \(shown)\(state)")
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            commandFailed = true
        }
        semaphore.signal()
    }
    semaphore.wait()
}

// MARK: - Main

let args = CommandLine.arguments

guard args.count >= 2 else {
    print("Usage:")
    print("  reminders-bridge lists")
    print("  reminders-bridge create-list <listName>")
    print("  reminders-bridge rename-list <oldName> <newName>")
    print("  reminders-bridge delete-list <listName>")
    print("  reminders-bridge items <listName>")
    print("  reminders-bridge incomplete <listName>")
    print("  reminders-bridge today")
    print("  reminders-bridge overdue")
    print("  reminders-bridge search <query>")
    print("  reminders-bridge add <listName> <title> [notes] [--due \"YYYY-MM-DD HH:mm\"] [--repeat <freq>] [--interval <n>]")
    print("  reminders-bridge set-due <listName> <title|{id:…}> <\"YYYY-MM-DD HH:mm\">")
    print("  reminders-bridge set-repeat <listName> <title|{id:…}> <daily|weekly|monthly|yearly|none> [interval]")
    print("  reminders-bridge set-notes <listName> <title|{id:…}> <notes>")
    print("  reminders-bridge rename <listName> <oldTitle|{id:…}> <newTitle>")
    print("  reminders-bridge complete <listName> <title|{id:…}>")
    print("  reminders-bridge delete <listName> <title|{id:…}> [--force]")
    print("")
    print("  A listing prints {id:…} after every reminder; pass that instead of the")
    print("  title when several reminders share one.")
    exit(0)
}

let accessSemaphore = DispatchSemaphore(value: 0)
var hasAccess = false

Task {
    hasAccess = await requestAccess()
    accessSemaphore.signal()
}
accessSemaphore.wait()

guard hasAccess else {
    fputs("No access to Reminders. Please grant permission in System Settings > Privacy & Security > Reminders.\n", stderr)
    exit(1)
}

let command = args[1]

switch command {
case "lists":
    listAllLists()

case "create-list":
    guard args.count >= 3 else { fputs("Usage: reminders-bridge create-list <listName>\n", stderr); exit(1) }
    createList(listName: args[2])

case "rename-list":
    guard args.count >= 4 else { fputs("Usage: reminders-bridge rename-list <oldName> <newName>\n", stderr); exit(1) }
    renameList(oldName: args[2], newName: args[3])

case "delete-list":
    guard args.count >= 3 else { fputs("Usage: reminders-bridge delete-list <listName>\n", stderr); exit(1) }
    deleteList(listName: args[2])

case "items":
    guard args.count >= 3 else { fputs("Usage: reminders-bridge items <listName>\n", stderr); exit(1) }
    listItems(listName: args[2])

case "incomplete":
    guard args.count >= 3 else { fputs("Usage: reminders-bridge incomplete <listName>\n", stderr); exit(1) }
    listItems(listName: args[2], onlyIncomplete: true)

case "today":
    showToday()

case "overdue":
    showOverdue()

case "search":
    guard args.count >= 3 else { fputs("Usage: reminders-bridge search <query>\n", stderr); exit(1) }
    searchReminders(query: args[2])

case "add":
    let addUsage = "Usage: reminders-bridge add <listName> <title> [notes] [--due \"YYYY-MM-DD HH:mm\"] [--repeat <daily|weekly|monthly|yearly>] [--interval <n>]\n"
    guard args.count >= 4 else { fputs(addUsage, stderr); exit(1) }
    // Flags take the next argument as their value; everything else after the
    // title is positional (only notes). Validate ALL of it before anything is
    // saved, so a bad flag never leaves a half-configured reminder behind.
    var positional: [String] = []
    var dueArg: String?, repeatArg: String?, intervalArg: String?
    var i = 4
    while i < args.count {
        switch args[i] {
        case "--due", "--repeat", "--interval":
            guard i + 1 < args.count else { fputs("\(args[i]) needs a value.\n" + addUsage, stderr); exit(1) }
            if args[i] == "--due" { dueArg = args[i + 1] }
            else if args[i] == "--repeat" { repeatArg = args[i + 1] }
            else { intervalArg = args[i + 1] }
            i += 2
        default:
            positional.append(args[i]); i += 1
        }
    }
    var due: Date?
    if let dueArg {
        guard let d = parseDueDate(dueArg) else { fputs("Invalid date format. Use: YYYY-MM-DD HH:mm\n", stderr); exit(1) }
        due = d
    }
    var repeatFrequency: EKRecurrenceFrequency?
    if let repeatArg {
        guard let parsed = parseRepeat(repeatArg) else {
            fputs("Invalid repeat '\(repeatArg)'. Use: daily|weekly|monthly|yearly\n", stderr); exit(1)
        }
        repeatFrequency = parsed
    }
    let addInterval = Int(intervalArg ?? "1") ?? 0
    guard addInterval >= 1 else { fputs("Invalid interval '\(intervalArg ?? "")'. Use a whole number ≥ 1.\n", stderr); exit(1) }
    if repeatFrequency != nil && due == nil {
        fputs("--repeat needs --due: a repeating reminder must have a due date.\n", stderr); exit(1)
    }
    addReminder(listName: args[2], title: args[3], notes: positional.first,
                due: due, repeatFrequency: repeatFrequency, interval: addInterval)

case "set-due":
    guard args.count >= 5 else { fputs("Usage: reminders-bridge set-due <listName> <title> <\"YYYY-MM-DD HH:mm\">\n", stderr); exit(1) }
    setDueDate(listName: args[2], title: args[3], dateString: args[4])

case "set-repeat":
    let repeatUsage = "Usage: reminders-bridge set-repeat <listName> <title> <daily|weekly|monthly|yearly|none> [interval]\n"
    guard args.count >= 5 else { fputs(repeatUsage, stderr); exit(1) }
    guard let parsed = parseRepeat(args[4]) else {
        fputs("Invalid repeat '\(args[4])'. Use: daily|weekly|monthly|yearly|none\n", stderr); exit(1)
    }
    let repeatInterval = args.count >= 6 ? (Int(args[5]) ?? 0) : 1
    guard repeatInterval >= 1 else { fputs("Invalid interval '\(args[5])'. Use a whole number ≥ 1.\n", stderr); exit(1) }
    setRepeat(listName: args[2], title: args[3], frequency: parsed, interval: repeatInterval)

case "set-notes":
    guard args.count >= 5 else { fputs("Usage: reminders-bridge set-notes <listName> <title> <notes>\n", stderr); exit(1) }
    setNotes(listName: args[2], title: args[3], notes: args[4])

case "rename":
    guard args.count >= 5 else { fputs("Usage: reminders-bridge rename <listName> <oldTitle> <newTitle>\n", stderr); exit(1) }
    renameItem(listName: args[2], oldTitle: args[3], newTitle: args[4])

case "complete":
    guard args.count >= 4 else { fputs("Usage: reminders-bridge complete <listName> <title>\n", stderr); exit(1) }
    completeReminder(listName: args[2], title: args[3])

case "delete":
    guard args.count >= 4 else { fputs("Usage: reminders-bridge delete <listName> <title> [--force]\n", stderr); exit(1) }
    let force = args.contains("--force")
    deleteReminder(listName: args[2], title: args[3], force: force)

default:
    fputs("Unknown command: \(command)\n", stderr)
    exit(1)
}

if commandFailed { exit(1) }
