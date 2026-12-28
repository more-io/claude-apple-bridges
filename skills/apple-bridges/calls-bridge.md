# calls-bridge

Read the macOS call history — the phone and FaceTime calls your iPhone syncs to the Mac.

**Binary:** `~/.claude/calls-bridge`

**Read-only.** The database is opened read-only and there is no command that deletes or changes a call. In Claude Desktop this bridge is exposed as `calls_read` only; there is no `calls_write` tool.

## Permissions

| Needs | Why | If missing |
|-------|-----|------------|
| **Full Disk Access** for the terminal | the history lives in a protected directory | the bridge says so and exits 1 |
| **Contacts** | to put names to numbers | every call is still listed, with numbers instead of names |

Full Disk Access is not prompted for. Grant it in **System Settings → Privacy & Security → Full Disk Access**, then restart the terminal.

## Commands

### recent

Most recent calls, newest first.

```bash
~/.claude/calls-bridge recent [count]
```

| Argument | Required | Description |
|----------|----------|-------------|
| `count` | No | How many calls, default 20, must be ≥ 1 |

### missed

Missed incoming calls of the last N days.

```bash
~/.claude/calls-bridge missed [days]
```

| Argument | Required | Description |
|----------|----------|-------------|
| `days` | No | How far back, default 7, must be ≥ 1 |

### today

Every call since midnight.

```bash
~/.claude/calls-bridge today
```

### search

Calls matching a number fragment, a contact name or an address substring.

```bash
~/.claude/calls-bridge search <name|number> [count]
```

| Argument | Required | Description |
|----------|----------|-------------|
| `name\|number` | Yes | Matched against the number (on digits), the resolved contact name, and the raw address |
| `count` | No | Cap on results, default 50 |

```bash
~/.claude/calls-bridge search "0151 1234567"
~/.claude/calls-bridge search "Roe"
```

### from

Calls with one contact, across **every** number and email that contact has — use this rather than `search` when someone calls from the mobile one day and the landline the next.

```bash
~/.claude/calls-bridge from <name> [count]
```

| Argument | Required | Description |
|----------|----------|-------------|
| `name` | Yes | Resolved through Contacts first; exits 1 when no contact matches |
| `count` | No | Cap on results, default 50 |

## Output Format

```
2026-12-28 10:16  in       18:31  Jane Roe               +4915112345678  [Phone]
2026-12-24 21:07  in       12:31  John Doe               +4915187654321  [FaceTime Video]
2026-12-23 16:51  missed       —  —                      +441278551398   [Phone]
```

Columns: timestamp, direction, duration, name, number, service.

| Direction | Meaning |
|-----------|---------|
| `out` | placed from this account |
| `in` | incoming and answered |
| `missed` | incoming and not answered |

An outgoing call is never `missed`: the underlying flag records whether *you* picked up, so it only means anything for incoming calls. A call that never connected shows `—` instead of a duration.

| Service | Meaning |
|---------|---------|
| `Phone` | ordinary telephony |
| `FaceTime Video` / `FaceTime Audio` | FaceTime |
| `FaceTime` | a FaceTime call type this bridge does not recognise |

## Notes

- **Names come from Contacts, not from the history.** The history itself almost never stores a name, so numbers are matched against Contacts on the last 9 digits. A number with no contact shows as `—`.
- **What appears here depends on iCloud/Continuity.** iPhone calls reach the Mac through that sync; the bridge reads the store, it does not sync it.
- **Source:** `~/Library/Application Support/CallHistoryDB/CallHistory.storedata`, the same store the Phone and FaceTime apps use.
