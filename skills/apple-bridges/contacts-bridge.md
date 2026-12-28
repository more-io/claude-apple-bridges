# contacts-bridge

Search and manage Apple Contacts from Claude Code via the Contacts framework.

**Binary:** `~/.claude/contacts-bridge`

## Commands

### search

Search contacts by name, email, or phone.

```bash
~/.claude/contacts-bridge search <query>
```

| Argument | Required | Description |
|----------|----------|-------------|
| `query` | Yes | Name to search for |

```bash
~/.claude/contacts-bridge search "Thomas"
```

Output shows name, organization, phone numbers, and email addresses.

### show

Show full details for a contact, including address, birthday, and notes.

```bash
~/.claude/contacts-bridge show <name>
```

| Argument | Required | Description |
|----------|----------|-------------|
| `name` | Yes | Contact name to look up |

```bash
~/.claude/contacts-bridge show "Thomas Müller"
```

### add

Add a new contact.

```bash
~/.claude/contacts-bridge add <firstName> [lastName] [phone] [email] [options...]
```

| Argument | Required | Description |
|----------|----------|-------------|
| `firstName` | Yes | First name |
| `lastName` | No | Last name — a contact may have a given name only |
| `phone` | No | Phone number (saved as mobile) |
| `email` | No | Email address (saved as work) |

| Option | Description |
|--------|-------------|
| `--phone <v>` | Phone number; wins over the positional one |
| `--email <v>` | Email address; wins over the positional one |
| `--company <v>` | Company / organisation |
| `--jobtitle <v>` | Job title |
| `--birthday <v>` | `YYYY-MM-DD`, `DD.MM.YYYY`, or `MM-DD` when the year is unknown |
| `--street`, `--zip`, `--city`, `--country` | Postal address; at least one is enough |
| `--label <l>` | Label for the phone, email and address of this call |
| `--note <v>` | Note — **fails**, see the caveat under `update` |

```bash
# Name only
~/.claude/contacts-bridge add "Alex" "Schmidt"

# With phone and email, positional as before
~/.claude/contacts-bridge add "Alex" "Schmidt" "+49 123 456789" "alex@example.com"

# The full form
~/.claude/contacts-bridge add "Alex" "Schmidt" --company "ACME GmbH" --jobtitle "Head of Eng" \
    --phone "+49 123 456789" --birthday "1980-03-07" \
    --street "Teststr. 1" --zip "80331" --city "München" --country "Deutschland" --label work

# Company contact without a last name
~/.claude/contacts-bridge add "Rezeption" --company "Praxis Dr. Meier" --phone "+49 89 123456"
```

An unknown `--flag` is an error rather than a value, so a typo never lands inside a name.

### update

Change one field of a contact. Anything a contact can have several of is **appended**; a field that exists once is **set**.

```bash
~/.claude/contacts-bridge update <name> phone <value> [label]
~/.claude/contacts-bridge update <name> email <value> [label]
~/.claude/contacts-bridge update <name> firstname <value>
~/.claude/contacts-bridge update <name> lastname <value>
~/.claude/contacts-bridge update <name> company <value>
~/.claude/contacts-bridge update <name> jobtitle <value>
~/.claude/contacts-bridge update <name> birthday <value>
~/.claude/contacts-bridge update <name> note <text>
~/.claude/contacts-bridge update <name> address --street <v> --zip <v> --city <v> --country <v> [--label <l>]
```

| Field | Behaviour | Notes |
|-------|-----------|-------|
| `firstname` (or `givenname`) | set | one per contact |
| `lastname` (or `familyname`, `surname`) | set | one per contact |
| `phone` | append | label defaults to `mobile` |
| `email` | append | label defaults to `home` |
| `address` | append | built from the flags; label defaults to `home` |
| `company` (or `organization`) | set | one per contact |
| `jobtitle` (or `position`, `title`) | set | one per contact |
| `birthday` | set | `YYYY-MM-DD`, `DD.MM.YYYY`, or `MM-DD` without a year |
| `note` | — | refused, see below |

| Argument | Required | Description |
|----------|----------|-------------|
| `name` | Yes | Contact name |
| `value` | Yes, except for `address` | Value to append or set |
| `label` | No | `home`/`work`/`mobile`/`main`/`other` or a custom label |

```bash
~/.claude/contacts-bridge update "Alex Schmidt" phone "+49 987 654321"
~/.claude/contacts-bridge update "Alex Schmidt" email "alex.new@example.com" work
~/.claude/contacts-bridge update "Alex Schmidt" company "Neue Firma AG"
~/.claude/contacts-bridge update "Alex Schmidt" jobtitle "CTO"
~/.claude/contacts-bridge update "Alex Schmidt" birthday "07.03.1980"
~/.claude/contacts-bridge update "Alex Schmidt" address --street "Zweitweg 9" --zip "10115" --city "Berlin" --label home
```

**Appending never touches existing values,** so a contact keeps all its numbers and
addresses. Idempotent — a value already present is a no-op (case-insensitive for
email, whitespace-insensitive for phone, compared on the joined line for an
address). To change or drop a phone or email, use `remove` (below).

## Picking one of several contacts with the same name

Contacts matches names loosely, so a first name returns everybody carrying it. A
command that **changes** something therefore refuses rather than guess:

```
'Roe' matches 3 contacts. Repeat the command with one of these ids instead of the name:
  Jane Roe (Head of Eng, ACME GmbH, +49 151 1234567) {id:11111111-2222-3333-4444-555555555555:ABPerson}
  John Roe (+49 151 7654321, john@example.com) {id:66666666-7777-8888-9999-000000000000:ABPerson}
  Mary Roe (Example AG) {id:AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE:ABPerson}
```

- **An exact full name wins** over the loose matches around it, so `update "Jane Roe" …` works while other Roes exist.
- **`show` prints the id** — `🆔 {id:…}` — and that token can be passed wherever a name is expected, in `update`, `remove` and `delete`. Quote it; the braces are shell syntax.
- `search` and `show` are read-only and still list everything they match; only writing commands refuse.

```bash
~/.claude/contacts-bridge show "Jane Roe"
~/.claude/contacts-bridge update "{id:11111111-2222-3333-4444-555555555555:ABPerson}" lastname "Roe-Smith"
```

> **`note` does not work, and cannot be made to.** Since macOS 10.15 the note field
> requires the `com.apple.developer.contacts.notes` entitlement, which Apple grants
> per application — an ad-hoc signed CLI cannot carry it. `update … note` and
> `add --note` fail with exit 1 and name the entitlement. With `add --note` the
> contact and every other field are still written; only the note is skipped. Put
> the information in a Note via `notes-bridge` instead, or in the contact's job
> title / company if it belongs there.

### remove

Remove every phone or email matching a value from a contact. Match is
whitespace-insensitive for phone, case-insensitive for email.

```bash
~/.claude/contacts-bridge remove <name> phone|email <value>
```

```bash
~/.claude/contacts-bridge remove "Alex Schmidt" email "alex.old@example.com"
```

### delete

Delete a contact. Dry-run by default — use `--force` to actually delete.

```bash
~/.claude/contacts-bridge delete <name> [--force]
```

| Argument | Required | Description |
|----------|----------|-------------|
| `name` | Yes | Contact name |
| `--force` | No | Actually delete (without: dry-run preview) |

```bash
# Preview
~/.claude/contacts-bridge delete "Alex Schmidt"

# Actually delete
~/.claude/contacts-bridge delete "Alex Schmidt" --force
```

### birthdays-today

Show contacts with a birthday today.

```bash
~/.claude/contacts-bridge birthdays-today
```

### birthdays-upcoming

Show upcoming birthdays within the next N days.

```bash
~/.claude/contacts-bridge birthdays-upcoming <days>
```

| Argument | Required | Description |
|----------|----------|-------------|
| `days` | Yes | Number of days to look ahead |

```bash
~/.claude/contacts-bridge birthdays-upcoming 30
```

Output example:

```
3 birthday(s) in the next 30 days:
  Tomorrow (5.3): Anna Müller
  In 12 days (17.3): Max Weber
  In 28 days (2.4): Lisa Schmidt
```

## Common Workflows

### Quick contact lookup

```bash
~/.claude/contacts-bridge search "Rob"
~/.claude/contacts-bridge show "Robert Johnson"
```

### Birthday check

```bash
~/.claude/contacts-bridge birthdays-today
~/.claude/contacts-bridge birthdays-upcoming 7
```
