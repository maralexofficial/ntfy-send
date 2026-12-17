# ntfy-send configuration: env file parsed as data, never sourced
# or executed; only SERVER, TOKEN and DEFAULT_TOPIC are recognised.
# Sourced by ntfy-send.sh (never executed directly); part of the
# installation: lib/ must stay next to ntfy-send.sh.

load_config() {
  local line key value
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
}
