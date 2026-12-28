#!/usr/bin/env swift

// contacts-bridge.swift
// Copyright © 2026 Tobias Stöger (tstoegi). Licensed under the MIT License.
// A small CLI bridge for Claude Code to access Apple Contacts via Contacts framework.
// Usage:
//   contacts-bridge search <query>                                  - Search by name, email or phone
//   contacts-bridge show <name>                                     - Show full details for a contact
//   contacts-bridge add <firstName> <lastName> [phone] [email]      - Add a new contact
//   contacts-bridge add <firstName> <lastName> [--phone <v>] [--email <v>] [--company <v>]
//                   [--jobtitle <v>] [--birthday <v>] [--note <v>] [--street <v>]
//                   [--zip <v>] [--city <v>] [--country <v>] [--label <l>]
//   contacts-bridge update <name> phone <value> [label]            - Add a phone (append, keeps existing)
//   contacts-bridge update <name> email <value> [label]            - Add an email (append, keeps existing)
//   contacts-bridge update <name> firstname|lastname <value>         - Set the name (single-valued)
//   contacts-bridge update <name> company|jobtitle <value>          - Set company / job title (single-valued)
//   contacts-bridge update <name> birthday <value>                  - Set birthday (YYYY-MM-DD, DD.MM.YYYY or MM-DD)
//   contacts-bridge update <name> note <value>                      - Set the note (needs an Apple entitlement)
//   contacts-bridge update <name> address --street … --zip … --city … --country … [--label <l>]
//                                                                   - Append a postal address
//   contacts-bridge remove <name> phone|email <value>               - Remove a matching phone/email
//   contacts-bridge delete <name> [--force]                         - Delete a contact
//   contacts-bridge birthdays-today                                 - Contacts with birthday today
//   contacts-bridge birthdays-upcoming <days>                       - Upcoming birthdays in N days

import Contacts
import Foundation

let store = CNContactStore()

func requestAccess() async -> Bool {
    do {
        return try await store.requestAccess(for: .contacts)
    } catch {
        fputs("Error requesting access: \(error.localizedDescription)\n", stderr)
        return false
    }
}

// MARK: - Helpers

let fetchKeys: [CNKeyDescriptor] = [
    CNContactGivenNameKey as CNKeyDescriptor,
    CNContactFamilyNameKey as CNKeyDescriptor,
    CNContactOrganizationNameKey as CNKeyDescriptor,
    CNContactJobTitleKey as CNKeyDescriptor,
    CNContactPhoneNumbersKey as CNKeyDescriptor,
    CNContactEmailAddressesKey as CNKeyDescriptor,
    CNContactBirthdayKey as CNKeyDescriptor,
    CNContactPostalAddressesKey as CNKeyDescriptor,
]

// CNContactNoteKey is deliberately NOT in fetchKeys. Since macOS 10.15 reading or
// writing it needs com.apple.developer.contacts.notes, an entitlement Apple grants
// per application — ad-hoc signing cannot produce it. Asking for the key without it
// makes the whole fetch fail, which would take every other command down with it, so
// the note path asks separately and reports the refusal on its own.
let fetchKeysWithNote: [CNKeyDescriptor] = fetchKeys + [CNContactNoteKey as CNKeyDescriptor]

// MARK: - Option Parsing

/// Splits arguments into positional values and named options. Every known flag
/// takes the next argument as its value. An unknown `--flag` is an error rather
/// than a positional value, so a typo never ends up silently inside a name.
struct ParsedOptions {
    var positional: [String] = []
    var options: [String: String] = [:]
}

struct OptionError: Error { let message: String }

func parseOptions(_ argv: [String], from index: Int, known: Set<String>) -> Result<ParsedOptions, OptionError> {
    var parsed = ParsedOptions()
    var i = index
    while i < argv.count {
        let arg = argv[i]
        if arg.hasPrefix("--") {
            guard known.contains(arg) else {
                return .failure(OptionError(message: "Unknown option '\(arg)'. Known: \(known.sorted().joined(separator: ", "))"))
            }
            guard i + 1 < argv.count else { return .failure(OptionError(message: "\(arg) needs a value.")) }
            parsed.options[arg] = argv[i + 1]
            i += 2
        } else {
            parsed.positional.append(arg)
            i += 1
        }
    }
    return .success(parsed)
}

/// Accepts YYYY-MM-DD, DD.MM.YYYY and a year-less MM-DD / --MM-DD, which is how
/// Contacts stores a birthday whose year is unknown.
func parseBirthday(_ raw: String) -> DateComponents? {
    let value = raw.hasPrefix("--") ? String(raw.dropFirst(2)) : raw
    var components = DateComponents()
    let iso = value.split(separator: "-", omittingEmptySubsequences: true).map(String.init)
    let dotted = value.split(separator: ".", omittingEmptySubsequences: true).map(String.init)

    if iso.count == 3, let y = Int(iso[0]), let m = Int(iso[1]), let d = Int(iso[2]) {
        components.year = y; components.month = m; components.day = d
    } else if iso.count == 2, let m = Int(iso[0]), let d = Int(iso[1]) {
        components.month = m; components.day = d
    } else if dotted.count == 3, let d = Int(dotted[0]), let m = Int(dotted[1]), let y = Int(dotted[2]) {
        components.year = y; components.month = m; components.day = d
    } else {
        return nil
    }
    guard let month = components.month, (1...12).contains(month),
          let day = components.day, (1...31).contains(day) else { return nil }
    return components
}

/// Builds a postal address from the address flags. Returns nil when none were
/// given; an address with every field empty is never written.
func postalAddress(from options: [String: String]) -> CNMutablePostalAddress? {
    let street = options["--street"], zip = options["--zip"]
    let city = options["--city"], country = options["--country"]
    guard street != nil || zip != nil || city != nil || country != nil else { return nil }
    let address = CNMutablePostalAddress()
    address.street = street ?? ""
    address.postalCode = zip ?? ""
    address.city = city ?? ""
    address.country = country ?? ""
    return address
}

func addressLine(_ a: CNPostalAddress) -> String {
    [a.street, a.postalCode, a.city, a.country].filter { !$0.isEmpty }.joined(separator: ", ")
}

/// Maps a user-supplied label to a generic Contacts label (addresses and the
/// like), passing custom labels through unchanged.
func mapGenericLabel(_ label: String?) -> String? {
    guard let raw = label else { return nil }
    switch raw.lowercased() {
    case "home": return CNLabelHome
    case "work": return CNLabelWork
    case "other": return CNLabelOther
    default: return raw
    }
}

func fullName(_ contact: CNContact) -> String {
    "\(contact.givenName) \(contact.familyName)".trimmingCharacters(in: .whitespaces)
}

func formatContact(_ contact: CNContact, detailed: Bool = false) {
    // Job title and company read as one line: "Jane Roe (Head of Eng, ACME)".
    let role = contact.isKeyAvailable(CNContactJobTitleKey) ? contact.jobTitle : ""
    let parts = [role, contact.organizationName].filter { !$0.isEmpty }
    let org = parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))"
    print("\(fullName(contact))\(org)")

    for phone in contact.phoneNumbers {
        let label = phone.label.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } ?? ""
        print("  📞 \(phone.value.stringValue)\(label.isEmpty ? "" : "  [\(label)]")")
    }

    for email in contact.emailAddresses {
        let label = email.label.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } ?? ""
        print("  ✉️  \(email.value)\(label.isEmpty ? "" : "  [\(label)]")")
    }

    if detailed {
        // Only in the detailed view: `show` is where one goes to fetch an id, while
        // `search` stays readable across twenty hits.
        print("  🆔 {id:\(contact.identifier)}")
        if contact.isKeyAvailable(CNContactNoteKey), !contact.note.isEmpty {
            print("  📝 \(contact.note)")
        }
        if let bday = contact.birthday, let day = bday.day, let month = bday.month {
            let year = bday.year.map { "\($0)" } ?? ""
            print("  🎂 \(day).\(month).\(year)")
        }
        for address in contact.postalAddresses {
            let label = address.label.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } ?? ""
            print("  🏠 \(addressLine(address.value))\(label.isEmpty ? "" : "  [\(label)]")")
        }
    }
}

func findContacts(matching name: String) throws -> [CNContact] {
    let predicate = CNContact.predicateForContacts(matchingName: name)
    return try store.unifiedContacts(matching: predicate, keysToFetch: fetchKeys)
}

// MARK: - Picking the Right Contact

// `predicateForContacts(matchingName:)` matches loosely and by design: "Thomas"
// returns every Thomas in the address book. Every writing command used to take
// `contacts.first` of that — whichever one Contacts happened to return — so
// `update "Thomas" company …` or `delete "Thomas" --force` could hit a namesake.
// On the machine this was found on, 20 contacts share that first name. Same shape
// of bug as the one fixed in reminders-bridge on 20.12.2026, same remedy: an id
// wins over a name, and a tie is refused instead of guessed.
enum ContactMatch {
    case one(CNContact)
    case miss
    case ambiguous([CNContact])
}

/// `show` prints "{id:…}" after every contact; that token, and the bare
/// identifier inside it, work wherever a name is expected.
func resolveContact(_ contacts: [CNContact], selector: String) -> ContactMatch {
    if selector.hasPrefix("{id:") && selector.hasSuffix("}") {
        let id = String(selector.dropFirst(4).dropLast())
        if let hit = contacts.first(where: { $0.identifier == id }) { return .one(hit) }
        return .miss
    }
    if let hit = contacts.first(where: { $0.identifier == selector }) { return .one(hit) }
    switch contacts.count {
    case 0:  return .miss
    case 1:  return .one(contacts[0])
    default:
        // An exact full-name hit beats the loose matches around it: "Jane Roe" must
        // not be refused merely because "Jane Roeder" exists too.
        let exact = contacts.filter { fullName($0).lowercased() == selector.lowercased() }
        if exact.count == 1 { return .one(exact[0]) }
        return .ambiguous(exact.isEmpty ? contacts : exact)
    }
}

/// One line per candidate, with enough to tell people apart plus the id to pass back.
func describeContact(_ contact: CNContact) -> String {
    var parts: [String] = []
    if contact.isKeyAvailable(CNContactJobTitleKey), !contact.jobTitle.isEmpty { parts.append(contact.jobTitle) }
    if !contact.organizationName.isEmpty { parts.append(contact.organizationName) }
    if let phone = contact.phoneNumbers.first { parts.append(phone.value.stringValue) }
    if let mail = contact.emailAddresses.first { parts.append(mail.value as String) }
    // Some contacts carry the same string as job title and company; printing it
    // twice helps nobody tell them apart.
    var seen = Set<String>()
    let unique = parts.filter { seen.insert($0).inserted }
    let detail = unique.isEmpty ? "" : " (\(unique.joined(separator: ", ")))"
    return "\(fullName(contact))\(detail) {id:\(contact.identifier)}"
}

/// Looks a contact up for a writing command. Prints the reason and exits when it
/// cannot name exactly one — a write never falls back to a guess.
func pickContact(_ selector: String, keysToFetch: [CNKeyDescriptor] = fetchKeys) -> CNContact {
    // An id has to be looked up BY id: the name predicate would search for the
    // identifier as if it were a name and come back empty.
    let identifier: String? = {
        if selector.hasPrefix("{id:") && selector.hasSuffix("}") {
            return String(selector.dropFirst(4).dropLast())
        }
        return selector.hasSuffix(":ABPerson") ? selector : nil
    }()

    let contacts: [CNContact]
    do {
        let predicate = identifier.map { CNContact.predicateForContacts(withIdentifiers: [$0]) }
            ?? CNContact.predicateForContacts(matchingName: selector)
        contacts = try store.unifiedContacts(matching: predicate, keysToFetch: keysToFetch)
    } catch {
        // An id that belongs to no contact makes the fetch fail rather than return
        // an empty list, which is a miss, not an error worth a stack of its own.
        if identifier != nil {
            fputs("Contact '\(selector)' not found.\n", stderr); exit(1)
        }
        fputs("Error: \(error.localizedDescription)\n", stderr); exit(1)
    }
    if identifier != nil {
        guard let hit = contacts.first else {
            fputs("Contact '\(selector)' not found.\n", stderr); exit(1)
        }
        return hit
    }
    switch resolveContact(contacts, selector: selector) {
    case .one(let contact):
        return contact
    case .miss:
        fputs("Contact '\(selector)' not found.\n", stderr); exit(1)
    case .ambiguous(let matches):
        fputs("'\(selector)' matches \(matches.count) contacts. Repeat the command with "
              + "one of these ids instead of the name:\n", stderr)
        for contact in matches { fputs("  \(describeContact(contact))\n", stderr) }
        exit(1)
    }
}

// MARK: - Commands

func searchContacts(query: String) {
    do {
        let contacts = try findContacts(matching: query)
        if contacts.isEmpty { print("No contacts found for '\(query)'"); return }
        print("\(contacts.count) result(s) for '\(query)':")
        print(String(repeating: "-", count: 40))
        contacts.forEach { formatContact($0); print() }
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr); exit(1)
    }
}

func showContact(name: String) {
    do {
        let contacts = try findContacts(matching: name)
        if contacts.isEmpty { print("No contact found for '\(name)'"); return }
        contacts.forEach { formatContact($0, detailed: true); print() }
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr); exit(1)
    }
}

/// Creates a contact. `phone`/`email` keep the original positional form working;
/// everything else arrives through the named options. A note is only attempted
/// when one was asked for, because it needs an entitlement we do not have — and
/// a contact is never silently dropped over it: name and all other fields are
/// saved first, the note is reported separately.
func addContact(firstName: String, lastName: String, phone: String?, email: String?,
                options: [String: String] = [:]) {
    let contact = CNMutableContact()
    contact.givenName = firstName
    contact.familyName = lastName

    let label = options["--label"]
    if let phone {
        contact.phoneNumbers = [CNLabeledValue(label: mapPhoneLabel(label) ?? CNLabelPhoneNumberMobile,
                                               value: CNPhoneNumber(stringValue: phone))]
    }
    if let email {
        contact.emailAddresses = [CNLabeledValue(label: mapEmailLabel(label) ?? CNLabelWork,
                                                 value: email as NSString)]
    }
    if let company = options["--company"] { contact.organizationName = company }
    if let jobtitle = options["--jobtitle"] { contact.jobTitle = jobtitle }
    if let raw = options["--birthday"] {
        guard let components = parseBirthday(raw) else {
            fputs("Invalid birthday '\(raw)'. Use YYYY-MM-DD, DD.MM.YYYY or MM-DD.\n", stderr); exit(1)
        }
        contact.birthday = components
    }
    if let address = postalAddress(from: options) {
        contact.postalAddresses = [CNLabeledValue(label: mapGenericLabel(label) ?? CNLabelHome,
                                                  value: address)]
    }

    let saveRequest = CNSaveRequest()
    saveRequest.add(contact, toContainerWithIdentifier: nil)
    do {
        try store.execute(saveRequest)
        print("Added contact: \(firstName) \(lastName)".trimmingCharacters(in: .whitespaces))
    } catch {
        fputs("Error saving contact: \(error.localizedDescription)\n", stderr); exit(1)
    }

    if let note = options["--note"] {
        // The success line above is on stdout, the note's refusal on stderr —
        // without a flush the two arrive out of order in a terminal.
        fflush(stdout)
        setContactNote(name: "\(firstName) \(lastName)".trimmingCharacters(in: .whitespaces), note: note)
    }
}

/// Writes a contact's note. Separate from the other fields because
/// com.apple.developer.contacts.notes is an Apple-granted entitlement that an
/// ad-hoc signed CLI cannot carry: the fetch for the note key already fails. The
/// failure is reported as what it is instead of being passed off as an error of
/// the caller's making.
func setContactNote(name: String, note: String) {
    let contact = pickContact(name, keysToFetch: fetchKeysWithNote)
    do {
        // The fetch does NOT throw when the entitlement is missing — it quietly
        // returns the contact without the note key, and `setNote` then raises an
        // Objective-C exception that Swift cannot catch (the process aborts with
        // signal 6). So the key has to be checked before it is touched.
        guard contact.isKeyAvailable(CNContactNoteKey) else {
            fputs("Cannot write the note: macOS restricts contact notes to apps holding "
                  + "the com.apple.developer.contacts.notes entitlement, which Apple grants "
                  + "per application — an ad-hoc signed CLI cannot carry it. Every other "
                  + "field was written; only the note was skipped.\n", stderr)
            exit(1)
        }
        guard let mutable = contact.mutableCopy() as? CNMutableContact else { exit(1) }
        mutable.note = note
        let saveRequest = CNSaveRequest()
        saveRequest.update(mutable)
        try store.execute(saveRequest)
        print("Set note for \(fullName(contact))")
    } catch {
        fputs("Cannot write the note: macOS restricts contact notes to apps holding "
              + "the com.apple.developer.contacts.notes entitlement, which Apple grants "
              + "per application and an ad-hoc signed binary cannot have.\n"
              + "Underlying error: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

/// Maps a user-supplied label to a Contacts email label, passing custom
/// labels through unchanged. Returns nil when no label was given.
func mapEmailLabel(_ label: String?) -> String? {
    guard let raw = label else { return nil }
    switch raw.lowercased() {
    case "home": return CNLabelHome
    case "work": return CNLabelWork
    case "other": return CNLabelOther
    default: return raw
    }
}

/// Maps a user-supplied label to a Contacts phone label, passing custom
/// labels through unchanged. Returns nil when no label was given.
func mapPhoneLabel(_ label: String?) -> String? {
    guard let raw = label else { return nil }
    switch raw.lowercased() {
    case "mobile", "cell": return CNLabelPhoneNumberMobile
    case "home": return CNLabelHome
    case "work": return CNLabelWork
    case "main": return CNLabelPhoneNumberMain
    case "other": return CNLabelOther
    default: return raw
    }
}

/// Appends a phone or email to a contact, PRESERVING existing values.
/// Idempotent: a value already present (case-insensitive for email,
/// whitespace-insensitive for phone) is a no-op. Optional label defaults to
/// mobile (phone) / home (email). This intentionally never replaces the whole
/// list — the previous replace-semantics silently dropped a contact's other
/// numbers/addresses.
func updateContact(name: String, field: String, value: String, label: String?,
                   options: [String: String] = [:]) {
    let contact = pickContact(name)
    do {
        guard let mutable = contact.mutableCopy() as? CNMutableContact else { exit(1) }

        switch field.lowercased() {
        case "phone":
            let normalized = value.filter { !$0.isWhitespace }
            let exists = mutable.phoneNumbers.contains {
                $0.value.stringValue.filter { !$0.isWhitespace } == normalized
            }
            if exists {
                print("Phone already present for \(fullName(contact)): \(value)")
                return
            }
            let phoneLabel = mapPhoneLabel(label) ?? CNLabelPhoneNumberMobile
            mutable.phoneNumbers.append(
                CNLabeledValue(label: phoneLabel, value: CNPhoneNumber(stringValue: value)))
        case "email":
            let exists = mutable.emailAddresses.contains {
                ($0.value as String).lowercased() == value.lowercased()
            }
            if exists {
                print("Email already present for \(fullName(contact)): \(value)")
                return
            }
            let emailLabel = mapEmailLabel(label) ?? CNLabelHome
            mutable.emailAddresses.append(
                CNLabeledValue(label: emailLabel, value: value as NSString))

        // Company and job title are single-valued in Contacts — there is no list
        // to append to, so these set. Everything multi-valued keeps appending.
        // The name itself was unsettable until 28.12.2026: a contact created with
        // only a given name could never be completed from here.
        case "firstname", "givenname":
            if mutable.givenName == value {
                print("First name already set for \(fullName(contact)): \(value)"); return
            }
            mutable.givenName = value
        case "lastname", "familyname", "surname":
            if mutable.familyName == value {
                print("Last name already set for \(fullName(contact)): \(value)"); return
            }
            mutable.familyName = value

        case "company", "organization":
            if mutable.organizationName == value {
                print("Company already set for \(fullName(contact)): \(value)"); return
            }
            mutable.organizationName = value
        case "jobtitle", "position", "title":
            if mutable.jobTitle == value {
                print("Job title already set for \(fullName(contact)): \(value)"); return
            }
            mutable.jobTitle = value

        case "birthday":
            guard let components = parseBirthday(value) else {
                fputs("Invalid birthday '\(value)'. Use YYYY-MM-DD, DD.MM.YYYY or MM-DD.\n", stderr)
                exit(1)
            }
            mutable.birthday = components

        case "address":
            guard let address = postalAddress(from: options) else {
                fputs("address needs at least one of --street, --zip, --city, --country.\n", stderr)
                exit(1)
            }
            let incoming = addressLine(address)
            if mutable.postalAddresses.contains(where: { addressLine($0.value) == incoming }) {
                print("Address already present for \(fullName(contact)): \(incoming)"); return
            }
            mutable.postalAddresses.append(
                CNLabeledValue(label: mapGenericLabel(label) ?? CNLabelHome, value: address))

        default:
            fputs("Unknown field '\(field)'. Use phone, email, firstname, lastname, "
                  + "company, jobtitle, birthday, address or note.\n", stderr)
            exit(1)
        }

        let saveRequest = CNSaveRequest()
        saveRequest.update(mutable)
        try store.execute(saveRequest)

        switch field.lowercased() {
        case "firstname", "givenname":         print("Set first name: \(fullName(contact)) → \(value)")
        case "lastname", "familyname", "surname": print("Set last name: \(fullName(contact)) → \(value)")
        case "company", "organization":        print("Set company for \(fullName(contact)): \(value)")
        case "jobtitle", "position", "title":  print("Set job title for \(fullName(contact)): \(value)")
        case "birthday":                       print("Set birthday for \(fullName(contact)): \(value)")
        case "address":                         print("Added address for \(fullName(contact)): \(value)")
        default:                                print("Added \(field) for \(fullName(contact)): \(value)")
        }
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr); exit(1)
    }
}

/// Removes every phone or email matching the given value from a contact.
/// Match is whitespace-insensitive for phone, case-insensitive for email.
func removeContactField(name: String, field: String, value: String) {
    let contact = pickContact(name)
    do {
        guard let mutable = contact.mutableCopy() as? CNMutableContact else { exit(1) }

        var removed = 0
        switch field.lowercased() {
        case "phone":
            let normalized = value.filter { !$0.isWhitespace }
            let before = mutable.phoneNumbers.count
            mutable.phoneNumbers.removeAll {
                $0.value.stringValue.filter { !$0.isWhitespace } == normalized
            }
            removed = before - mutable.phoneNumbers.count
        case "email":
            let before = mutable.emailAddresses.count
            mutable.emailAddresses.removeAll {
                ($0.value as String).lowercased() == value.lowercased()
            }
            removed = before - mutable.emailAddresses.count
        default:
            fputs("Unknown field '\(field)'. Use 'phone' or 'email'.\n", stderr); exit(1)
        }

        if removed == 0 {
            print("No matching \(field) '\(value)' found for \(fullName(contact)).")
            return
        }
        let saveRequest = CNSaveRequest()
        saveRequest.update(mutable)
        try store.execute(saveRequest)
        print("Removed \(removed) \(field)(s) '\(value)' from \(fullName(contact))")
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr); exit(1)
    }
}

func deleteContact(name: String, force: Bool) {
    let contact = pickContact(name)
    do {
        guard force else {
            print("Would delete contact: \(fullName(contact)) {id:\(contact.identifier)}")
            if !contact.phoneNumbers.isEmpty {
                print("  📞 \(contact.phoneNumbers.map { $0.value.stringValue }.joined(separator: ", "))")
            }
            if !contact.emailAddresses.isEmpty {
                print("  ✉️  \(contact.emailAddresses.map { $0.value as String }.joined(separator: ", "))")
            }
            print("Re-run with --force to actually delete.")
            return
        }
        guard let mutable = contact.mutableCopy() as? CNMutableContact else { exit(1) }
        let saveRequest = CNSaveRequest()
        saveRequest.delete(mutable)
        try store.execute(saveRequest)
        print("Deleted contact: \(fullName(contact))")
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr); exit(1)
    }
}

func birthdaysToday() {
    let cal = Calendar.current
    let today = cal.dateComponents([.month, .day], from: Date())

    do {
        let allContacts = try store.unifiedContacts(
            matching: CNContact.predicateForContactsInContainer(withIdentifier: store.defaultContainerIdentifier()),
            keysToFetch: fetchKeys
        )
        let matches = allContacts.filter { contact in
            guard let bday = contact.birthday,
                  let month = bday.month, let day = bday.day else { return false }
            return month == today.month && day == today.day
        }
        if matches.isEmpty {
            print("No birthdays today.")
        } else {
            print("\(matches.count) birthday(s) today:")
            matches.forEach { formatContact($0); print() }
        }
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr); exit(1)
    }
}

func birthdaysUpcoming(days: Int) {
    let cal = Calendar.current
    let today = Date()

    do {
        let allContacts = try store.unifiedContacts(
            matching: CNContact.predicateForContactsInContainer(withIdentifier: store.defaultContainerIdentifier()),
            keysToFetch: fetchKeys
        )

        var upcoming: [(contact: CNContact, daysUntil: Int, date: DateComponents)] = []

        for contact in allContacts {
            guard let bday = contact.birthday,
                  let month = bday.month, let day = bday.day else { continue }

            let currentYear = cal.component(.year, from: today)
            for yearOffset in 0...1 {
                var nextBday = DateComponents()
                nextBday.year = currentYear + yearOffset
                nextBday.month = month
                nextBday.day = day
                if let bdayDate = cal.date(from: nextBday) {
                    let diff = cal.dateComponents([.day], from: cal.startOfDay(for: today), to: cal.startOfDay(for: bdayDate)).day ?? 0
                    if diff >= 0 && diff <= days {
                        upcoming.append((contact, diff, bday))
                        break
                    }
                }
            }
        }

        upcoming.sort { $0.daysUntil < $1.daysUntil }

        if upcoming.isEmpty {
            print("No birthdays in the next \(days) days.")
        } else {
            print("\(upcoming.count) birthday(s) in the next \(days) days:")
            for entry in upcoming {
                let when = entry.daysUntil == 0 ? "Today" : entry.daysUntil == 1 ? "Tomorrow" : "In \(entry.daysUntil) days"
                let year = entry.date.year.map { " \($0)" } ?? ""
                print("  \(when) (\(entry.date.day!).\(entry.date.month!)\(year)): \(fullName(entry.contact))")
            }
        }
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr); exit(1)
    }
}

// MARK: - Main

let args = CommandLine.arguments

guard args.count >= 2 else {
    print("Usage:")
    print("  contacts-bridge search <query>")
    print("  contacts-bridge show <name>")
    print("  contacts-bridge add <firstName> [lastName] [phone] [email]")
    print("            [--phone <v>] [--email <v>] [--company <v>] [--jobtitle <v>]")
    print("            [--birthday <v>] [--note <v>] [--label <l>]")
    print("            [--street <v>] [--zip <v>] [--city <v>] [--country <v>]")
    print("  contacts-bridge update <name> phone <value> [label]   (append, keeps existing)")
    print("  contacts-bridge update <name> email <value> [label]   (append, keeps existing)")
    print("  contacts-bridge update <name> firstname|lastname <value>  (set, single-valued)")
    print("  contacts-bridge update <name> company|jobtitle <value>   (set, single-valued)")
    print("  contacts-bridge update <name> birthday <YYYY-MM-DD|DD.MM.YYYY|MM-DD>")
    print("  contacts-bridge update <name> note <text>             (needs an Apple entitlement)")
    print("  contacts-bridge update <name> address --street <v> --zip <v> --city <v> --country <v> [--label <l>]")
    print("  contacts-bridge remove <name> phone|email <value>")
    print("  contacts-bridge delete <name> [--force]")
    print("  contacts-bridge birthdays-today")
    print("  contacts-bridge birthdays-upcoming <days>")
    print("")
    print("  <name> matches loosely, so it can hit several contacts. A writing command")
    print("  then changes nothing and lists the candidates with their ids; pass such an")
    print("  id, as `show` prints it, in place of the name. An exact full name wins over")
    print("  the loose matches around it.")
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
    fputs("No access to Contacts. Please grant permission in System Settings > Privacy & Security > Contacts.\n", stderr)
    exit(1)
}

let command = args[1]

switch command {
case "search":
    guard args.count >= 3 else { fputs("Usage: contacts-bridge search <query>\n", stderr); exit(1) }
    searchContacts(query: args[2])

case "show":
    guard args.count >= 3 else { fputs("Usage: contacts-bridge show <name>\n", stderr); exit(1) }
    showContact(name: args[2])

case "add":
    let addUsage = """
    Usage: contacts-bridge add <firstName> [lastName] [phone] [email]
                 [--phone <v>] [--email <v>] [--company <v>] [--jobtitle <v>]
                 [--birthday <YYYY-MM-DD|DD.MM.YYYY|MM-DD>] [--note <v>]
                 [--street <v>] [--zip <v>] [--city <v>] [--country <v>] [--label <l>]

    """
    guard args.count >= 3, !args[2].hasPrefix("--") else { fputs(addUsage, stderr); exit(1) }
    // A contact may have a given name only, so a flag in third position means
    // "no last name" rather than a last name called "--company".
    let hasLastName = args.count >= 4 && !args[3].hasPrefix("--")
    let addLastName = hasLastName ? args[3] : ""
    let addOptions: Set<String> = ["--phone", "--email", "--company", "--jobtitle", "--birthday",
                                   "--note", "--street", "--zip", "--city", "--country", "--label"]
    switch parseOptions(args, from: hasLastName ? 4 : 3, known: addOptions) {
    case .failure(let message):
        fputs("\(message.message)\n\n\(addUsage)", stderr); exit(1)
    case .success(let parsed):
        // The positional [phone] [email] form keeps working; a flag wins over it.
        let phone = parsed.options["--phone"] ?? parsed.positional.first
        let email = parsed.options["--email"] ?? (parsed.positional.count >= 2 ? parsed.positional[1] : nil)
        addContact(firstName: args[2], lastName: addLastName, phone: phone, email: email,
                   options: parsed.options)
    }

case "update":
    let updateUsage = """
    Usage: contacts-bridge update <name> phone|email <value> [label]      (append)
           contacts-bridge update <name> firstname|lastname <value>       (set)
           contacts-bridge update <name> company|jobtitle <value>         (set)
           contacts-bridge update <name> birthday <YYYY-MM-DD|DD.MM.YYYY|MM-DD>
           contacts-bridge update <name> note <text>
           contacts-bridge update <name> address --street <v> --zip <v> --city <v> --country <v> [--label <l>]

    """
    guard args.count >= 4 else { fputs(updateUsage, stderr); exit(1) }
    let updateField = args[3].lowercased()
    switch parseOptions(args, from: 4, known: ["--street", "--zip", "--city", "--country", "--label"]) {
    case .failure(let message):
        fputs("\(message.message)\n\n\(updateUsage)", stderr); exit(1)
    case .success(let parsed):
        let updateLabel = parsed.options["--label"]
            ?? (parsed.positional.count >= 2 ? parsed.positional[1] : nil)
        if updateField == "address" {
            // An address comes entirely from flags — there is no positional value.
            guard let address = postalAddress(from: parsed.options) else {
                fputs("address needs at least one of --street, --zip, --city, --country.\n\n\(updateUsage)", stderr)
                exit(1)
            }
            updateContact(name: args[2], field: updateField, value: addressLine(address),
                          label: updateLabel, options: parsed.options)
        } else if updateField == "note" {
            guard let note = parsed.positional.first else { fputs(updateUsage, stderr); exit(1) }
            setContactNote(name: args[2], note: note)
        } else {
            guard let value = parsed.positional.first else { fputs(updateUsage, stderr); exit(1) }
            updateContact(name: args[2], field: updateField, value: value,
                          label: updateLabel, options: parsed.options)
        }
    }

case "remove":
    guard args.count >= 5 else { fputs("Usage: contacts-bridge remove <name> phone|email <value>\n", stderr); exit(1) }
    removeContactField(name: args[2], field: args[3], value: args[4])

case "delete":
    guard args.count >= 3 else { fputs("Usage: contacts-bridge delete <name> [--force]\n", stderr); exit(1) }
    let force = args.contains("--force")
    deleteContact(name: args[2], force: force)

case "birthdays-today":
    birthdaysToday()

case "birthdays-upcoming":
    guard args.count >= 3, let days = Int(args[2]) else {
        fputs("Usage: contacts-bridge birthdays-upcoming <days>\n", stderr); exit(1)
    }
    birthdaysUpcoming(days: days)

default:
    fputs("Unknown command: \(command)\n", stderr)
    exit(1)
}
