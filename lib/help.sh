# ntfy-send help text.
# Sourced by ntfy-send.sh (never executed directly); part of the
# installation: lib/ must stay next to ntfy-send.sh.

print_usage() {
  cat <<EOF
Usage: $(basename "$0") [topic|DEFAULT] [title] "message" [options]
       $(basename "$0") [topic|DEFAULT] [title] - [options]
       echo "message" | $(basename "$0") [topic|DEFAULT] [title] [options]

Send a notification to the configured ntfy server.

Positional arguments:
  topic            Topic to publish to, or DEFAULT for DEFAULT_TOPIC.
  title            Optional title (only with a topic / DEFAULT as first arg).
  message          Message body, or "-" to read the message from stdin.
                   With no message argument and stdin not a TTY, the
                   message is read from stdin.

Options:
  --topic=NAME     Publish to topic NAME (overrides the positional topic).
  --prio=VALUE     Priority 1-5, or a name: min, low, default, high, max, urgent.
  --tags=LIST      Comma-separated tags, e.g. --tags=warning,server.
  --click=URL      URL opened when the notification is clicked.
  --delay=VALUE    Delivery delay, e.g. 30s, 5m, 1h (see ntfy docs).
  --markdown       Render the message as Markdown.
  --attach=URL     URL of an attachment.
  --icon=URL       URL of an icon.
  --actions=VALUE  ntfy actions, e.g. "view, Open, https://example.com".
  --dry-run        Print the request (URL, headers, body) without sending.
                   The token is redacted in dry-run output.
  -v, --version    Print the version and exit.
  -h, --help       Print this help and exit.

Configuration (env file, default /etc/ntfy-send/.env):
  SERVER           ntfy server URL, e.g. https://ntfy.example.net
  TOKEN            ntfy access token (Bearer authentication)
  DEFAULT_TOPIC    Default topic used when no topic is given

Environment:
  NTFY_ENV_FILE    Path to the env file (overrides the default).

Examples:
  $(basename "$0") "Backup finished"
  $(basename "$0") alerts "Disk full" "Only 2 GB left on /" --prio=high --tags=warning,disk
  $(basename "$0") DEFAULT "Deploy done" "Version 1.2.3 is live" --tags=deploy
  echo "Server rebooted" | $(basename "$0") alerts "Reboot"
  $(basename "$0") --topic=alerts --prio=5 --tags=urgent "Something broke"
  $(basename "$0") --dry-run "Test message"
EOF
}
