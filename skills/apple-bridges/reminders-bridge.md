# reminders-bridge

Manage Apple Reminders from Claude Code via EventKit.

**Binary:** `~/.claude/reminders-bridge`

## Commands

### lists

List all reminder lists.

```bash
~/.claude/reminders-bridge lists
```

### create-list

Create a new reminder list.

```bash
~/.claude/reminders-bridge create-list <listName>
```

| Argument | Required | Description |
|----------|----------|-------------|
| `listName` | Yes | Name for the new list |

```bash
~/.claude/reminders-bridge create-list "Project Ideas"
```

### items

Show all reminders in a list (completed and incomplete).

```bash
~/.claude/reminders-bridge items <listName>
```

| Argument | Required | Description |
|----------|----------|-------------|
| `listName` | Yes | Name of the reminder list |

### incomplete

Show only incomplete reminders in a list.

```bash
~/.claude/reminders-bridge incomplete <listName>
```

| Argument | Required | Description |
|----------|----------|-------------|
| `listName` | Yes | Name of the reminder list |

### today

Show reminders due today across all lists.

```bash
~/.claude/reminders-bridge today
```

### overdue

Show all overdue reminders across all lists.

```bash
~/.claude/reminders-bridge overdue
```

### search

Search reminders by title and notes across all lists.

```bash
~/.claude/reminders-bridge search <query>
```

| Argument | Required | Description |
|----------|----------|-------------|
| `query` | Yes | Search term (case-insensitive, matches title and notes) |

```bash
~/.claude/reminders-bridge search "PR review"
```

### add

Add a new reminder to a list.

```bash
~/.claude/reminders-bridge add <listName> <title> [notes] [--due "YYYY-MM-DD HH:mm"] [--repeat <freq>] [--interval <n>]
```

| Argument | Required | Description |
|----------|----------|-------------|
| `listName` | Yes | Target reminder list |
| `title` | Yes | Reminder title |
| `notes` | No | Additional notes |
| `--due` | No | Due date, `YYYY-MM-DD HH:mm` |
| `--repeat` | No | `daily`, `weekly`, `monthly`, `yearly` — **requires `--due`** |
| `--interval` | No | Repeat every n periods (default 1) |

All flags are validated before anything is saved: a bad date, an unknown frequency or `--repeat` without `--due` exits 1 and creates nothing.

```bash
# Without notes
~/.claude/reminders-bridge add "Work" "Review PR #42"

# With notes
~/.claude/reminders-bridge add "Work" "Review PR #42" "Focus on auth changes in src/login.swift"

# Due and repeating weekly, in one call
~/.claude/reminders-bridge add "Claude" "Run /doctor" --due "2026-09-21 09:00" --repeat weekly
```

### set-due

Set or update the due date of a reminder.

```bash
~/.claude/reminders-bridge set-due <listName> <title> <datetime>
```

| Argument | Required | Description |
|----------|----------|-------------|
| `listName` | Yes | Reminder list name |
| `title` | Yes | Reminder title (the open copy), or the `{id:…}` from a listing |
| `datetime` | Yes | Due date in `YYYY-MM-DD HH:mm` format |

```bash
~/.claude/reminders-bridge set-due "Work" "Review PR #42" "2026-03-01 09:00"
```

### set-repeat

Set, change or remove the repeat rule of a reminder. Replaces any existing rule.

```bash
~/.claude/reminders-bridge set-repeat <listName> <title> <daily|weekly|monthly|yearly|none> [interval]
```

| Argument | Required | Description |
|----------|----------|-------------|
| `listName` | Yes | Reminder list name |
| `title` | Yes | Reminder title (the open copy), or the `{id:…}` from a listing |
| frequency | Yes | `daily`, `weekly`, `monthly`, `yearly`, or `none` to remove the repeat |
| `interval` | No | Every n periods, default 1 (`monthly 2` = every two months) |

**Needs a due date.** The repetition runs from the due date — a weekly repeat falls on the due date's weekday. Without a due date the command exits 1 and prints the `set-due` call to run first. `none` works without one.

Exit code 1 on every miss (unknown title, no due date, invalid frequency) — a miss never looks like success.

```bash
~/.claude/reminders-bridge set-repeat "Claude" "Run /doctor" weekly
~/.claude/reminders-bridge set-repeat "Home" "Change filter" monthly 3
~/.claude/reminders-bridge set-repeat "Claude" "Run /doctor" none
```

Read it back with `incomplete`: the line shows `[repeats: weekly]` or `[repeats: monthly (every 3)]`.

### set-notes

Set or update the notes of a reminder.

```bash
~/.claude/reminders-bridge set-notes <listName> <title> <notes>
```

| Argument | Required | Description |
|----------|----------|-------------|
| `listName` | Yes | Reminder list name |
| `title` | Yes | Reminder title (the open copy), or the `{id:…}` from a listing |
| `notes` | Yes | New notes content |

```bash
~/.claude/reminders-bridge set-notes "Work" "Review PR #42" "Updated: also check the migration script"
```

### complete

Mark a reminder as complete.

```bash
~/.claude/reminders-bridge complete <listName> <title>
```

| Argument | Required | Description |
|----------|----------|-------------|
| `listName` | Yes | Reminder list name |
| `title` | Yes | Reminder title (the open copy), or the `{id:…}` from a listing |

```bash
~/.claude/reminders-bridge complete "Work" "Review PR #42"
```

### delete

Delete a reminder. Dry-run by default — use `--force` to actually delete.

```bash
~/.claude/reminders-bridge delete <listName> <title> [--force]
```

| Argument | Required | Description |
|----------|----------|-------------|
| `listName` | Yes | Reminder list name |
| `title` | Yes | Reminder title, or the `{id:…}` from a listing |
| `--force` | No | Actually delete (without: dry-run preview) |

```bash
# Preview what would be deleted
~/.claude/reminders-bridge delete "Work" "Old task"

# Actually delete
~/.claude/reminders-bridge delete "Work" "Old task" --force
```

`delete` is the only command that will take a completed reminder, and only when
no open one carries the title; it then prints `(completed copy)`.

## Picking one of several reminders with the same title

A repeating reminder leaves a completed copy behind for every past occurrence, so
a title often matches more than one reminder. Every command that changes something
takes the **open** copy and ignores completed ones. If two *open* reminders share
the title, nothing is changed — the command exits 1 and lists the candidates:

```
'Pills' matches 2 reminders in 'Todos'. Repeat the command with one of these ids instead of the title:
  [ ] Pills (due: 12/22/26, 8:00 AM) {id:50C852FB-C826-4651-A214-90F58BDCF312}
  [ ] Pills (due: 12/22/26, 8:00 PM) {id:8061229A-F2FE-477A-B60D-D952316BA8F8}
```

Every listing prints that `{id:…}` token, and it can be passed wherever a title is
expected (`set-due`, `set-repeat`, `set-notes`, `rename`, `complete`, `delete`).
Quote it — the braces are shell syntax:

```bash
~/.claude/reminders-bridge complete "Todos" "{id:8061229A-F2FE-477A-B60D-D952316BA8F8}"
```

An id is taken at face value: it also selects a completed reminder, since naming
one by id is unambiguous.

## Output Format

Reminders are displayed as:

```
[x] Buy groceries! (due: 01.03.26, 09:00) [repeats: weekly] [Shopping] {id:69B27F53-98DC-4983-8075-269A1935958B}
     Notes: Organic milk and sourdough bread
```

- `[x]` = completed, `[ ]` = incomplete
- `!!` = high priority, `!` = medium priority
- Due date shown if set
- Recurrence shown if set
- List name in brackets
- Notes on next line if present

## Common Workflows

### Track a coding task

```bash
~/.claude/reminders-bridge add "4later" "Implement MCP server" "GitHub issue #15, feature/mcp-server branch"
~/.claude/reminders-bridge set-due "4later" "Implement MCP server" "2026-03-05 10:00"
```

### Check what's due and overdue

```bash
~/.claude/reminders-bridge today
~/.claude/reminders-bridge overdue
```

### Complete a task after finishing work

```bash
~/.claude/reminders-bridge complete "4later" "Implement MCP server"
```
