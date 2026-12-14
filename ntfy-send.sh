#!/bin/bash
#
# ntfy-send - send a notification to an ntfy server from the shell.
#
# Configuration is read from an env file (default /etc/ntfy-send/.env,
# override with NTFY_ENV_FILE). The file is parsed as data, never sourced
# or executed: only SERVER, TOKEN and DEFAULT_TOPIC are recognised.
#
# See README.md and docs/CONFIGURATION.md for details.

# Resolve the version: a VERSION file next to this script wins, otherwise "dev".
# Symlinks are resolved first: the installed /usr/local/bin/ntfy-send is a
# symlink to /opt/ntfy-send/ntfy-send.sh, and the VERSION file lives next
# to the real script, not next to the symlink.
SCRIPT_PATH="${BASH_SOURCE[0]:-}"
if command -v readlink >/dev/null 2>&1; then
  RESOLVED="$(readlink -f "$SCRIPT_PATH" 2>/dev/null || true)"
  [[ -n "$RESOLVED" ]] && SCRIPT_PATH="$RESOLVED"
fi
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" >/dev/null 2>&1 && pwd)"
if [[ -f "$SCRIPT_DIR/VERSION" ]]; then
  VERSION="$(tr -d '[:space:]' < "$SCRIPT_DIR/VERSION" 2>/dev/null)"
  [[ -z "$VERSION" ]] && VERSION="dev"
else
  VERSION="dev"
fi

ENV_FILE="${NTFY_ENV_FILE:-/etc/ntfy-send/.env}"

SERVER=""
TOKEN=""
DEFAULT_TOPIC=""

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

error_exit() {
  echo "Error: $1" >&2
  exit 1
}

# Reject CR/LF in header values: they would allow header injection
# into the HTTP request.
reject_control_chars() {
  local name="$1" value="$2"
  if [[ "$value" == *$'\r'* || "$value" == *$'\n'* ]]; then
    error_exit "$name must not contain CR or LF characters."
  fi
}

# Validate a topic name: 1-64 chars, letters, digits, _ and - only.
validate_topic() {
  local name="$1" value="$2"
  if ! [[ "$value" =~ ^[A-Za-z0-9_-]{1,64}$ ]]; then
    error_exit "$name must be 1-64 characters (letters, digits, _ and -)."
  fi
}

# Map a priority value (1-5 or a name) to a number 1-5.
# Prints the number, or an error to stderr and returns 1.
# NOTE: this must not call error_exit (exit): it is used inside a
# command substitution, where exit would only end the subshell.
map_priority() {
  local raw="$1" lower=""
  lower="$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]')"
  case "$lower" in
    1|min)      echo 1 ;;
    2|low)      echo 2 ;;
    3|default)  echo 3 ;;
    4|high)     echo 4 ;;
    5|max|urgent) echo 5 ;;
    *)
      echo "Error: --prio must be 1-5 or one of min, low, default, high, max, urgent." >&2
      return 1
      ;;
  esac
}

# Validate an http(s) URL.
validate_url() {
  local name="$1" value="$2"
  if ! [[ "$value" =~ ^https?://[^[:space:]/]+(/.*)?$ ]]; then
    error_exit "$name must be an http(s) URL."
  fi
}

# --version and --help need no configuration: answer them before the
# env file is loaded, so they work on a fresh system without a .env.
# (The option parser below handles them again for the normal path.)
# Scanning stops at "--": after it, everything is a positional message.
for arg in "$@"; do
  case "$arg" in
    --) break ;;
    -v|--version)
      echo "ntfy-send $VERSION"
      exit 0
      ;;
    -h|--help)
      print_usage
      exit 0
      ;;
  esac
done

# --- Load configuration (parsed as data, never sourced) -------------------
if [[ ! -f "$ENV_FILE" ]]; then
  error_exit "Env file not found: $ENV_FILE"
fi
if [[ ! -r "$ENV_FILE" ]]; then
  error_exit "Cannot read env file $ENV_FILE (permission denied). The system configuration is readable by root only; run with sudo, or set NTFY_ENV_FILE to your own env file."
fi

# Warn (do not fail) when the env file is readable by others: it holds a token.
if [[ -n "$(find "$ENV_FILE" -perm /077 2>/dev/null)" ]]; then
  echo "Warning: env file $ENV_FILE is readable by group/others; use chmod 0600." >&2
fi

while IFS= read -r line || [[ -n "$line" ]]; do
  # Strip a trailing carriage return (CRLF files).
  line="${line%$'\r'}"
  # Trim leading whitespace.
  line="${line#"${line%%[![:space:]]*}"}"
  # Skip empty lines and full-line comments.
  [[ -z "$line" ]] && continue
  [[ "$line" == \#* ]] && continue
  # Allow an optional "export " prefix.
  if [[ "$line" == export[[:space:]]* ]]; then
    line="${line#export}"
    line="${line#"${line%%[![:space:]]*}"}"
  fi
  # Every remaining line must be KEY=VALUE.
  if [[ "$line" != *=* ]]; then
    error_exit "Invalid line in env file $ENV_FILE: $line"
  fi
  key="${line%%=*}"
  value="${line#*=}"
  # Trim whitespace around the key.
  key="${key%"${key##*[![:space:]]}"}"
  key="${key#"${key%%[![:space:]]*}"}"
  if ! [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
    error_exit "Invalid key in env file $ENV_FILE: $key"
  fi
  # Trim surrounding whitespace of the value.
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  # Unquoted values end at an inline comment (" # ..."); quoted values
  # are taken literally, so strip a comment only when unquoted.
  if [[ "$value" != \"* && "$value" != \'* ]]; then
    value="${value%%[[:space:]]#*}"
    value="${value%"${value##*[![:space:]]}"}"
  fi
  # Strip matching surrounding quotes.
  if [[ ${#value} -ge 2 && "$value" == \"*\" && "$value" == *\" ]]; then
    value="${value:1:${#value}-2}"
  elif [[ ${#value} -ge 2 && "$value" == \'*\' && "$value" == *\' ]]; then
    value="${value:1:${#value}-2}"
  fi
  # Only the allowlisted keys are used; everything else is ignored.
  case "$key" in
    SERVER)        SERVER="$value" ;;
    TOKEN)         TOKEN="$value" ;;
    DEFAULT_TOPIC) DEFAULT_TOPIC="$value" ;;
    *) ;;
  esac
done < "$ENV_FILE"

# --- Parse options ---------------------------------------------------------
PRIORITY=""
TAGS=""
TITLE=""
CUSTOM_TOPIC=""
CLICK=""
DELAY=""
MARKDOWN=""
ATTACH=""
ICON=""
ACTIONS=""
DRY_RUN=""

POSITIONAL=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --prio=*)
      raw="${1#--prio=}"
      [[ -z "$raw" ]] && error_exit "--prio requires a non-empty value."
      reject_control_chars "--prio" "$raw"
      if ! PRIORITY="$(map_priority "$raw")"; then
        exit 1
      fi
      shift
      ;;
    --prio)
      error_exit "--prio requires a value. Use --prio=1-5."
      ;;
    --tags=*)
      TAGS="${1#--tags=}"
      [[ -z "$TAGS" ]] && error_exit "--tags requires a non-empty value."
      reject_control_chars "--tags" "$TAGS"
      shift
      ;;
    --tags)
      error_exit "--tags requires a value. Use --tags=a,b."
      ;;
    --topic=*)
      CUSTOM_TOPIC="${1#--topic=}"
      [[ -z "$CUSTOM_TOPIC" ]] && error_exit "--topic requires a non-empty topic name."
      reject_control_chars "--topic" "$CUSTOM_TOPIC"
      validate_topic "--topic" "$CUSTOM_TOPIC"
      shift
      ;;
    --topic)
      error_exit "--topic requires a value. Use --topic=NAME."
      ;;
    --click=*)
      CLICK="${1#--click=}"
      [[ -z "$CLICK" ]] && error_exit "--click requires a non-empty URL."
      reject_control_chars "--click" "$CLICK"
      validate_url "--click" "$CLICK"
      shift
      ;;
    --click)
      error_exit "--click requires a value. Use --click=https://example.com/."
      ;;
    --delay=*)
      DELAY="${1#--delay=}"
      [[ -z "$DELAY" ]] && error_exit "--delay requires a non-empty value."
      reject_control_chars "--delay" "$DELAY"
      shift
      ;;
    --delay)
      error_exit "--delay requires a value. Use --delay=30s."
      ;;
    --markdown)
      MARKDOWN="yes"
      shift
      ;;
    --attach=*)
      ATTACH="${1#--attach=}"
      [[ -z "$ATTACH" ]] && error_exit "--attach requires a non-empty URL."
      reject_control_chars "--attach" "$ATTACH"
      validate_url "--attach" "$ATTACH"
      shift
      ;;
    --attach)
      error_exit "--attach requires a value. Use --attach=https://example.com/file.pdf."
      ;;
    --icon=*)
      ICON="${1#--icon=}"
      [[ -z "$ICON" ]] && error_exit "--icon requires a non-empty URL."
      reject_control_chars "--icon" "$ICON"
      validate_url "--icon" "$ICON"
      shift
      ;;
    --icon)
      error_exit "--icon requires a value. Use --icon=https://example.com/icon.png."
      ;;
    --actions=*)
      ACTIONS="${1#--actions=}"
      [[ -z "$ACTIONS" ]] && error_exit "--actions requires a non-empty value."
      reject_control_chars "--actions" "$ACTIONS"
      shift
      ;;
    --actions)
      error_exit "--actions requires a value."
      ;;
    --dry-run)
      DRY_RUN="1"
      shift
      ;;
    -v|--version)
      echo "ntfy-send $VERSION"
      exit 0
      ;;
    -h|--help)
      print_usage
      exit 0
      ;;
    --)
      shift
      while [[ $# -gt 0 ]]; do
        POSITIONAL+=("$1")
        shift
      done
      ;;
    -)
      # A lone "-" is not an option: it is the stdin marker for the
      # message (see the positional handling below).
      POSITIONAL+=("$1")
      shift
      ;;
    -*)
      error_exit "Unknown option: $1 (see --help)."
      ;;
    *)
      POSITIONAL+=("$1")
      shift
      ;;
  esac
done

set -- "${POSITIONAL[@]}"

# Message from stdin: explicit "-" as the message, or no message argument
# at all while stdin is not a TTY (piped input).
READ_STDIN=""
if [[ $# -eq 0 ]]; then
  if [[ ! -t 0 ]]; then
    READ_STDIN="1"
  else
    error_exit "You need at least a message."
  fi
fi

TOPIC=""
MESSAGE=""

case "$#" in
  0)
    TOPIC="$DEFAULT_TOPIC"
    ;;
  1)
    TOPIC="$DEFAULT_TOPIC"
    if [[ "$1" == "-" ]]; then
      READ_STDIN="1"
    else
      MESSAGE="$1"
    fi
    ;;
  2)
    if [[ "${1^^}" == "DEFAULT" ]]; then
      TOPIC="$DEFAULT_TOPIC"
      MESSAGE="$2"
    else
      TOPIC="$1"
      MESSAGE="$2"
    fi
    if [[ "$MESSAGE" == "-" ]]; then
      READ_STDIN="1"
      MESSAGE=""
    fi
    ;;
  3)
    if [[ "${1^^}" == "DEFAULT" ]]; then
      TOPIC="$DEFAULT_TOPIC"
      TITLE="$2"
      MESSAGE="$3"
    else
      TOPIC="$1"
      TITLE="$2"
      MESSAGE="$3"
    fi
    if [[ "$MESSAGE" == "-" ]]; then
      READ_STDIN="1"
      MESSAGE=""
    fi
    ;;
  *)
    error_exit "Too many arguments."
    ;;
esac

if [[ -n "$READ_STDIN" ]]; then
  MESSAGE="$(cat)"
fi

if [[ -z "$MESSAGE" ]]; then
  error_exit "You need at least a message."
fi

if [[ -n "$CUSTOM_TOPIC" ]]; then
  TOPIC="$CUSTOM_TOPIC"
fi

if [[ -z "$TOPIC" ]]; then
  error_exit "No topic configured. Set DEFAULT_TOPIC or provide --topic=NAME."
fi
validate_topic "Topic" "$TOPIC"

if [[ -z "$SERVER" ]]; then
  error_exit "SERVER is not configured."
fi
reject_control_chars "SERVER" "$SERVER"
validate_url "SERVER" "$SERVER"
# Avoid a double slash when SERVER already ends with "/".
SERVER="${SERVER%/}"

if [[ -z "$TOKEN" ]]; then
  error_exit "TOKEN is not configured."
fi
reject_control_chars "TOKEN" "$TOKEN"

reject_control_chars "Title" "$TITLE"

URL="$SERVER/$TOPIC"

CURL_HEADERS=()

if [[ -n "$TITLE" ]]; then
  CURL_HEADERS+=(-H "X-Title: $TITLE")
fi
if [[ -n "$PRIORITY" ]]; then
  CURL_HEADERS+=(-H "X-Priority: $PRIORITY")
fi
if [[ -n "$TAGS" ]]; then
  CURL_HEADERS+=(-H "X-Tags: $TAGS")
fi
if [[ -n "$CLICK" ]]; then
  CURL_HEADERS+=(-H "X-Click: $CLICK")
fi
if [[ -n "$DELAY" ]]; then
  CURL_HEADERS+=(-H "X-Delay: $DELAY")
fi
if [[ -n "$MARKDOWN" ]]; then
  CURL_HEADERS+=(-H "X-Markdown: yes")
fi
if [[ -n "$ATTACH" ]]; then
  CURL_HEADERS+=(-H "X-Attach: $ATTACH")
fi
if [[ -n "$ICON" ]]; then
  CURL_HEADERS+=(-H "X-Icon: $ICON")
fi
if [[ -n "$ACTIONS" ]]; then
  CURL_HEADERS+=(-H "X-Actions: $ACTIONS")
fi

if [[ -n "$DRY_RUN" ]]; then
  echo "POST $URL"
  echo "Authorization: Bearer [REDACTED]"
  # Print headers without ever printing the token.
  for (( i=0; i<${#CURL_HEADERS[@]}; i+=2 )); do
    echo "${CURL_HEADERS[i+1]}"
  done
  echo
  printf '%s\n' "$MESSAGE"
  exit 0
fi

printf '%s' "$MESSAGE" | curl --fail --silent --show-error \
  --connect-timeout 5 --max-time 15 \
  "${CURL_HEADERS[@]}" \
  -H "Authorization: Bearer $TOKEN" \
  --data-binary @- \
  "$URL"

exit $?
