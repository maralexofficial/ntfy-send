# Configuration

`ntfy-send` reads its configuration from an env file.

| Setting | Default | Description |
|---|---|---|
| Env file path | `/etc/ntfy-send/.env` | Override with the `NTFY_ENV_FILE` environment variable. |
| `SERVER` | — (required) | ntfy server URL, e.g. `https://ntfy.example.net`. Must be an `http(s)` URL; a trailing slash is ignored. |
| `TOKEN` | — (required) | ntfy access token, sent as `Authorization: Bearer <token>`. |
| `DEFAULT_TOPIC` | — (required when no topic is given) | Default topic. 1–64 characters: letters, digits, `_` and `-`. |

Example:

```dotenv
TOKEN=tk_replace_with_your_token
SERVER=https://ntfy.example.net
DEFAULT_TOPIC=alerts
```

Copy `.env.example` to the env file location and edit it:

```bash
sudo mkdir -p /etc/ntfy-send
sudo cp .env.example /etc/ntfy-send/.env
sudo nano /etc/ntfy-send/.env
sudo chmod 0600 /etc/ntfy-send/.env
sudo chown root:root /etc/ntfy-send/.env
```

## Parsing rules

The env file is parsed as data, never sourced or executed. This matters:
a malicious or accidental line such as `TOKEN=x; rm -rf /` cannot run
code, because the file is never passed to the shell.

- Only `SERVER`, `TOKEN` and `DEFAULT_TOPIC` are recognised.
  Unknown keys are ignored.
- Empty lines and full-line comments (`# ...`) are skipped.
- An optional `export ` prefix is allowed: `export TOKEN=...`.
- Values may be unquoted, single-quoted or double-quoted.
- Unquoted values end at an inline comment: `SERVER=https://x # comment`.
- A malformed line (no `=` or an invalid key) is an error and aborts
  before anything is sent.

## Validation

After loading, `ntfy-send` validates the configuration and exits with a
clear error (exit code 1, message on stderr) when:

- the env file does not exist,
- `SERVER` is missing or not an `http(s)` URL,
- `TOKEN` is missing or empty,
- `DEFAULT_TOPIC` is set but not a valid topic name, or no topic is
  available at all (neither `DEFAULT_TOPIC` nor a topic argument).

## Permissions

The env file contains a token. Keep it private:

```bash
chmod 0600 /etc/ntfy-send/.env
```

`ntfy-send` prints a warning to stderr when the env file is readable
by group or others, but still sends the notification.

## ssh-login-notify

`ssh-login-notify.sh` has no env file of its own. It calls `ntfy-send`,
which loads the same configuration. The path to `ntfy-send` can be
overridden with `NTFY_SEND_BIN` (default `/usr/local/bin/ntfy-send`,
legacy fallback `/usr/bin/ntfy-send`).
See [SSH login notifications](SSH.md).
