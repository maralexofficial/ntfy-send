#!/usr/bin/env python3
"""Code-structure guard: file size, god-files, duplicates, header blocks.

Config via guard.json in the repo root; never modifies files.
Usage: python3 guard.py [repo-root] [--json] [--config guard.json]
"""

import argparse
import datetime
import fnmatch
import hashlib
import json
import re
import sys
from pathlib import Path

CODE_EXTENSIONS = {
    ".js", ".mjs", ".cjs", ".ts", ".tsx", ".jsx", ".php", ".py", ".sh",
    ".bash", ".kt", ".kts", ".java", ".rb", ".go", ".rs", ".vue", ".css",
    ".scss", ".html",
}
DEFAULT_IGNORE = [
    "node_modules/**", "vendor/**", ".git/**", "dist/**", "build/**",
    "coverage/**", "**/*.min.js", "**/*.min.css", "**/*.map",
    "package-lock.json", "composer.lock", "*.lock",
]
DEFAULTS = {
    "warn_lines": 400,
    "fail_lines": 700,
    "god_function_limit": 25,
    "god_route_limit": 15,
    "god_sql_limit": 20,
    "duplicate_window": 8,
    "duplicate_fail_blocks": 5,
    "duplicate_report_top": 10,
    "todo_limit": None,
    "ignore": [],
    "allowlist": [],
}

FUNC_RE = re.compile(
    r"^(?:export\s+)?(?:async\s+)?function\s+\w+"
    r"|^(?:export\s+)?(?:const|let|var)\s+\w+\s*=\s*(?:async\s*)?\("
    r"|^def\s+\w+|^class\s+\w+"
    r"|^\s{0,4}(?:public|private|protected|static|final|abstract|\s)*"
    r"function\s+\w+"
    r"|^(?:export\s+)?(?:abstract\s+)?class\s+\w+"
    r"|^(?:fun|func)\s+\w+",
    re.MULTILINE,
)
ROUTE_RE = re.compile(
    r"\b(?:app|router|server|fastify|Route|route)\s*(?:\.|::)\s*"
    r"(?:get|post|put|patch|delete|all|use|any|match)\s*\("
)
SQL_RE = re.compile(
    r"\b(?:SELECT\s+.+\s+FROM|INSERT\s+INTO|UPDATE\s+\w+\s+SET|"
    r"DELETE\s+FROM|CREATE\s+TABLE|ALTER\s+TABLE)\b",
    re.IGNORECASE,
)
TODO_RE = re.compile(r"\b(?:TODO|FIXME|XXX|HACK)\b")


def load_config(root: Path, config_path: Path | None) -> dict:
    """Load guard.json (explicit path or repo root), merged over defaults."""
    cfg = dict(DEFAULTS)
    path = config_path or (root / "guard.json")
    if path.is_file():
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as exc:
            raise ValueError(f"cannot parse {path}: {exc}") from exc
        if not isinstance(data, dict):
            raise ValueError(f"{path} must contain a JSON object")
        unknown = set(data) - set(DEFAULTS)
        if unknown:
            raise ValueError(f"unknown guard.json keys: {sorted(unknown)}")
        cfg.update(data)
    elif config_path is not None:
        raise ValueError(f"config file not found: {config_path}")
    return cfg


IGNORE_SEGMENTS = {"node_modules", "vendor", ".git", "dist", "build",
                   "coverage", "__pycache__", ".venv"}


def is_ignored(rel: str, patterns: list[str]) -> bool:
    if IGNORE_SEGMENTS & set(rel.split("/")):
        return True
    return any(
        fnmatch.fnmatch(rel, pat) or fnmatch.fnmatch(rel, pat.lstrip("/"))
        or fnmatch.fnmatch(rel, "**/" + pat)
        or rel.startswith(pat.rstrip("*").rstrip("/") + "/")
        for pat in patterns
    )


def iter_code_files(root: Path, ignore: list[str]):
    patterns = DEFAULT_IGNORE + ignore
    for path in sorted(root.rglob("*")):
        if not path.is_file() or path.suffix.lower() not in CODE_EXTENSIONS:
            continue
        rel = path.relative_to(root).as_posix()
        if is_ignored(rel, patterns):
            continue
        yield path, rel


def god_signals(text: str, cfg: dict) -> list[str]:
    """Heuristic god-file signals; each returned string is one signal."""
    signals = []
    functions = len(FUNC_RE.findall(text))
    if functions > cfg["god_function_limit"]:
        signals.append(f"{functions} top-level functions/classes")
    routes = len(ROUTE_RE.findall(text))
    if routes > cfg["god_route_limit"]:
        signals.append(f"{routes} route registrations")
    sql = len(SQL_RE.findall(text))
    if sql > cfg["god_sql_limit"]:
        signals.append(f"{sql} SQL statements")
    return signals


def header_block_lines(lines: list[str]) -> int:
    """Leading comment/docstring block length (comment policy check).

    Skips shebang, a leading ``set`` line and blank lines; counts the
    contiguous ``#`` block or a Python module docstring. Why: docs/
    is authoritative, headers stay purpose + invariant + docs ref.
    """
    i = 0
    if lines and lines[0].startswith("#!"):
        i = 1
    if i < len(lines) and lines[i].startswith("set "):
        i += 1
    while i < len(lines) and not lines[i].strip():
        i += 1
    if i < len(lines) and lines[i].lstrip().startswith('"""'):
        j = i + 1
        if lines[i].count('"""') >= 2 and len(lines[i].strip()) > 3:
            return 1
        while j < len(lines) and '"""' not in lines[j]:
            j += 1
        return min(j, len(lines) - 1) - i + 1
    start = i
    while i < len(lines) and lines[i].lstrip().startswith("#"):
        i += 1
    return i - start


def normalize_line(line: str) -> str:
    """Normalize a line for duplicate detection; '' = insignificant."""
    stripped = line.strip()
    if len(stripped) < 4:
        return ""
    if stripped.startswith(("//", "#", "*", "/*", "<!--")):
        return ""
    if stripped in {"{", "}", "};", ")", ");", "end", "fi", "done"}:
        return ""
    return re.sub(r"\s+", " ", stripped)


def find_duplicates(files: dict[str, list[str]], window: int, top: int):
    """Hash normalized line windows; return blocks seen in 2+ locations."""
    seen: dict[str, list[tuple[str, int]]] = {}
    for rel, lines in files.items():
        normalized = [(i + 1, normalize_line(l)) for i, l in enumerate(lines)]
        significant = [(n, t) for n, t in normalized if t]
        for i in range(len(significant) - window + 1):
            chunk = significant[i:i + window]
            digest = hashlib.sha1(
                "\n".join(t for _, t in chunk).encode()
            ).hexdigest()
            seen.setdefault(digest, []).append((rel, chunk[0][0]))
    blocks = []
    for locations in seen.values():
        # Collapse overlapping windows of the same duplicated region:
        # keep a location only if it is not within `window` lines of a
        # previously kept location in the same file.
        kept: list[tuple[str, int]] = []
        for rel, line in sorted(locations):
            if any(r == rel and abs(line - l) < window for r, l in kept):
                continue
            kept.append((rel, line))
        if len(kept) >= 2:
            blocks.append(kept)
    blocks.sort(key=len, reverse=True)
    return blocks[:top], len(blocks)


def check_allowlist(cfg: dict, today: datetime.date):
    """Return (allowed_paths, failures) validating reason + expiry."""
    allowed, failures = set(), []
    for entry in cfg["allowlist"]:
        path = entry.get("path", "")
        reason = (entry.get("reason") or "").strip()
        expires_raw = entry.get("expires", "")
        if not path or not reason or not expires_raw:
            failures.append(
                f"allowlist entry {entry!r}: path, reason and expires "
                "are all required")
            continue
        try:
            expires = datetime.date.fromisoformat(expires_raw)
        except ValueError:
            failures.append(
                f"allowlist {path}: expires {expires_raw!r} is not a "
                "YYYY-MM-DD date")
            continue
        if expires < today:
            failures.append(
                f"allowlist {path} EXPIRED on {expires} ({reason}) — "
                "fix the file or renew consciously with a new date")
            continue
        allowed.add(path)
    return allowed, failures


def run(root: Path, cfg: dict, today: datetime.date | None = None) -> dict:
    today = today or datetime.date.today()
    allowed, failures = check_allowlist(cfg, today)
    warnings: list[str] = []
    file_lines: dict[str, list[str]] = {}
    todo_total = 0
    checked = 0

    for path, rel in iter_code_files(root, cfg["ignore"]):
        try:
            text = path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        checked += 1
        lines = text.splitlines()
        file_lines[rel] = lines
        todo_total += len(TODO_RE.findall(text))
        header = header_block_lines(lines)
        if header > 10:
            warnings.append(
                f"{rel}: header block {header} lines (warn above 10; "
                "docs/ is authoritative, comments only why)")
        if rel in allowed:
            continue
        count = len(lines)
        signals = god_signals(text, cfg)
        if count > cfg["fail_lines"]:
            failures.append(
                f"{rel}: {count} lines (limit {cfg['fail_lines']})"
                + (f" — god-file signals: {', '.join(signals)}"
                   if signals else ""))
        elif count > cfg["warn_lines"]:
            warnings.append(
                f"{rel}: {count} lines (warn above {cfg['warn_lines']})"
                + (f" — god-file signals: {', '.join(signals)}"
                   if signals else ""))
        elif len(signals) >= 2:
            failures.append(
                f"{rel}: god-file signals: {', '.join(signals)} "
                f"({count} lines)")
        elif len(signals) == 1:
            warnings.append(
                f"{rel}: god-file signal: {signals[0]} ({count} lines)")

    dup_top, dup_total = find_duplicates(
        file_lines, cfg["duplicate_window"], cfg["duplicate_report_top"])
    duplicates = [
        {"locations": [f"{rel}:{line}" for rel, line in block]}
        for block in dup_top
    ]
    if dup_total > cfg["duplicate_fail_blocks"]:
        failures.append(
            f"{dup_total} duplicated blocks "
            f"(> {cfg['duplicate_fail_blocks']} allowed) — extract a "
            "shared helper/component")
    elif dup_total:
        warnings.append(f"{dup_total} duplicated block(s) found")

    if cfg["todo_limit"] is not None and todo_total > cfg["todo_limit"]:
        failures.append(
            f"{todo_total} TODO/FIXME markers (limit {cfg['todo_limit']})")

    return {
        "root": str(root),
        "files_checked": checked,
        "failures": failures,
        "warnings": warnings,
        "duplicates": duplicates,
        "duplicate_blocks_total": dup_total,
        "todo_fixme_total": todo_total,
        "ok": not failures,
    }


def print_report(result: dict) -> None:
    print(f"Code guard: {result['root']} "
          f"({result['files_checked']} files checked)")
    if result["failures"]:
        print(f"\nFAILURES ({len(result['failures'])}):")
        for item in result["failures"]:
            print(f"  ✗ {item}")
    if result["warnings"]:
        print(f"\nWarnings ({len(result['warnings'])}):")
        for item in result["warnings"]:
            print(f"  ! {item}")
    if result["duplicates"]:
        print(f"\nTop duplicated blocks "
              f"({result['duplicate_blocks_total']} total):")
        for dup in result["duplicates"]:
            print("  = " + ", ".join(dup["locations"]))
    print(f"\nTODO/FIXME markers: {result['todo_fixme_total']}")
    print("Result: " + ("OK" if result["ok"] else "FAILED"))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Code-structure guard (file size, god-files, "
                    "duplicates). Never modifies files.")
    parser.add_argument("root", nargs="?", default=".",
                        help="repository root (default: current directory)")
    parser.add_argument("--json", action="store_true",
                        help="machine-readable JSON report")
    parser.add_argument("--config", type=Path, default=None,
                        help="path to guard.json (default: <root>/guard.json)")
    args = parser.parse_args(argv)
    root = Path(args.root)
    if not root.is_dir():
        print(f"error: {root} is not a directory", file=sys.stderr)
        return 2
    try:
        cfg = load_config(root, args.config)
    except ValueError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 2
    result = run(root.resolve(), cfg)
    if args.json:
        print(json.dumps(result, indent=2))
    else:
        print_report(result)
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
