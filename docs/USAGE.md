# Usage and CLI reference

## Synopsis

```text
ntfy-send [topic|DEFAULT] [title] "message" [options]
ntfy-send [topic|DEFAULT] [title] - [options]
echo "message" | ntfy-send [topic|DEFAULT] [title] [options]
```

Positional arguments:

| Argument | Description |
|---|---|
| `topic` | Topic to publish to, or `DEFAULT` (case-insensitive) for `DEFAULT_TOPIC`. |
| `title` | Optional title. Only used when a topic (or `DEFAULT`) is the first argument. |
| `message` | Message body, or `-` to read the message from stdin. With no message argument and stdin not a TTY, the message is read from stdin. |

With one argument, the message goes to `DEFAULT_TOPIC`. With two
arguments, the first is the topic (or `DEFAULT`) and the second is the
message. With three arguments, the first is the topic, the second the
title and the third the message.

## Options

| Option | Description |
|---|---|
| `--topic=NAME` | Publish to topic `NAME`, overriding the positional topic. |
| `--prio=VALUE` | Priority `1`–`5`, or a name: `min` (1), `low` (2), `default` (3), `high` (4), `max` (5), `urgent` (5). |
| `--tags=LIST` | Comma-separated tags, e.g. `--tags=warning,disk`. |
| `--click=URL` | URL opened when the notification is clicked. Must be an `http(s)` URL. |
| `--delay=VALUE` | Delivery delay, e.g. `30s`, `5m`, `1h` (see the ntfy documentation for the full syntax). |
| `--markdown` | Render the message as Markdown. |
| `--attach=URL` | URL of an attachment. Must be an `http(s)` URL. |
| `--icon=URL` | URL of an icon. Must be an `http(s)` URL. |
| `--actions=VALUE` | ntfy actions, e.g. `--actions="view, Open, https://example.com"`. |
| `--dry-run` | Print the request (URL, headers, body) without sending it. The token is redacted. |
| `--version` | Print the version and exit. |
| `-h`, `--help` | Print the full help and exit. |

Unknown options and missing option values are errors (exit code 1).

## Examples

Simple message to the default topic:

```bash
ntfy-send "Backup finished"
```

Message to a specific topic with title, priority and tags:

```bash
ntfy-send alerts "Disk full" "Only 2 GB left on /" --prio=high --tags=warning,disk
```

Explicit default topic:

```bash
ntfy-send DEFAULT "Deploy done" "Version 1.2.3 is live" --tags=deploy
```

Custom topic via option (overrides the positional topic):

```bash
ntfy-send --topic=alerts --prio=5 --tags=urgent "Something broke"
```

Message from stdin:

```bash
echo "Server rebooted" | ntfy-send alerts "Reboot"
ntfy-send alerts "Log" - < /var/log/syslog
df -h | ntfy-send alerts "Disk usage"
```

Clickable notification with a delayed delivery and Markdown:

```bash
ntfy-send alerts "Deploy" "See the **release notes**." \
  --click=https://example.com/releases \
  --delay=5m --markdown
```

Check what would be sent, without sending anything:

```bash
ntfy-send --dry-run "Test message"
```

## Exit codes

| Code | Meaning |
|---|---|
| `0` | Notification sent (or `--dry-run` / `--help` / `--version` printed). |
| `1` | Usage or configuration error (message on stderr), or `curl` failed (HTTP error or network error, shown by `curl --show-error`). |

`curl` runs with `--fail`, `--connect-timeout 5` and `--max-time 15`,
so a hung server does not block a script (or a PAM hook) indefinitely.

## HTTP request

`ntfy-send` sends a `POST` to `$SERVER/$TOPIC` with the message as the
request body and these headers (only the ones that are set):

| Header | Source |
|---|---|
| `Authorization: Bearer <token>` | `TOKEN` |
| `X-Title` | Positional title |
| `X-Priority` | `--prio` (1–5) |
| `X-Tags` | `--tags` |
| `X-Click` | `--click` |
| `X-Delay` | `--delay` |
| `X-Markdown: yes` | `--markdown` |
| `X-Attach` | `--attach` |
| `X-Icon` | `--icon` |
| `X-Actions` | `--actions` |

## Scripting

In scripts, prefer explicit topics and `--dry-run` for testing:

```bash
# In a backup script:
ntfy-send backups "Backup done" "Backup of /home finished at $(date '+%F %T')" --tags=backup

# On failure:
ntfy-send backups "Backup FAILED" "See /var/log/backup.log" --prio=high --tags=backup,error
```
