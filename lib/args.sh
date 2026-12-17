# ntfy-send argument parsing: options, then positional topic/title/message.
# Sourced by ntfy-send.sh (never executed directly); part of the
# installation: lib/ must stay next to ntfy-send.sh.

# Sets the option globals (PRIORITY, TAGS, TITLE, CUSTOM_TOPIC,
# CLICK, DELAY, MARKDOWN, ATTACH, ICON, ACTIONS, DRY_RUN) and
# POSITIONAL. --version/--help are answered here again for the
# normal path (the entrypoint already scanned for them).
parse_options() {
  local raw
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
}

# Resolve POSITIONAL into TOPIC/TITLE/MESSAGE (stdin message
# included). Needs DEFAULT_TOPIC from load_config.
resolve_positional() {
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
}
