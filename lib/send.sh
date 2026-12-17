# ntfy-send delivery: final validation, headers, --dry-run, curl.
# Sourced by ntfy-send.sh (never executed directly); part of the
# installation: lib/ must stay next to ntfy-send.sh.

# Validates TOPIC/SERVER/TOKEN/TITLE, then prints the redacted
# request (--dry-run) or sends it and exits with curl's status.
send_notification() {
  local i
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
}
