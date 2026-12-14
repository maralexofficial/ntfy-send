# SSH login notifications

`ssh-login-notify.sh` sends an ntfy notification on every SSH login and
logout. It is a PAM hook, not a standalone daemon.

## How it works

PAM calls the script with these environment variables:

| Variable | Meaning |
|---|---|
| `PAM_TYPE` | `open_session` (login) or `close_session` (logout). Other values exit 0 without doing anything. |
| `PAM_USER` | The logging-in user (fallback: `unknown`). |
| `PAM_RHOST` | The remote host (fallback: `local`). |
| `PAM_SERVICE` | The PAM service, usually `sshd` (fallback: `ssh`). |
| `PAM_TTY` | The terminal, when PAM sets one (often empty under sshd). |

The script builds a title and message and calls `ntfy-send`:

| Event | Title | Message | Priority | Tags |
|---|---|---|---|---|
| Login | `<host> \| ssh \| login` | `<user> logged in at <date> (remote host: <host>, service: <service>).` | 3 | `login,ssh` |
| Logout | `<host> \| ssh \| logout` | `<user> logged out at <date> (remote host: <host>, service: <service>).` | 2 | `logout,ssh` |

The notification runs in the background, so PAM (and the login) is
never blocked by a slow or unreachable ntfy server. The script always
exits `0`.

## Setup

Install with `install.sh` (see [Installation](INSTALL.md)), which
places the script at `/opt/ntfy-send/ssh-login-notify.sh` and links
`/usr/local/bin/ssh-login-notify`. Or install by hand:

```bash
sudo cp ssh-login-notify.sh /usr/local/bin/ssh-login-notify
sudo chmod +x /usr/local/bin/ssh-login-notify
sudo chown root:root /usr/local/bin/ssh-login-notify
```

Add the hook at the end of `/etc/pam.d/sshd`:

```text
session optional pam_exec.so /usr/local/bin/ssh-login-notify
```

`optional` is important: if the script is missing or fails, the login
still succeeds.

> **Warning:** keep a second, already-open SSH session while editing
> `/etc/pam.d/sshd`. A mistake in a PAM file can lock out SSH access.

## Configuration

`ssh-login-notify.sh` has no config file of its own. It calls
`ntfy-send`, which loads `/etc/ntfy-send/.env` (see
[Configuration](CONFIGURATION.md)).

| Environment variable | Default | Meaning |
|---|---|---|
| `NTFY_SEND_BIN` | `/usr/local/bin/ntfy-send` (legacy fallback `/usr/bin/ntfy-send`) | Path to `ntfy-send`. |
| `NTFY_STATE_DIR` | `/run/ntfy-send` (fallback `/tmp/ntfy-send`) | Directory for login-epoch state files (session duration). |
| `NTFY_KNOWN_IPS_FILE` | `/var/lib/ntfy-send/known-ips` | File listing remote hosts that already logged in once. |
| `NTFY_NEW_IP_WARNING` | `true` | Set to `false` to disable the new-IP warning. |

The path to `ntfy-send` can be overridden, e.g. for testing:

```bash
NTFY_SEND_BIN=/path/to/ntfy-send.sh /usr/local/bin/ssh-login-notify
```

## Session duration

On login, the script records the current epoch (seconds since
1970-01-01) in a state file under `NTFY_STATE_DIR`. On logout it
reads the file, computes the duration and appends it to the message:

```text
alice logged out at 2026-12-09 23:10:02 (remote host: 203.0.113.7, service: sshd). Session lasted 2h 13m.
```

Duration format: `45s`, `13m 5s`, `2h 13m`, `1d 2h`.

### State files and their limits

The state file is keyed by a sanitised `user_tty_remote-host`, and is
written twice: once with the parent PID in the name (the sshd session
process is usually the same parent for open and close), once without
it as a fallback. Both files are deleted on logout.

Known limits (by design — duration is best-effort, never
login-blocking):

- **Concurrent sessions** with the same user, tty and remote host
  overwrite each other; the last login wins and the duration may
  belong to the wrong session. The parent-PID file disambiguates
  this only when sshd keeps the same parent process for open and
  close.
- **No state file, no duration.** If the state directory was cleared
  (e.g. `/run` is a tmpfs and the host rebooted, or the login
  predates the state files), the logout message simply omits the
  duration. It never fails.
- **Clock jumps** backwards produce no duration (the logout epoch
  must be `>=` the login epoch).
- State files contain only an epoch number — no usernames in the
  content (the user is in the file name), no tokens, no IPs beyond
  what the file name already holds. They live in `/run` (tmpfs,
  gone on reboot) or `/tmp` as a fallback.

## Root logins

A login as `root` is urgent and flagged:

| Event | Priority | Tags | Extra |
|---|---|---|---|
| Root login | 5 (`urgent`) | `login,ssh,root` | Title gains `(ROOT)`, message starts with `ROOT login:`. |
| Root logout | 2 | `logout,ssh,root` | Title gains `(ROOT)`, message starts with `ROOT logout:`. |

## New-IP warning

On login, the remote host is checked against the known-IPs file
(default `/var/lib/ntfy-send/known-ips`, one host per line):

- **Unknown host:** the host is appended to the file, the priority
  rises to 4 (a root login stays at 5), the title gains `(new IP)`,
  the message gains `First login from this host.`, and the tag
  `new-ip` is added.
- **Known host:** nothing changes; the login is a normal priority-3
  notification.
- **Local or empty remote host** (`local`, unset): no check — local
  logins are never a "new IP".
- **First-ever login:** by definition new — the very first login from
  any host triggers the warning once and records the host.

The file is created with mode `0600` (directory `0700` is not forced;
the parent is created with the default umask — see
[Security](SECURITY.md)). It stores remote hosts in cleartext; that
is the point of the file (a local allowlist, not a secret). Disable
the feature with `NTFY_NEW_IP_WARNING=false`.

Two logins from the same new host at the same time can both warn —
the check-then-append is not locked. That is accepted: a duplicate
warning is harmless, a missed warning would not be.

## Failed logins — deliberately NOT implemented

`ssh-login-notify.sh` does **not** report failed logins, and there is
no supported way to add that with `pam_exec` alone:

- A `pam_exec` hook in the `auth` stack (`auth optional pam_exec.so
  ...`) runs for every authentication *attempt*, but the script cannot
  see whether the attempt succeeded. PAM does not expose the result
  of the other modules (e.g. `pam_unix`) to a later module, and
  `PAM_TYPE` is just `auth` in both cases. A hook there would notify
  on every attempt — including successful ones, duplicated with the
  session notification — and could not tell a failure from a success.
- Adding the hook with a control flag that stops the stack on failure
  would risk blocking logins, which this script must never do.

The right tools for failed logins are the ones that already see the
result: `sshd` itself logs `Failed password for ...` to the auth log,
and `fail2ban` (or a `journalctl` watch) turns that into alerts, e.g.:

```bash
journalctl -u ssh --since "1 hour ago" | grep "Failed password"
```

If you still want an auth-attempt hook, add it knowing its limits —
it reports attempts, not failures:

```text
auth optional pam_exec.so /usr/local/bin/ssh-login-notify
```

With it, `PAM_TYPE=auth` reaches the script and exits `0` silently
(the script only acts on `open_session` / `close_session`).

## Failure handling

- `ntfy-send` missing or not executable: logged with
  `logger -t ssh-login-notify`, login unaffected.
- `ntfy-send` fails (network, server, auth): logged with
  `logger -t ssh-login-notify`, login unaffected.
- State directory not writable, known-IPs file not writable,
  missing state file on logout: silently skipped, login unaffected.
- Unknown `PAM_TYPE`: silent exit `0`.

Check the system log for failures:

```bash
journalctl -t ssh-login-notify
# or
grep ssh-login-notify /var/log/auth.log
```

## Testing without PAM

Simulate a login / logout from a shell (with a test env file and a
test state directory — never against the production state):

```bash
export NTFY_ENV_FILE=/tmp/test.env
export NTFY_SEND_BIN=/path/to/ntfy-send.sh
export NTFY_STATE_DIR=/tmp/test-state
export NTFY_KNOWN_IPS_FILE=/tmp/test-known-ips

PAM_TYPE=open_session PAM_USER=test PAM_RHOST=203.0.113.7 \
  bash ssh-login-notify.sh
sleep 1   # the notification runs in the background
PAM_TYPE=close_session PAM_USER=test PAM_RHOST=203.0.113.7 \
  bash ssh-login-notify.sh
sleep 1
# The logout message now ends with "Session lasted ...".
```

Use a test server/topic for this — never test against the production
topic with real credentials unless the test notification is wanted.
