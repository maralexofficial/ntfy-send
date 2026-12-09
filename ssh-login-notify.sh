#!/bin/bash
#
# ssh-login-notify - send an ntfy notification on SSH login/logout.
#
# Intended as a PAM hook, e.g. in /etc/pam.d/sshd:
#   session optional pam_exec.so /usr/local/bin/ssh-login-notify
#
# PAM provides PAM_TYPE (open_session / close_session), PAM_USER,
# PAM_RHOST, PAM_SERVICE and PAM_TTY. This script never blocks a login:
# it always exits 0, and the notification itself runs in the background.
# Failures are reported via syslog (logger -t ssh-login-notify) instead
# of being silently lost.
#
# Extra behaviour (all best-effort, never login-blocking):
#   - Session duration: on login the epoch is recorded in a state file
#     under NTFY_STATE_DIR (default /run/ntfy-send, fallback
#     /tmp/ntfy-send); on logout the duration is computed and included
#     in the message. A missing state file simply omits the duration.
#   - Root logins are urgent (priority 5) and flagged as ROOT.
#   - First login from an unknown remote host sends a priority-4
#     "new IP" warning and records the host in the known-IPs file
#     (default /var/lib/ntfy-send/known-ips). Disable with
#     NTFY_NEW_IP_WARNING=false.
#
# Environment:
#   NTFY_SEND_BIN        Path to ntfy-send (default
#                        /usr/local/bin/ntfy-send, legacy fallback
#                        /usr/bin/ntfy-send).
#   NTFY_STATE_DIR       State directory for login epochs
#                        (default /run/ntfy-send).
#   NTFY_KNOWN_IPS_FILE  Known-IPs file (default
#                        /var/lib/ntfy-send/known-ips).
#   NTFY_NEW_IP_WARNING  "false" disables the new-IP warning
#                        (default: enabled).

# --- Path to ntfy-send -------------------------------------------------------
# Explicit override wins; otherwise prefer the canonical install path
# and fall back to the legacy /usr/bin location from older installs.
if [[ -n "${NTFY_SEND_BIN:-}" ]]; then
  :
elif [[ -x /usr/local/bin/ntfy-send ]]; then
  NTFY_SEND_BIN="/usr/local/bin/ntfy-send"
else
  NTFY_SEND_BIN="/usr/bin/ntfy-send"
fi

HOST="$(hostname -s)"
DATE="$(date '+%F %T')"
USER_NAME="${PAM_USER:-unknown}"
REMOTE_HOST="${PAM_RHOST:-local}"
SERVICE="${PAM_SERVICE:-ssh}"
TTY="${PAM_TTY:-}"

# --- Helpers -----------------------------------------------------------------
# sanitize_key: keep only safe characters for use in a file name.
sanitize_key() {
  printf '%s' "$1" | tr -c 'A-Za-z0-9_.-' '_' | cut -c1-64
}

# format_duration SECONDS: human-readable, e.g. 45s, 13m 5s, 2h 13m, 1d 2h.
format_duration() {
  local total="$1" d h m s
  d=$(( total / 86400 ))
  h=$(( (total % 86400) / 3600 ))
  m=$(( (total % 3600) / 60 ))
  s=$(( total % 60 ))
  if [[ "$d" -gt 0 ]]; then
    printf '%dd %dh' "$d" "$h"
  elif [[ "$h" -gt 0 ]]; then
    printf '%dh %dm' "$h" "$m"
  elif [[ "$m" -gt 0 ]]; then
    printf '%dm %ds' "$m" "$s"
  else
    printf '%ds' "$s"
  fi
}

# state_dir: resolve the state directory, creating it when possible.
# Falls back to /tmp/ntfy-send when the preferred directory is not
# writable (e.g. /run on a system where this script runs unprivileged).
# Never fails: every caller must tolerate an empty result.
state_dir() {
  local dir="${NTFY_STATE_DIR:-/run/ntfy-send}"
  if mkdir -p "$dir" 2>/dev/null && [[ -w "$dir" ]]; then
    printf '%s' "$dir"
    return 0
  fi
  dir="/tmp/ntfy-send"
  if mkdir -p "$dir" 2>/dev/null && [[ -w "$dir" ]]; then
    printf '%s' "$dir"
    return 0
  fi
  return 1
}

# state_key_base: stable key for one login session (user + tty + host).
# PAM_TTY is often empty under sshd, so it falls back to "ssh".
state_key_base() {
  local tty="${TTY:-ssh}"
  printf '%s_%s_%s' \
    "$(sanitize_key "$USER_NAME")" \
    "$(sanitize_key "$tty")" \
    "$(sanitize_key "$REMOTE_HOST")"
}

# record_login_epoch: store the login epoch (now) for the session.
# Two files are written: one keyed with the parent PID (the sshd
# session process usually stays the same parent for open and close),
# one without it (fallback when the parent differs). Concurrent
# sessions with the same user/tty/host overwrite each other; the last
# login wins. All failures are silent by design.
record_login_epoch() {
  local dir="" base="" now=""
  dir="$(state_dir)" || return 0
  base="$(state_key_base)"
  now="$(date +%s 2>/dev/null)" || return 0
  printf '%s' "$now" > "$dir/${base}.state" 2>/dev/null || true
  # The PPID-keyed file uses the parent PID (the sshd session process
  # usually stays the same parent for open and close).
  printf '%s' "$now" > "$dir/${base}_${PPID}.state" 2>/dev/null || true
}

# read_login_epoch: print the recorded login epoch, or nothing.
# Prefers the PPID-keyed file, falls back to the base file. Deletes
# both files after reading so stale state cannot leak into a later
# session. Never fails.
read_login_epoch() {
  local dir="" base="" epoch=""
  dir="$(state_dir)" || return 0
  base="$(state_key_base)"
  if [[ -f "$dir/${base}_${PPID}.state" ]]; then
    epoch="$(cat "$dir/${base}_${PPID}.state" 2>/dev/null)"
  elif [[ -f "$dir/${base}.state" ]]; then
    epoch="$(cat "$dir/${base}.state" 2>/dev/null)"
  fi
  rm -f "$dir/${base}_${PPID}.state" "$dir/${base}.state" 2>/dev/null || true
  if [[ "$epoch" =~ ^[0-9]+$ ]]; then
    printf '%s' "$epoch"
  fi
  return 0
}

# is_new_ip: exit 0 when REMOTE_HOST is a remote host not yet recorded.
# Returns 1 for local/empty hosts, for a disabled warning, or when the
# known-IPs file cannot be used. Records a new host in the file.
is_new_ip() {
  local file="${NTFY_KNOWN_IPS_FILE:-/var/lib/ntfy-send/known-ips}"
  local warning="${NTFY_NEW_IP_WARNING:-true}"
  local lower=""
  lower="$(printf '%s' "$warning" | tr '[:upper:]' '[:lower:]')"
  case "$lower" in
    false|0|no) return 1 ;;
  esac
  [[ -n "$REMOTE_HOST" && "$REMOTE_HOST" != "local" ]] || return 1
  # The remote host must be a plain value (no newlines, no glob chars
  # that could surprise grep); anything else is treated as known.
  [[ "$REMOTE_HOST" != *$'\n'* && "$REMOTE_HOST" != *$'\r'* ]] || return 1
  if ! mkdir -p "$(dirname "$file")" 2>/dev/null; then
    return 1
  fi
  if [[ ! -f "$file" ]]; then
    : > "$file" 2>/dev/null || return 1
    chmod 0600 "$file" 2>/dev/null || true
  fi
  if grep -Fxq -- "$REMOTE_HOST" "$file" 2>/dev/null; then
    return 1
  fi
  printf '%s\n' "$REMOTE_HOST" >> "$file" 2>/dev/null || return 1
  return 0
}

# --- Build the notification --------------------------------------------------
IS_ROOT=0
[[ "$USER_NAME" == "root" ]] && IS_ROOT=1

# Extra message context, only when present.
EXTRA=""
if [[ -n "$TTY" ]]; then
  EXTRA=" (tty: $TTY)"
fi

case "$PAM_TYPE" in
  open_session)
    # Record the login epoch first (synchronous, cheap, local only).
    record_login_epoch
    TITLE="$HOST | ssh | login"
    MESSAGE="$USER_NAME logged in at $DATE (remote host: $REMOTE_HOST, service: $SERVICE$EXTRA)."
    TAGS="login,ssh"
    PRIO="3"
    if [[ "$IS_ROOT" -eq 1 ]]; then
      TITLE="$TITLE (ROOT)"
      MESSAGE="ROOT login: $MESSAGE"
      TAGS="login,ssh,root"
      PRIO="5"
    fi
    if is_new_ip; then
      TITLE="$TITLE (new IP)"
      MESSAGE="$MESSAGE First login from this host."
      TAGS="$TAGS,new-ip"
      # A root login stays urgent (5); a new IP alone raises to 4.
      if [[ "$PRIO" == "3" ]]; then
        PRIO="4"
      fi
    fi
    ;;
  close_session)
    TITLE="$HOST | ssh | logout"
    MESSAGE="$USER_NAME logged out at $DATE (remote host: $REMOTE_HOST, service: $SERVICE$EXTRA)."
    TAGS="logout,ssh"
    PRIO="2"
    if [[ "$IS_ROOT" -eq 1 ]]; then
      TITLE="$TITLE (ROOT)"
      MESSAGE="ROOT logout: $MESSAGE"
      TAGS="logout,ssh,root"
    fi
    # Session duration, when a login was recorded for this session.
    LOGIN_EPOCH="$(read_login_epoch)"
    if [[ -n "$LOGIN_EPOCH" ]]; then
      NOW="$(date +%s 2>/dev/null)"
      if [[ "$NOW" =~ ^[0-9]+$ && "$NOW" -ge "$LOGIN_EPOCH" ]]; then
        DURATION="$(format_duration "$(( NOW - LOGIN_EPOCH ))")"
        MESSAGE="$MESSAGE Session lasted $DURATION."
      fi
    fi
    ;;
  *)
    # Unknown PAM type (e.g. "auth" if someone adds an auth hook, or
    # called outside PAM): do nothing, never fail. Failed logins are
    # deliberately NOT reported from here — see docs/SSH.md.
    exit 0
    ;;
esac

if [[ -z "$MESSAGE" ]]; then
  exit 0
fi

if [[ ! -x "$NTFY_SEND_BIN" ]]; then
  logger -t ssh-login-notify "ntfy-send not executable: $NTFY_SEND_BIN"
  exit 0
fi

# Run in the background so PAM (and the login) is never blocked.
# A failed delivery is logged via syslog.
(
  if ! "$NTFY_SEND_BIN" DEFAULT "$TITLE" "$MESSAGE" --prio="$PRIO" --tags="$TAGS"; then
    logger -t ssh-login-notify "ntfy-send failed for user $USER_NAME ($PAM_TYPE)"
  fi
) &

exit 0
