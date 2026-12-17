# ntfy-send validation helpers (error exit, CR/LF, topic, priority, URL).
# Sourced by ntfy-send.sh (never executed directly); part of the
# installation: lib/ must stay next to ntfy-send.sh.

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
