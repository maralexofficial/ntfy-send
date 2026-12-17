# Security

## Threat model

`ntfy-send` runs on a trusted host, reads a token from a local file and
sends it to a configured ntfy server. The main risks are:

1. A malicious env file executing code (fixed by data-only parsing).
2. Header injection via crafted arguments (fixed by CR/LF rejection).
3. Token disclosure via logs, process listings or version control.
4. A wrong or attacker-controlled server URL sending the token elsewhere.

## Env file: parsed as data, never executed

Earlier versions did `source "$ENV_FILE"`, which executes the file as
shell code — any line in it could run arbitrary commands with the
privileges of the caller (often root, via PAM).

The env file is now parsed line by line as data:

- Only `SERVER`, `TOKEN` and `DEFAULT_TOPIC` are recognised.
- Unknown keys are ignored; a malformed line is an error.
- Quoted values are unquoted, never evaluated.

Never reintroduce `source` / `eval` for the env file.

## Token handling

- The token lives only in the env file (`/etc/ntfy-send/.env` by
  default). Keep that file at `0600` and owned by root.
- Never commit a real `.env` file: `.gitignore` ignores `.env`.
  `.env.example` contains placeholders only.
- `--dry-run` never prints the token; it shows
  `Authorization: Bearer [REDACTED]`.
- Errors never print the token.
- The token is passed to `curl` as an `Authorization` header argument.

### Known limitation: token visible in `ps`

`curl` receives the token as a command-line argument
(`-H "Authorization: Bearer <token>"`). On a multi-user host, another
local user can briefly see the token in the process list (`ps`) while
the request runs. This is a property of passing secrets as process
arguments, not a bug in this script alone.

Mitigations in place: the request is short-lived (timeouts of 5s / 15s),
the token is never written to a log, and the env file is `0600`.

If this matters for a host, the robust fix is a token with the smallest
possible ntfy scope (one topic, publish-only) and, in a later version,
passing the header via a file or environment instead of the argument
list. That change is deliberately not part of Phase 1 or Phase 2.

## Input validation

All values that end up in HTTP headers are validated:

- Topics must match `^[A-Za-z0-9_-]{1,64}$`.
- `SERVER`, `--click`, `--attach` and `--icon` must be `http(s)` URLs.
- `--prio` must be `1`–`5` or a known name (`min`, `low`, `default`,
  `high`, `max`, `urgent`).
- Title, tags, topic, priority, click, delay, attach, icon, actions,
  server and token are rejected when they contain CR (`\r`) or LF
  (`\n`), which would allow HTTP header injection.

The message body is sent as `--data-binary` and is not a header, so it
may contain any text, including newlines.

## Permissions

| Path | Recommended owner / mode |
|---|---|
| `/opt/ntfy-send/*.sh` | `root:root`, `0755` |
| `/opt/ntfy-send/lib/*.sh` | `root:root`, `0644` (sourced by `ntfy-send.sh`, never executed directly; writable only by root, like the entrypoint) |
| `/usr/local/bin/ntfy-send`, `/usr/local/bin/ssh-login-notify` | symlinks to `/opt/ntfy-send/` |
| `/etc/ntfy-send/.env` | `root:root`, `0600` |
| `/etc/ntfy-send/` | `root:root`, `0700` |
| `/opt/ntfy-send/.ntfy-send-install` (marker) | `root:root`, `0600` |
| `/var/lib/ntfy-send/known-ips` | `root:root`, `0600` |
| `/run/ntfy-send/` (state) | created as needed; holds only epoch numbers |

`ntfy-send` warns on stderr when the env file is readable by group or
others, but does not refuse to run (existing installations may use
looser permissions; tightening them is the operator's job).

## PAM hook

`ssh-login-notify.sh` runs from PAM (`pam_exec.so`) with root
privileges on every SSH login and logout. It therefore:

- always exits `0`, so a notification failure can never block a login,
- runs the notification in the background,
- logs failures via `logger -t ssh-login-notify` instead of writing to
  files or stdout,
- takes its only external input (`PAM_USER`, `PAM_RHOST`,
  `PAM_SERVICE`, `PAM_TTY`, `PAM_TYPE`) from PAM and never from the
  network.
- writes state files that contain only an epoch number (login time)
  and a known-IPs file that lists remote hosts in cleartext. Both
  are local allowlist/state files, not secrets; the known-IPs file
  is `0600` and the state directory lives in `/run` (tmpfs, gone on
  reboot) with a `/tmp` fallback. State file names are sanitised
  (only `[A-Za-z0-9_.-]`, max 64 chars per component) so PAM values
  can never escape into a path.

Review PAM hook changes carefully before deploying them: a broken PAM
hook can lock out SSH access. Test with `PAM_TYPE=open_session
PAM_USER=test PAM_RHOST=127.0.0.1 bash ssh-login-notify.sh` in a shell
first, and keep a second, already-open SSH session while editing
`/etc/pam.d/sshd`.
