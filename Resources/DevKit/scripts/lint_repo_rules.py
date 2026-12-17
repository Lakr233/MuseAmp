#!/usr/bin/env python3
"""Static repository-rule linter for MuseAmp.

Enforces mechanically checkable conventions without third-party dependencies
(Python 3.9+ stdlib only). Swift sources are lexed so comments and plain string
literals do not trigger false positives, while code inside string
interpolations (`\\(...)` / `\\#(...)`) stays visible to identifier checks.

Usage:
  python3 ./Resources/DevKit/scripts/lint_repo_rules.py
  python3 ./Resources/DevKit/scripts/lint_repo_rules.py --rule no-swiftui
  python3 ./Resources/DevKit/scripts/lint_repo_rules.py --list-rules
  python3 ./Resources/DevKit/scripts/lint_repo_rules.py --self-test
"""

from __future__ import annotations

import argparse
import bisect
from collections import Counter
from dataclasses import dataclass
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
from typing import Callable, Iterable


EXCLUDE_DIRS = frozenset(
    {
        ".git",
        "Vendor",
        ".build",
        "build",
        "DerivedData",
        "Pods",
        "Carthage",
        ".swiftpm",
        "xcuserdata",
        "node_modules",
    }
)

SWIFT_TARGETS_ALL = (
    "MuseAmp",
    "MuseAmpTV",
    "MuseAmpDatabaseKit",
    "MuseAmpPlayerKit",
    "SubsonicClientKit",
)
APP_TARGETS = ("MuseAmp", "MuseAmpTV")
UI_TARGETS = ("MuseAmp/Interface", "MuseAmpTV/Interface")
PACKAGE_SOURCE_DIRS = (
    "MuseAmpDatabaseKit/Sources",
    "MuseAmpPlayerKit/Sources",
    "SubsonicClientKit/Sources",
)

ALLOWED_DOCUMENT_TYPES = frozenset(
    {
        "com.apple.m4a-audio",
        "wiki.qaq.museamp.musiclist",
        "wiki.qaq.museamp.subsonicconfig",
    }
)
REQUIRED_DOCUMENT_TYPE = "com.apple.m4a-audio"

CARPLAY_GUARD_OPEN = "#if canImport(CarPlay) && !targetEnvironment(macCatalyst)"
CARPLAY_GUARD_CLOSE = "#endif"

# Constructed dynamically so this script does not contain the raw forbidden
# literals when scanned by external grep checks.
PHANTOM_PACKAGE_NAME = "MuseAmp" + "InterfaceKit"
PERSONAL_PATH_PREFIX = "/Users" + "/"

SELF_REL_PATH = "Resources/DevKit/scripts/lint_repo_rules.py"

PHANTOM_SCAN_PATHS = (
    "MuseAmp",
    "MuseAmpTV",
    "MuseAmpDatabaseKit",
    "MuseAmpPlayerKit",
    "SubsonicClientKit",
    "Configuration",
    "Resources",
    "Website",
    ".github",
    ".prettierignore",
    ".gitignore",
    ".gitattributes",
    "Makefile",
    "README.md",
    "MuseAmp.xctestplan",
    "MuseAmp.xcodeproj/project.pbxproj",
)

LOCALIZATION_TARGETS = (
    ("MuseAmp", ("MuseAmp",), "MuseAmp/Resources/Localizable.xcstrings"),
    ("MuseAmpTV", ("MuseAmpTV",), "MuseAmpTV/Resources/Localizable.xcstrings"),
    (
        "MuseAmpDatabaseKit",
        ("MuseAmpDatabaseKit/Sources",),
        "MuseAmpDatabaseKit/Sources/MuseAmpDatabaseKit/Resources/Localizable.xcstrings",
    ),
    (
        "MuseAmpPlayerKit",
        ("MuseAmpPlayerKit/Sources",),
        "MuseAmpPlayerKit/Sources/MuseAmpPlayerKit/Resources/Localizable.xcstrings",
    ),
    (
        "SubsonicClientKit",
        ("SubsonicClientKit/Sources",),
        "SubsonicClientKit/Sources/SubsonicClientKit/Resources/Localizable.xcstrings",
    ),
)

# Narrowly allowlisted pre-existing sites with explicit per-file hit caps so
# adding a second occurrence in an allowlisted file is still flagged.
REMOVE_ALL_ANIMATIONS_ALLOWLIST: dict[str, tuple[int, str]] = {
    "MuseAmp/Extension/Extension+UIView.swift": (
        1,
        "removeAnimationsRecursively() cancels in-flight animations when "
        "NowPlayingTransportView suspends transitions.",
    ),
    "MuseAmp/Interface/Common/AnimatedTextLabel.swift": (
        1,
        "disablesAnimations observer cancels an active cross-dissolve when "
        "animations are explicitly disabled.",
    ),
}

MANUAL_DATASOURCE_ALLOWLIST: dict[str, tuple[int, str]] = {
    "MuseAmpTV/Interface/NowPlaying/Lyrics/TVLyricTimelineView.swift": (
        1,
        "Pre-existing tvOS lyric timeline UITableViewDataSource not yet "
        "migrated to UITableViewDiffableDataSource.",
    ),
}

USERDEFAULTS_ALLOWLIST: dict[str, tuple[int, str]] = {
    "MuseAmp/Interface/Search/SearchState.swift": (
        2,
        "SearchHistoryStore persists non-settings search history via "
        "injectable UserDefaults.",
    ),
}

UNLOCALIZED_UI_STRING_ALLOWLIST: dict[str, tuple[int, str]] = {
    "MuseAmp/Interface/Root/BootProgressController.swift": (
        1,
        'Pre-existing "Boot Failed" label; key is absent from '
        "MuseAmp/Resources/Localizable.xcstrings pending localized translation review.",
    ),
}

FORMAT_SPEC_RE = re.compile(
    r"%%|%(\d+\$)?[-+# 0]*(?:\d+)?(?:\.\d+)?"
    r"(?:hh|h|ll|l|q|L|z|t|j)?([@dDiIuUxXoOeEfFgGcCsSpPaA])"
)
EXTENSION_FILE_RE = re.compile(r"^Extension\+[A-Z][A-Za-z0-9]+\.swift$")


@dataclass(frozen=True)
class Violation:
    rule: str
    path: str
    line: int
    message: str

    def format(self) -> str:
        loc = f"{self.path}:{self.line}" if self.line > 0 else self.path
        return f"[{self.rule}] {loc}: {self.message}"


@dataclass(frozen=True)
class SwiftText:
    raw: str
    no_comments: str
    code_only: str
    newline_offsets: tuple[int, ...]

    def line_of(self, index: int) -> int:
        return bisect.bisect_right(self.newline_offsets, index) + 1


def lex_swift(text: str) -> SwiftText:
    """Produce comment-stripped and comment+string-stripped views of Swift code.

    Both views preserve exact character length and newline positions relative to
    `text`, so offsets found in `code_only` map directly into `no_comments` and
    `raw`. Expressions inside string interpolations (`\\(...)` / `\\#(...)`) are
    preserved inside `code_only`.
    """
    n = len(text)
    no_comments: list[str] = []
    code_only: list[str] = []

    def emit_spaces(chunk: str, keep_in_no_comments: bool = False) -> None:
        masked = "".join("\n" if ch == "\n" else " " for ch in chunk)
        no_comments.append(chunk if keep_in_no_comments else masked)
        code_only.append(masked)

    def scan_string(start: int, hashes: int) -> int:
        triple = text.startswith('"""', start + hashes)
        delim_len = 3 if triple else 1
        open_len = hashes + delim_len
        end_seq = ('"' * delim_len) + ("#" * hashes)
        esc_seq = "\\" + ("#" * hashes)

        emit_spaces(text[start : start + open_len], keep_in_no_comments=True)
        i = start + open_len
        while i < n:
            if text.startswith(end_seq, i):
                emit_spaces(end_seq, keep_in_no_comments=True)
                return i + len(end_seq)
            if not triple and text[i] == "\n":
                # Defensive exit on unterminated single-line string literal.
                no_comments.append("\n")
                code_only.append("\n")
                return i + 1
            if text.startswith(esc_seq, i) and i + len(esc_seq) < n:
                nxt = text[i + len(esc_seq)]
                if nxt == "(":
                    prefix = text[i : i + len(esc_seq) + 1]
                    no_comments.append(prefix)
                    code_only.append(" " * len(prefix))
                    i = scan_code(i + len(esc_seq) + 1, stop_at_rparen=True)
                    if i < n and text[i] == ")":
                        no_comments.append(")")
                        code_only.append(" ")
                        i += 1
                    continue
                seq = text[i : i + len(esc_seq) + 1]
                emit_spaces(seq, keep_in_no_comments=True)
                i += len(seq)
                continue
            ch = text[i]
            no_comments.append(ch)
            code_only.append("\n" if ch == "\n" else " ")
            i += 1
        return i

    def scan_code(start: int, stop_at_rparen: bool) -> int:
        i = start
        paren_depth = 0
        while i < n:
            ch = text[i]
            nxt = text[i + 1] if i + 1 < n else ""
            if stop_at_rparen:
                if ch == "(":
                    paren_depth += 1
                elif ch == ")":
                    if paren_depth == 0:
                        return i
                    paren_depth -= 1
            if ch == "/" and nxt == "/":
                j = text.find("\n", i + 2)
                end = n if j == -1 else j
                emit_spaces(text[i:end], keep_in_no_comments=False)
                i = end
                continue
            if ch == "/" and nxt == "*":
                depth = 1
                j = i + 2
                while j < n and depth > 0:
                    if text[j] == "/" and j + 1 < n and text[j + 1] == "*":
                        depth += 1
                        j += 2
                    elif text[j] == "*" and j + 1 < n and text[j + 1] == "/":
                        depth -= 1
                        j += 2
                    else:
                        j += 1
                emit_spaces(text[i:j], keep_in_no_comments=False)
                i = j
                continue
            if ch == '"':
                i = scan_string(i, 0)
                continue
            if ch == "#":
                j = i
                while j < n and text[j] == "#":
                    j += 1
                if j < n and text[j] == '"':
                    i = scan_string(i, j - i)
                    continue
                hashes = text[i:j]
                no_comments.append(hashes)
                code_only.append(hashes)
                i = j
                continue
            no_comments.append(ch)
            code_only.append(ch)
            i += 1
        return i

    scan_code(0, stop_at_rparen=False)
    nc = "".join(no_comments)
    co = "".join(code_only)
    newlines = tuple(idx for idx, ch in enumerate(text) if ch == "\n")
    return SwiftText(raw=text, no_comments=nc, code_only=co, newline_offsets=newlines)


def find_matching(code: str, open_idx: int, open_ch: str, close_ch: str) -> int:
    """Return index of the matching delimiter in `code_only`, or -1."""
    depth = 0
    for i in range(open_idx, len(code)):
        ch = code[i]
        if ch == open_ch:
            depth += 1
        elif ch == close_ch:
            depth -= 1
            if depth == 0:
                return i
    return -1


def skip_ws(text: str, idx: int) -> int:
    n = len(text)
    while idx < n and text[idx].isspace():
        idx += 1
    return idx


def unescape_swift_string(raw: str) -> str:
    simple = {
        "0": "\0",
        "\\": "\\",
        "t": "\t",
        "n": "\n",
        "r": "\r",
        '"': '"',
        "'": "'",
    }
    out: list[str] = []
    i = 0
    n = len(raw)
    while i < n:
        if raw[i] == "\\" and i + 1 < n:
            nxt = raw[i + 1]
            if nxt in simple:
                out.append(simple[nxt])
                i += 2
                continue
            if nxt == "u" and i + 2 < n and raw[i + 2] == "{":
                close = raw.find("}", i + 3)
                if close != -1:
                    hex_str = raw[i + 3 : close]
                    if re.fullmatch(r"[0-9a-fA-F]{1,8}", hex_str):
                        out.append(chr(int(hex_str, 16)))
                        i = close + 1
                        continue
            out.append(nxt)
            i += 2
            continue
        out.append(raw[i])
        i += 1
    return "".join(out)


def parse_static_swift_string(text: str, start: int) -> tuple[str, int] | None:
    """Parse a non-interpolated Swift string literal at `start`.

    Returns `(decoded_value, end_index)` or `None` if interpolated or not a
    string literal.
    """
    n = len(text)
    if start >= n:
        return None
    hashes = 0
    while start + hashes < n and text[start + hashes] == "#":
        hashes += 1
    if start + hashes >= n or text[start + hashes] != '"':
        return None
    triple = text.startswith('"""', start + hashes)
    delim_len = 3 if triple else 1
    end_seq = ('"' * delim_len) + ("#" * hashes)
    esc_seq = "\\" + ("#" * hashes)
    i = start + hashes + delim_len
    chunks: list[str] = []
    while i < n:
        if text.startswith(end_seq, i):
            raw_body = "".join(chunks)
            if triple:
                if raw_body.startswith("\n"):
                    raw_body = raw_body[1:]
                lines = raw_body.split("\n")
                indent = lines[-1] if lines else ""
                if indent and all(ch in " \t" for ch in indent):
                    lines = lines[:-1]
                    stripped = [
                        line[len(indent) :] if line.startswith(indent) else line
                        for line in lines
                    ]
                    raw_body = "\n".join(stripped)
            if hashes == 0:
                decoded = unescape_swift_string(raw_body)
            else:
                decoded = raw_body
            return decoded, i + len(end_seq)
        if not triple and text[i] == "\n":
            return None
        if text.startswith(esc_seq, i) and i + len(esc_seq) < n:
            if text[i + len(esc_seq)] == "(":
                return None
            if triple and text[i + len(esc_seq)] in " \t\n":
                # Escaped newline in multiline literal.
                nl = text.find("\n", i + len(esc_seq))
                if nl == -1:
                    return None
                i = nl + 1
                continue
            chunks.append(text[i : i + len(esc_seq) + 1])
            i += len(esc_seq) + 1
            continue
        chunks.append(text[i])
        i += 1
    return None


class RepoContext:
    def __init__(self, root: Path) -> None:
        self.root = root.resolve()
        self._swift_cache: dict[str, SwiftText] = {}
        self._swift_dir_cache: dict[str, list[str]] = {}
        self._tv_symlink_targets: frozenset[str] | None = None

    def rel(self, path: Path) -> str:
        return path.relative_to(self.root).as_posix()

    def swift_files(self, *rel_dirs: str) -> list[str]:
        result: list[str] = []
        for rel_dir in rel_dirs:
            cached = self._swift_dir_cache.get(rel_dir)
            if cached is None:
                base = self.root / rel_dir
                found: list[str] = []
                if base.is_dir():
                    for dirpath, dirnames, filenames in os.walk(base):
                        dirnames[:] = sorted(d for d in dirnames if d not in EXCLUDE_DIRS)
                        for fn in sorted(filenames):
                            if not fn.endswith(".swift"):
                                continue
                            fp = Path(dirpath) / fn
                            if fp.is_symlink():
                                continue
                            found.append(self.rel(fp))
                self._swift_dir_cache[rel_dir] = found
                cached = found
            result.extend(cached)
        return result

    def swift(self, rel_path: str) -> SwiftText:
        cached = self._swift_cache.get(rel_path)
        if cached is None:
            raw = (self.root / rel_path).read_text(encoding="utf-8", errors="replace")
            cached = lex_swift(raw)
            self._swift_cache[rel_path] = cached
        return cached

    @property
    def tv_symlink_targets(self) -> frozenset[str]:
        if self._tv_symlink_targets is None:
            targets: set[str] = set()
            tv_dir = self.root / "MuseAmpTV"
            if tv_dir.is_dir():
                for dirpath, dirnames, filenames in os.walk(tv_dir):
                    dirnames[:] = sorted(d for d in dirnames if d not in EXCLUDE_DIRS)
                    for fn in sorted(filenames):
                        fp = Path(dirpath) / fn
                        if not fp.is_symlink():
                            continue
                        try:
                            resolved = fp.resolve(strict=True)
                            targets.add(self.rel(resolved))
                        except (OSError, ValueError):
                            continue
            self._tv_symlink_targets = frozenset(targets)
        return self._tv_symlink_targets

    def iter_text_files(
        self,
        roots: Iterable[str],
        skip_rel_files: frozenset[str] = frozenset(),
    ) -> Iterable[str]:
        for entry in roots:
            base = self.root / entry
            if not base.exists() and not base.is_symlink():
                continue
            if base.is_symlink():
                continue
            if base.is_file():
                rel_p = self.rel(base)
                if rel_p in skip_rel_files or base.name == ".git":
                    continue
                yield rel_p
                continue
            for dirpath, dirnames, filenames in os.walk(base):
                dirnames[:] = sorted(d for d in dirnames if d not in EXCLUDE_DIRS)
                for fn in sorted(filenames):
                    if fn == ".git":
                        continue
                    fp = Path(dirpath) / fn
                    if fp.is_symlink():
                        continue
                    rel_p = self.rel(fp)
                    if rel_p in skip_rel_files:
                        continue
                    yield rel_p


def read_text_if_nonbinary(path: Path) -> str | None:
    try:
        data = path.read_bytes()
    except OSError:
        return None
    if b"\x00" in data[:4096]:
        return None
    return data.decode("utf-8", errors="replace")


def check_regex_on_swift(
    ctx: RepoContext,
    rule: str,
    files: Iterable[str],
    pattern: re.Pattern[str],
    message: str,
    *,
    exempt: frozenset[str] = frozenset(),
    allowlist: dict[str, tuple[int, str]] | None = None,
    use_no_comments: bool = False,
    exact_allowlist: bool = False,
) -> list[Violation]:
    """`exact_allowlist`: an allowlisted file must hold exactly its count, so
    an entry that is too high (or a file down to 0) fails until it is
    lowered; allowlists that may only shrink use it."""
    violations: list[Violation] = []
    for rel_path in files:
        if rel_path in exempt:
            continue
        st = ctx.swift(rel_path)
        haystack = st.no_comments if use_no_comments else st.code_only
        matches = list(pattern.finditer(haystack))
        if allowlist and rel_path in allowlist:
            max_count, _reason = allowlist[rel_path]
            if len(matches) == max_count or (len(matches) < max_count and not exact_allowlist):
                continue
            if len(matches) < max_count:
                violations.append(
                    Violation(
                        rule,
                        rel_path,
                        1,
                        f"Stale allowlist entry: found {len(matches)}, allowlist says {max_count}; "
                        "lower the entry, or remove it at 0.",
                    )
                )
                continue
            violations.append(
                Violation(
                    rule,
                    rel_path,
                    st.line_of(matches[max_count].start()),
                    f"{message} (found {len(matches)}, allowlist cap is {max_count})",
                )
            )
            continue
        if not matches:
            continue
        for m in matches:
            violations.append(Violation(rule, rel_path, st.line_of(m.start()), message))
    return violations


# ---------------------------------------------------------------------------
# Rules
# ---------------------------------------------------------------------------

def rule_no_swiftui(ctx: RepoContext) -> list[Violation]:
    return check_regex_on_swift(
        ctx,
        "no-swiftui",
        ctx.swift_files(*SWIFT_TARGETS_ALL),
        re.compile(r"\bimport\s+SwiftUI\b"),
        "SwiftUI import is forbidden; use UIKit.",
    )


def rule_no_carplay_in_backend(ctx: RepoContext) -> list[Violation]:
    return check_regex_on_swift(
        ctx,
        "no-carplay-in-backend",
        ctx.swift_files("MuseAmp/Backend/CarPlay"),
        re.compile(r"\bimport\s+CarPlay\b"),
        "Backend/CarPlay/ must remain framework-free (do not import CarPlay).",
    )


def rule_carplay_interface_guard(ctx: RepoContext) -> list[Violation]:
    violations: list[Violation] = []
    for rel_path in ctx.swift_files("MuseAmp/Interface/CarPlay"):
        st = ctx.swift(rel_path)
        non_empty = [
            (idx, line.strip())
            for idx, line in enumerate(st.no_comments.splitlines(), 1)
            if line.strip()
        ]
        if not non_empty or non_empty[0][1] != CARPLAY_GUARD_OPEN:
            line_no = non_empty[0][0] if non_empty else 1
            violations.append(
                Violation(
                    "carplay-interface-guard",
                    rel_path,
                    line_no,
                    f"First non-comment line must be `{CARPLAY_GUARD_OPEN}`.",
                )
            )
        if not non_empty or non_empty[-1][1] != CARPLAY_GUARD_CLOSE:
            line_no = non_empty[-1][0] if non_empty else 1
            violations.append(
                Violation(
                    "carplay-interface-guard",
                    rel_path,
                    line_no,
                    f"Last non-comment line must be `{CARPLAY_GUARD_CLOSE}`.",
                )
            )
    return violations


def rule_single_logging_facade(ctx: RepoContext) -> list[Violation]:
    app = ctx.swift_files(*APP_TARGETS)
    out = check_regex_on_swift(
        ctx,
        "single-logging-facade",
        app,
        re.compile(r"\bimport\s+Dog\b"),
        "Import Dog only in MuseAmp/Backend/Logging/AppLog.swift; use AppLog.",
        exempt=frozenset({"MuseAmp/Backend/Logging/AppLog.swift"}),
    )
    out.extend(
        check_regex_on_swift(
            ctx,
            "single-logging-facade",
            app,
            re.compile(
                r"\bimport\s+(?:OSLog|os\.log)\b"
                r"|\b(?:print|debugPrint|NSLog|os_log|Logger|OSLog)\s*\("
            ),
            "Use AppLog instead of print/debugPrint/NSLog/os_log/OSLog/Logger.",
        )
    )
    return out


def rule_no_wcdb_outside_dbkit(ctx: RepoContext) -> list[Violation]:
    files = ctx.swift_files(
        "MuseAmp", "MuseAmpTV", "MuseAmpPlayerKit", "SubsonicClientKit"
    )
    return check_regex_on_swift(
        ctx,
        "no-wcdb-outside-dbkit",
        files,
        re.compile(r"\bimport\s+WCDB(?:Swift)?\b"),
        "WCDB/WCDBSwift may only be imported inside MuseAmpDatabaseKit.",
    )


def rule_no_direct_spindicator(ctx: RepoContext) -> list[Violation]:
    files = [
        p
        for p in ctx.swift_files(*APP_TARGETS)
        if not p.startswith("MuseAmp/Interface/Common/Presenters/")
    ]
    return check_regex_on_swift(
        ctx,
        "no-direct-spindicator",
        files,
        re.compile(r"\bimport\s+SPIndicator\b|\bSPIndicator\."),
        "Use presenter enums in MuseAmp/Interface/Common/Presenters/ instead of direct SPIndicator.",
    )


def rule_no_musicplayer_outside_playback(ctx: RepoContext) -> list[Violation]:
    files = [
        p
        for p in ctx.swift_files(
            "MuseAmp", "MuseAmpTV", "MuseAmpDatabaseKit", "SubsonicClientKit"
        )
        if not p.startswith("MuseAmp/Backend/Playback/")
    ]
    return check_regex_on_swift(
        ctx,
        "no-musicplayer-outside-playback",
        files,
        re.compile(r"\bMusicPlayer\s*\(|\bMusicPlayerDelegate\b|\bMusicPlayer\b"),
        "Access MusicPlayer only inside MuseAmp/Backend/Playback/ (via PlaybackController).",
    )


def rule_no_remote_music_service(ctx: RepoContext) -> list[Violation]:
    return check_regex_on_swift(
        ctx,
        "no-remote-music-service",
        ctx.swift_files(*UI_TARGETS),
        re.compile(r"\bRemoteMusicService\b"),
        "UI code must not depend directly on RemoteMusicService; use APIClient.",
    )


def rule_no_raw_uiview_animation(ctx: RepoContext) -> list[Violation]:
    return check_regex_on_swift(
        ctx,
        "no-raw-uiview-animation",
        ctx.swift_files(*APP_TARGETS),
        re.compile(r"\bUIView\.(?:animate|transition|animateKeyframes)\s*\("),
        "Use Interface animation wrappers instead of raw UIView animation APIs.",
        exempt=frozenset({"MuseAmp/Interface/Common/Style/Interface.swift"}),
    )


def rule_no_remove_all_animations(ctx: RepoContext) -> list[Violation]:
    return check_regex_on_swift(
        ctx,
        "no-remove-all-animations",
        ctx.swift_files(*APP_TARGETS),
        re.compile(r"\.removeAllAnimations\s*\("),
        "Do not call removeAllAnimations(); transition from the current animation state.",
        allowlist=REMOVE_ALL_ANIMATIONS_ALLOWLIST,
    )


def rule_no_at_main(ctx: RepoContext) -> list[Violation]:
    violations = check_regex_on_swift(
        ctx,
        "no-at-main",
        ctx.swift_files(*APP_TARGETS),
        re.compile(r"@main\b"),
        "Do not use @main; keep main.swift as the entry point.",
    )
    for rel_target, entry in (
        ("MuseAmp", "MuseAmp/main.swift"),
        ("MuseAmpTV", "MuseAmpTV/main.swift"),
    ):
        if (ctx.root / rel_target).is_dir() and not (ctx.root / entry).is_file():
            violations.append(
                Violation("no-at-main", entry, 0, "Required main.swift entry point is missing.")
            )
    return violations


def rule_only_launchscreen_storyboard(ctx: RepoContext) -> list[Violation]:
    violations: list[Violation] = []
    allowed = "MuseAmp/Resources/LaunchScreen.storyboard"
    for dirpath, dirnames, filenames in os.walk(ctx.root):
        dirnames[:] = sorted(d for d in dirnames if d not in EXCLUDE_DIRS)
        for fn in sorted(filenames):
            if not fn.endswith(".storyboard"):
                continue
            rel_p = ctx.rel(Path(dirpath) / fn)
            if rel_p != allowed:
                violations.append(
                    Violation(
                        "only-launchscreen-storyboard",
                        rel_p,
                        0,
                        f"Only `{allowed}` is permitted.",
                    )
                )
    return violations


def rule_info_plist_document_types(ctx: RepoContext) -> list[Violation]:
    rel_p = "MuseAmp/Resources/Info.plist"
    plist_path = ctx.root / rel_p
    if not plist_path.is_file():
        return []
    try:
        data = plistlib.loads(plist_path.read_bytes())
    except Exception as exc:
        return [Violation("info-plist-document-types", rel_p, 0, f"Invalid plist: {exc}")]

    seen: set[str] = set()
    violations: list[Violation] = []
    for doc in data.get("CFBundleDocumentTypes", []) or []:
        if not isinstance(doc, dict):
            continue
        for uti in doc.get("LSItemContentTypes", []) or []:
            seen.add(uti)
            if uti not in ALLOWED_DOCUMENT_TYPES:
                violations.append(
                    Violation(
                        "info-plist-document-types",
                        rel_p,
                        0,
                        f"Unexpected LSItemContentTypes entry `{uti}`; "
                        f"allowed: {sorted(ALLOWED_DOCUMENT_TYPES)}.",
                    )
                )
    if REQUIRED_DOCUMENT_TYPE not in seen:
        violations.append(
            Violation(
                "info-plist-document-types",
                rel_p,
                0,
                f"Missing required LSItemContentTypes entry `{REQUIRED_DOCUMENT_TYPE}`.",
            )
        )
    return violations


def rule_no_phantom_interfacekit(ctx: RepoContext) -> list[Violation]:
    scan_paths: list[str] = [*PHANTOM_SCAN_PATHS, "AGENTS.md"]
    skip = frozenset({SELF_REL_PATH, "CLAUDE.md"})

    violations: list[Violation] = []
    for rel_p in ctx.iter_text_files(scan_paths, skip_rel_files=skip):
        content = read_text_if_nonbinary(ctx.root / rel_p)
        if content is None or PHANTOM_PACKAGE_NAME not in content:
            continue
        for idx, line in enumerate(content.splitlines(), 1):
            if PHANTOM_PACKAGE_NAME in line:
                violations.append(
                    Violation(
                        "no-phantom-interfacekit",
                        rel_p,
                        idx,
                        f"Reference to removed package `{PHANTOM_PACKAGE_NAME}`.",
                    )
                )
    return violations


def rule_symlinks_valid(ctx: RepoContext) -> list[Violation]:
    violations: list[Violation] = []

    tv_dir = ctx.root / "MuseAmpTV"
    if tv_dir.is_dir():
        for dirpath, dirnames, filenames in os.walk(tv_dir):
            dirnames[:] = sorted(d for d in dirnames if d not in EXCLUDE_DIRS)
            for fn in sorted(filenames):
                fp = Path(dirpath) / fn
                if not fp.is_symlink():
                    continue
                rel_p = ctx.rel(fp)
                raw_target = os.readlink(fp)
                if os.path.isabs(raw_target):
                    violations.append(
                        Violation(
                            "symlinks-valid",
                            rel_p,
                            0,
                            f"Symlink must be relative (got `{raw_target}`).",
                        )
                    )
                    continue
                try:
                    resolved = fp.resolve(strict=True)
                except OSError:
                    violations.append(
                        Violation(
                            "symlinks-valid",
                            rel_p,
                            0,
                            f"Broken symlink -> `{raw_target}`.",
                        )
                    )
                    continue
                try:
                    resolved.relative_to(ctx.root)
                except ValueError:
                    violations.append(
                        Violation(
                            "symlinks-valid",
                            rel_p,
                            0,
                            f"Symlink resolves outside repository: `{raw_target}`.",
                        )
                    )

        tv_ext = tv_dir / "Extension"
        ios_ext = (ctx.root / "MuseAmp" / "Extension").resolve()
        if tv_ext.is_dir():
            for entry in sorted(tv_ext.iterdir()):
                rel_p = ctx.rel(entry)
                if not entry.is_symlink():
                    violations.append(
                        Violation(
                            "symlinks-valid",
                            rel_p,
                            0,
                            "MuseAmpTV/Extension/ may contain only symlinks to MuseAmp/Extension/.",
                        )
                    )
                    continue
                try:
                    resolved = entry.resolve(strict=True)
                    resolved.relative_to(ios_ext)
                except (OSError, ValueError):
                    if entry.exists():
                        violations.append(
                            Violation(
                                "symlinks-valid",
                                rel_p,
                                0,
                                "MuseAmpTV/Extension/ symlink must resolve into MuseAmp/Extension/.",
                            )
                        )

        ios_backend_names = {
            Path(p).name for p in ctx.swift_files("MuseAmp/Backend")
        }
        for rel_p in ctx.swift_files("MuseAmpTV/Backend"):
            name = Path(rel_p).name
            if name in ios_backend_names:
                violations.append(
                    Violation(
                        "symlinks-valid",
                        rel_p,
                        0,
                        f"Regular file `{name}` duplicates a MuseAmp/Backend/ file; "
                        "use a relative symlink instead.",
                    )
                )

    claude = ctx.root / "CLAUDE.md"
    agents = ctx.root / "AGENTS.md"
    if agents.is_file() or claude.is_symlink() or claude.exists():
        if not claude.is_symlink():
            violations.append(
                Violation(
                    "symlinks-valid",
                    "CLAUDE.md",
                    0,
                    "CLAUDE.md must be a relative symlink to AGENTS.md.",
                )
            )
        else:
            raw_target = os.readlink(claude)
            if raw_target != "AGENTS.md" or not agents.is_file():
                violations.append(
                    Violation(
                        "symlinks-valid",
                        "CLAUDE.md",
                        0,
                        f"CLAUDE.md must symlink to `AGENTS.md` (got `{raw_target}`).",
                    )
                )

    return violations


def rule_extension_naming(ctx: RepoContext) -> list[Violation]:
    violations: list[Violation] = []
    ext_dir = ctx.root / "MuseAmp" / "Extension"
    if not ext_dir.is_dir():
        return violations
    for entry in sorted(ext_dir.iterdir()):
        if entry.is_symlink() or not entry.name.endswith(".swift"):
            continue
        if not EXTENSION_FILE_RE.match(entry.name):
            violations.append(
                Violation(
                    "extension-naming",
                    ctx.rel(entry),
                    0,
                    "Files in MuseAmp/Extension/ must be named `Extension+<TypeName>.swift`.",
                )
            )
    return violations


def rule_backend_subdomain_layout(ctx: RepoContext) -> list[Violation]:
    violations: list[Violation] = []
    for rel_dir in ("MuseAmp/Backend", "MuseAmpTV/Backend"):
        base = ctx.root / rel_dir
        if not base.is_dir():
            continue
        for entry in sorted(base.iterdir()):
            if entry.is_file() and entry.name.endswith(".swift"):
                violations.append(
                    Violation(
                        "backend-subdomain-layout",
                        ctx.rel(entry),
                        0,
                        f"Place backend Swift files in a subdomain folder under `{rel_dir}/`.",
                    )
                )
    return violations


def rule_no_feature_singletons(ctx: RepoContext) -> list[Violation]:
    return check_regex_on_swift(
        ctx,
        "no-feature-singletons",
        ctx.swift_files(*APP_TARGETS),
        re.compile(r"\bstatic\s+(?:let|var)\s+shared\b"),
        "Do not introduce `static let/var shared` singletons; thread dependencies via AppEnvironment.",
    )


def rule_no_filemanager_injection(ctx: RepoContext) -> list[Violation]:
    # Matches property or parameter type annotations typed `FileManager` (or
    # `FileManager?` / `Optional<FileManager>`), while ignoring value uses such
    # as `artworkURL: FileManager.default.fileExists(...)` or nested types like
    # `FileManager.SearchPathDirectory` via `(?!\.)`.
    pattern = re.compile(
        r":\s*(?:(?:inout|sending|consuming|borrowing|@escaping|@autoclosure|"
        r"weak|unowned(?:\([^)]*\))?)\s+)*"
        r"(?:Optional<\s*)?(?:Foundation\.)?FileManager\b(?!\.)"
        r"\s*[?!>]*\s*(?=[,)=}\n;]|$)"
    )
    return check_regex_on_swift(
        ctx,
        "no-filemanager-injection",
        ctx.swift_files(*APP_TARGETS),
        pattern,
        "Do not store or pass FileManager; use FileManager.default directly.",
    )


def rule_no_single_anycancellable(ctx: RepoContext) -> list[Violation]:
    pattern = re.compile(
        r"\b(?:let|var)\s+[A-Za-z_]\w*\s*:\s*(?:Optional<\s*)?AnyCancellable\b\s*\??"
    )
    return check_regex_on_swift(
        ctx,
        "no-single-anycancellable",
        ctx.swift_files(*APP_TARGETS),
        pattern,
        "Store Combine subscriptions in `Set<AnyCancellable>`, not individual AnyCancellable properties.",
    )


def rule_no_combine_notification_publisher(ctx: RepoContext) -> list[Violation]:
    return check_regex_on_swift(
        ctx,
        "no-combine-notification-publisher",
        ctx.swift_files(*APP_TARGETS),
        re.compile(r"\bNotificationCenter\.default\.publisher\s*\(\s*for\s*:"),
        "Observe notifications with NotificationCenter.default instead of Combine `.publisher(for:)`.",
    )


def rule_no_combine_debounce(ctx: RepoContext) -> list[Violation]:
    return check_regex_on_swift(
        ctx,
        "no-combine-debounce",
        ctx.swift_files(*APP_TARGETS),
        re.compile(r"\.debounce\s*\("),
        "Do not use Combine `.debounce(`; use `Task.sleep` with a cancellable task.",
    )


def _iter_sink_calls(code: str) -> Iterable[tuple[int, int, list[tuple[int, int]]]]:
    """Yield `(sink_start, call_end, [(brace_open, brace_close), ...])`."""
    sink_re = re.compile(r"(?<!\.)\.sink\b")
    for m in sink_re.finditer(code):
        closures: list[tuple[int, int]] = []
        pos = skip_ws(code, m.end())
        if pos < len(code) and code[pos] == "(":
            close_p = find_matching(code, pos, "(", ")")
            if close_p == -1:
                continue
            # Collect top-level closures passed as arguments (e.g. receiveCompletion).
            i = pos + 1
            while i < close_p:
                if code[i] == "{":
                    close_b = find_matching(code, i, "{", "}")
                    if close_b == -1 or close_b > close_p:
                        break
                    closures.append((i, close_b))
                    i = close_b + 1
                    continue
                i += 1
            pos = skip_ws(code, close_p + 1)
        # Trailing closure(s) (including `receiveValue: { ... }`).
        if pos < len(code) and code[pos] == "{":
            close_b = find_matching(code, pos, "{", "}")
            if close_b == -1:
                continue
            closures.append((pos, close_b))
            pos = close_b + 1
            while True:
                nxt = skip_ws(code, pos)
                lbl = re.match(r"receiveValue\s*:\s*\{", code[nxt:])
                if not lbl:
                    break
                open_b = nxt + lbl.end() - 1
                close_b2 = find_matching(code, open_b, "{", "}")
                if close_b2 == -1:
                    break
                closures.append((open_b, close_b2))
                pos = close_b2 + 1
        elif not closures:
            continue
        yield m.start(), pos, closures


def _closure_has_weak_or_unowned_self(code: str, open_b: int, close_b: int) -> bool:
    pos = skip_ws(code, open_b + 1)
    if pos >= close_b or code[pos] != "[":
        return False
    close_sq = find_matching(code, pos, "[", "]")
    if close_sq == -1 or close_sq > close_b:
        return False
    capture = code[pos + 1 : close_sq]
    return bool(
        re.search(
            r"\b(?:weak|unowned(?:\s*\(\s*(?:safe|unsafe)\s*\))?)\s+self\b",
            capture,
        )
    )


def rule_sink_weak_self(ctx: RepoContext) -> list[Violation]:
    self_ref_re = re.compile(r"(?<!\.)\bself\b")
    violations: list[Violation] = []
    for rel_path in ctx.swift_files(*APP_TARGETS):
        st = ctx.swift(rel_path)
        for _start, _end, closures in _iter_sink_calls(st.code_only):
            for open_b, close_b in closures:
                body = st.code_only[open_b + 1 : close_b]
                if not self_ref_re.search(body):
                    continue
                if not _closure_has_weak_or_unowned_self(st.code_only, open_b, close_b):
                    violations.append(
                        Violation(
                            "sink-weak-self",
                            rel_path,
                            st.line_of(open_b),
                            "`.sink` closure referencing `self` must capture `[weak self]` or `[unowned self]`.",
                        )
                    )
    return violations


def rule_sink_store_in_cancellables(ctx: RepoContext) -> list[Violation]:
    store_re = re.compile(r"\.store\s*\(\s*in\s*:\s*&")
    violations: list[Violation] = []
    for rel_path in ctx.swift_files(*APP_TARGETS):
        st = ctx.swift(rel_path)
        for start, end, _closures in _iter_sink_calls(st.code_only):
            tail = st.code_only[skip_ws(st.code_only, end) : end + 80]
            if not store_re.match(tail):
                violations.append(
                    Violation(
                        "sink-store-in-cancellables",
                        rel_path,
                        st.line_of(start),
                        "Store `.sink` subscription with `.store(in: &cancellables)`.",
                    )
                )
    return violations


def rule_no_reload_items(ctx: RepoContext) -> list[Violation]:
    return check_regex_on_swift(
        ctx,
        "no-reload-items",
        ctx.swift_files(*APP_TARGETS),
        re.compile(r"\.reloadItems\s*\("),
        "Use `snapshot.reconfigureItems(...)` instead of `.reloadItems(...)`.",
    )


def rule_no_deferred_menu_cached(ctx: RepoContext) -> list[Violation]:
    return check_regex_on_swift(
        ctx,
        "no-deferred-menu-cached",
        ctx.swift_files(*APP_TARGETS),
        re.compile(r"\bUIDeferredMenuElement\s*[({]"),
        "Use `UIDeferredMenuElement.uncached { ... }` instead of cached `UIDeferredMenuElement`.",
    )


TARGETED_PREVIEW_HELPER = "MuseAmp/Backend/Menus/MenuPreview.swift"


def rule_targeted_preview_in_helper(ctx: RepoContext) -> list[Violation]:
    # UITargetedPreview raises when its view has left the window, which is
    # what a fold or size-class change does to an open menu's row. The
    # helper checks for that once for every list.
    return check_regex_on_swift(
        ctx,
        "targeted-preview-in-helper",
        ctx.swift_files(*APP_TARGETS),
        re.compile(r"\bUITargetedPreview\s*(?:\.\s*init\s*)?\("),
        "Build context menu previews with `MenuPreview.targetedPreview`, "
        "which returns nil for a view that is no longer in a window.",
        exempt=frozenset({TARGETED_PREVIEW_HELPER}),
    )


MENUS_DIR = "MuseAmp/Backend/Menus/"
MENU_HOST = "MuseAmp/Backend/Menus/MenuHost.swift"

# Call sites from before the menu core, with exactly how many each file
# keeps. Every later phase moves screens to `MenuHost` and lowers or removes
# their entries; nothing may be added, and an entry above its file's count
# fails until it is lowered.
MENUS_THROUGH_HOST_ALLOWLIST: dict[str, tuple[int, str]] = {
    "MuseAmp/Interface/Browse/Albums/SongLibraryViewController+Table.swift": (3, "album rows; phase 3"),
    "MuseAmp/Interface/Browse/Artists/ArtistsViewController.swift": (1, "artist rows; phase 3"),
    "MuseAmp/Interface/Browse/Support/AlbumShelfCell.swift": (1, "shelf covers; phase 3"),
    "MuseAmp/Interface/NowPlaying/LyricTimeline/LyricTimelineView+Delegate.swift": (1, "lyric lines keep their own menu (plan 4.4)"),
    "MuseAmp/Interface/Playlist/PlaylistDetailViewController+Table.swift": (1, "playlist page drag; phase 5"),
    "MuseAmp/Interface/Playlist/PlaylistViewController+Table.swift": (1, "playlist rows; phase 3"),
    "MuseAmp/Interface/Root/SidebarViewController.swift": (1, "sidebar playlist rows; phase 3"),
    "MuseAmp/Interface/Search/SearchViewController+Table.swift": (4, "album, artist and playlist rows (phase 3); history (phase 4)"),
}

BAR_MENU_THROUGH_HOST_ALLOWLIST: dict[str, tuple[int, str]] = {
    "MuseAmp/Interface/Browse/AlbumDetail/AlbumDetailViewController.swift": (2, "album page \u2026; phase 4"),
    "MuseAmp/Interface/Browse/ArtistDetail/ArtistDetailViewController.swift": (3, "artist page \u2026; phase 4"),
    "MuseAmp/Interface/Browse/Downloads/DownloadsViewController.swift": (1, "Downloads \u2026; phase 4"),
    "MuseAmp/Interface/Browse/Support/LibraryListViewController.swift": (2, "list and Select mode \u2026; phase 4"),
    "MuseAmp/Interface/Common/MediaHeaderCell.swift": (1, "header artist links; phase 3"),
    "MuseAmp/Interface/NowPlaying/Components/TransportView/NowPlayingCompactTransportView.swift": (
        1,
        "shows the host's playing-song menu",
    ),
    "MuseAmp/Interface/NowPlaying/Components/TransportView/NowPlayingRelaxedTransportView.swift": (
        1,
        "shows the host's playing-song menu",
    ),
    "MuseAmp/Interface/NowPlaying/Components/TransportView/NowPlayingTransportView.swift": (
        1,
        "shows the host's playing-song menu",
    ),
    "MuseAmp/Interface/Playlist/PlaylistDetailViewController+Menu.swift": (1, "playlist page \u2026; phase 4"),
    "MuseAmp/Interface/Playlist/PlaylistViewController.swift": (1, "Playlists +; phase 4"),
    "MuseAmp/Interface/Settings/ConfigurableInfoView.swift": (1, "settings value copy, not a media menu"),
    "MuseAmp/Interface/Settings/LogViewerController.swift": (1, "log viewer, not a media menu"),
    "MuseAmp/Interface/Sync/SyncContentPickerViewController.swift": (1, "sync picker, not a media menu"),
    "MuseAmpTV/Interface/Pairing/TVQRPairingView.swift": (2, "tvOS pairing device picker, not a media menu"),
}


def rule_menus_through_host(ctx: RepoContext) -> list[Violation]:
    # Menus, swipes and drags are built from the catalogue by `MenuHost`,
    # so an action has one name, symbol and confirmation everywhere.
    files = [f for f in ctx.swift_files(*APP_TARGETS) if not f.startswith(MENUS_DIR)]
    return check_regex_on_swift(
        ctx,
        "menus-through-host",
        files,
        re.compile(
            r"\b(?:UIContextMenuConfiguration|UISwipeActionsConfiguration|UIContextualAction|UIDragItem)"
            r"\s*(?:\.\s*init\s*)?\("
        ),
        "Build context menus, swipe actions and drag items through `MenuHost` "
        "(MuseAmp/Backend/Menus/), from the menu catalogue.",
        allowlist=MENUS_THROUGH_HOST_ALLOWLIST,
        exact_allowlist=True,
    )


def rule_bar_menu_through_host(ctx: RepoContext) -> list[Violation]:
    # A page's "…" is `MenuHost.pageButton`: titled, deferred, created once.
    # Any other button shows a menu the host made (`buttonMenu`), handed in;
    # a `.menu =` built on the spot is the eager menu the host replaces.
    return check_regex_on_swift(
        ctx,
        "bar-menu-through-host",
        ctx.swift_files(*APP_TARGETS),
        re.compile(
            r"\bUIBarButtonItem\s*(?:\.\s*init\s*)?\("
            r"(?:[^()]|\((?:[^()]|\([^()]*\))*\))*?\bmenu\s*:"
            r"|\.menu\s*=(?!=)"
        ),
        "Give a bar button or button its menu through `MenuHost` "
        "(`pageButton`, `buttonMenu`).",
        exempt=frozenset({MENU_HOST}),
        allowlist=BAR_MENU_THROUGH_HOST_ALLOWLIST,
        exact_allowlist=True,
    )


def rule_present_from_topmost(ctx: RepoContext) -> list[Violation]:
    # A presenter or coordinator is handed a controller, often the root,
    # that may already present a sheet. UIKit then refuses the second
    # presentation and only logs it, so the alert or picker never shows.
    return check_regex_on_swift(
        ctx,
        "present-from-topmost",
        ctx.swift_files(*APP_TARGETS),
        re.compile(
            r"\b(?:viewController|presenter|presentingViewController)\??\.present\(\s*[A-Za-z_][\w.]*\s*,\s*animated:"
        ),
        "Present on a handed-in controller with `.presentOnTop(_:animated:)`, "
        "so a sheet that is already up does not swallow the presentation.",
    )


def rule_notification_namespace(ctx: RepoContext) -> list[Violation]:
    pat = re.compile(r"\bNotification\.Name\s*\(\s*(?:rawValue\s*:\s*)?")
    violations: list[Violation] = []
    for rel_path in ctx.swift_files(*APP_TARGETS):
        st = ctx.swift(rel_path)
        for m in pat.finditer(st.no_comments):
            parsed = parse_static_swift_string(st.no_comments, m.end())
            if parsed is None:
                continue
            value, _end = parsed
            if not value.startswith("amusic."):
                violations.append(
                    Violation(
                        "notification-namespace",
                        rel_path,
                        st.line_of(m.start()),
                        f'Notification.Name("{value}") must start with `"amusic."`.',
                    )
                )
    return violations


def rule_notification_name_nonisolated(ctx: RepoContext) -> list[Violation]:
    # Under Swift 6 default @MainActor isolation, `Notification.Name` constants
    # referenced from `deinit` (e.g. `removeObserver`) must be `nonisolated`.
    pat = re.compile(
        r"(?:^|[;{}])(?P<prefix>[^\n;{}]*)\bstatic\s+let\s+(?P<name>\w+)\s*"
        r"(?:"
        r"(?::\s*(?:Foundation\.)?Notification\.Name\s*)?=\s*(?:Foundation\.)?Notification\.Name(?:\.init)?\s*\("
        r"|:\s*(?:Foundation\.)?Notification\.Name\s*=\s*\.init\s*\("
        r")",
        re.M,
    )
    violations: list[Violation] = []
    for rel_path in ctx.swift_files(*APP_TARGETS):
        st = ctx.swift(rel_path)
        for m in pat.finditer(st.code_only):
            prefix = m.group("prefix")
            if re.search(r"\bnonisolated\b", prefix):
                continue
            violations.append(
                Violation(
                    "notification-name-nonisolated",
                    rel_path,
                    st.line_of(m.start("name")),
                    f"Mark `Notification.Name.{m.group('name')}` as `nonisolated static let` so `deinit` and nonisolated callers can reference it.",
                )
            )
    return violations


def rule_table_cell_inherits_tablebasecell(ctx: RepoContext) -> list[Violation]:
    pat = re.compile(r"\bclass\s+(?P<name>\w+)\s*(?:<[^>]*>\s*)?:\s*(?:UIKit\.)?UITableViewCell\b")
    exempt = frozenset({"MuseAmp/Interface/Common/TableBaseCell.swift"})
    # Pre-existing multi-select editing cell left on UITableViewCell pending
    # visual check of editing checkmark tint on TableBaseCell.
    caps = {
        "MuseAmp/Interface/NowPlaying/LyricSheet/LyricSelectionSheetViewController.swift": 1,
    }
    violations: list[Violation] = []
    for rel_path in ctx.swift_files("MuseAmp/Interface"):
        if rel_path in exempt:
            continue
        st = ctx.swift(rel_path)
        matches = list(pat.finditer(st.code_only))
        cap = caps.get(rel_path, 0)
        if len(matches) <= cap:
            continue
        for m in matches[cap:]:
            violations.append(
                Violation(
                    "table-cell-inherits-tablebasecell",
                    rel_path,
                    st.line_of(m.start("name")),
                    f"Cell `{m.group('name')}` should subclass `TableBaseCell` instead of `UITableViewCell` directly.",
                )
            )
    return violations


def rule_notification_userinfo_keys(ctx: RepoContext) -> list[Violation]:
    post_re = re.compile(r"\bNotificationCenter\.default\.post\s*\(")
    raw_key_re = re.compile(r'(?:^|[,\[])\s*"[^"]+"\s*:')
    violations: list[Violation] = []
    for rel_path in ctx.swift_files(*APP_TARGETS):
        st = ctx.swift(rel_path)
        for m in post_re.finditer(st.code_only):
            open_p = st.code_only.find("(", m.start())
            close_p = find_matching(st.code_only, open_p, "(", ")")
            if close_p == -1:
                continue
            args_code = st.code_only[open_p + 1 : close_p]
            ui = re.search(r"\buserInfo\s*:\s*\[", args_code)
            if not ui:
                continue
            dict_open = open_p + 1 + ui.end() - 1
            dict_close = find_matching(st.code_only, dict_open, "[", "]")
            if dict_close == -1:
                continue
            dict_text = st.no_comments[dict_open : dict_close + 1]
            if raw_key_re.search(dict_text):
                violations.append(
                    Violation(
                        "notification-userinfo-keys",
                        rel_path,
                        st.line_of(dict_open),
                        "Use `AppNotificationUserInfoKey` instead of raw string keys in notification userInfo.",
                    )
                )
    return violations


def rule_package_localized_bundle(ctx: RepoContext) -> list[Violation]:
    loc_re = re.compile(r"\bString\s*\(\s*localized\s*:")
    bundle_re = re.compile(r"\bbundle\s*:\s*\.module\b")
    violations: list[Violation] = []
    for rel_path in ctx.swift_files(*PACKAGE_SOURCE_DIRS):
        st = ctx.swift(rel_path)
        for m in loc_re.finditer(st.code_only):
            open_p = st.code_only.find("(", m.start())
            close_p = find_matching(st.code_only, open_p, "(", ")")
            if close_p == -1:
                continue
            call = st.code_only[open_p : close_p + 1]
            if not bundle_re.search(call):
                violations.append(
                    Violation(
                        "package-localized-bundle",
                        rel_path,
                        st.line_of(m.start()),
                        "Package `String(localized:)` must pass `bundle: .module`.",
                    )
                )
    return violations


def _format_specifiers(text: str) -> Counter[str]:
    counts: Counter[str] = Counter()
    for m in FORMAT_SPEC_RE.finditer(text):
        token = m.group(0)
        if token == "%%":
            continue
        pos_prefix = m.group(1) or ""
        normalized = "%" + token[1 + len(pos_prefix) :]
        counts[normalized] += 1
    return counts


def rule_xcstrings_parity(ctx: RepoContext) -> list[Violation]:
    violations: list[Violation] = []
    loc_re = re.compile(r"\bString\s*\(\s*localized\s*:")
    custom_table_re = re.compile(r"\btable\s*:\s*(?!nil\b)")

    # 1. Verify static non-interpolated String(localized:) literals exist in
    #    their owning target's Localizable.xcstrings (non-symlink files only, so
    #    MuseAmpTV symlinks pointing into MuseAmp/ are not misattributed).
    for _target_name, src_dirs, xc_rel in LOCALIZATION_TARGETS:
        xc_path = ctx.root / xc_rel
        files = ctx.swift_files(*src_dirs)
        if not files:
            continue
        keys: set[str] | None = None
        if xc_path.is_file():
            try:
                doc = json.loads(xc_path.read_text(encoding="utf-8"))
                strings = doc.get("strings")
                if isinstance(strings, dict):
                    keys = set(strings.keys())
                else:
                    violations.append(
                        Violation(
                            "xcstrings-parity",
                            xc_rel,
                            0,
                            "Missing or malformed `strings` object.",
                        )
                    )
                    continue
            except json.JSONDecodeError as exc:
                violations.append(
                    Violation("xcstrings-parity", xc_rel, 0, f"Invalid JSON: {exc}")
                )
                continue

        for rel_path in files:
            st = ctx.swift(rel_path)
            for m in loc_re.finditer(st.code_only):
                open_p = st.code_only.find("(", m.start())
                close_p = find_matching(st.code_only, open_p, "(", ")")
                if close_p == -1:
                    continue
                if custom_table_re.search(st.code_only[open_p:close_p]):
                    continue
                arg_start = skip_ws(st.no_comments, m.end())
                parsed = parse_static_swift_string(st.no_comments, arg_start)
                if parsed is None:
                    continue
                literal, _end = parsed
                if keys is None:
                    violations.append(
                        Violation(
                            "xcstrings-parity",
                            rel_path,
                            st.line_of(m.start()),
                            f"Missing `{xc_rel}` for localized string {literal!r}.",
                        )
                    )
                elif literal not in keys:
                    violations.append(
                        Violation(
                            "xcstrings-parity",
                            rel_path,
                            st.line_of(m.start()),
                            f"Localized key {literal!r} is missing from `{xc_rel}`.",
                        )
                    )

    # 2. Verify format-specifier multiset parity between sourceLanguage and all
    #    other locales (accounting for positional reordering like %1$@ vs %@).
    for dirpath, dirnames, filenames in os.walk(ctx.root):
        dirnames[:] = sorted(d for d in dirnames if d not in EXCLUDE_DIRS)
        if "Localizable.xcstrings" not in filenames:
            continue
        xc_path = Path(dirpath) / "Localizable.xcstrings"
        if xc_path.is_symlink():
            continue
        xc_rel = ctx.rel(xc_path)
        try:
            doc = json.loads(xc_path.read_text(encoding="utf-8"))
        except json.JSONDecodeError:
            continue
        strings = doc.get("strings")
        if not isinstance(strings, dict):
            continue
        src_lang = doc.get("sourceLanguage") or "en"
        for key, entry in strings.items():
            if not isinstance(entry, dict):
                continue
            locs = entry.get("localizations")
            if not isinstance(locs, dict):
                continue
            src_unit = (locs.get(src_lang) or {}).get("stringUnit")
            if not isinstance(src_unit, dict) or not isinstance(src_unit.get("value"), str):
                continue
            src_specs = _format_specifiers(src_unit["value"])
            for lang, loc_obj in sorted(locs.items()):
                if lang == src_lang or not isinstance(loc_obj, dict):
                    continue
                unit = loc_obj.get("stringUnit")
                if not isinstance(unit, dict) or not isinstance(unit.get("value"), str):
                    continue
                lang_specs = _format_specifiers(unit["value"])
                if lang_specs != src_specs:
                    violations.append(
                        Violation(
                            "xcstrings-parity",
                            xc_rel,
                            0,
                            f"Key {key!r} format specifiers mismatch between "
                            f"{src_lang} ({dict(src_specs)}) and {lang} ({dict(lang_specs)}).",
                        )
                    )

    return violations


def rule_no_unlocalized_ui_string(ctx: RepoContext) -> list[Violation]:
    pat = re.compile(
        r"(?:\bUI(?:Action|Menu)\s*\(\s*title\s*:\s*|(?:\.title|\.text|\.placeholder)\s*=\s*)"
    )
    word_re = re.compile(r"[A-Za-z]{2,}")
    files = ctx.swift_files(
        "MuseAmp/Interface", "MuseAmp/Backend/MenuProviders", "MuseAmpTV/Interface"
    )
    violations: list[Violation] = []
    for rel_path in files:
        st = ctx.swift(rel_path)
        hits: list[tuple[int, str]] = []
        for m in pat.finditer(st.no_comments):
            parsed = parse_static_swift_string(st.no_comments, m.end())
            if parsed is None:
                continue
            value, _end = parsed
            if word_re.search(value):
                hits.append((st.line_of(m.start()), value))
        if not hits:
            continue
        if rel_path in UNLOCALIZED_UI_STRING_ALLOWLIST:
            max_count, _reason = UNLOCALIZED_UI_STRING_ALLOWLIST[rel_path]
            if len(hits) <= max_count:
                continue
        for line_no, value in hits:
            violations.append(
                Violation(
                    "no-unlocalized-ui-string",
                    rel_path,
                    line_no,
                    f"Wrap user-facing string {value!r} in `String(localized:)`.",
                )
            )
    return violations


def rule_additional_licenses_single_source(ctx: RepoContext) -> list[Violation]:
    violations: list[Violation] = []
    base = ctx.root / "Resources" / "AdditionalLicenses"
    if not base.is_dir():
        return violations
    for subdir in sorted(base.iterdir()):
        if not subdir.is_dir():
            continue
        matches = sorted(
            p.name
            for p in subdir.iterdir()
            if p.is_file() and (p.name.startswith("LICENSE") or p.name.startswith("COPYING"))
        )
        if len(matches) > 1:
            violations.append(
                Violation(
                    "additional-licenses-single-source",
                    ctx.rel(subdir),
                    0,
                    f"Expected at most one LICENSE*/COPYING* file, found {matches}.",
                )
            )
    return violations


ALERT_HELPER_PATH = "MuseAmp/Extension/Extension+UIAlertController.swift"


def rule_alert_actions_through_helper(ctx: RepoContext) -> list[Violation]:
    return check_regex_on_swift(
        ctx,
        "alert-actions-through-helper",
        ctx.swift_files("MuseAmp"),
        re.compile(r"\bUIAlertAction\s*\("),
        "Add alert actions with `addAction(title:style:isPreferred:handler:)` from "
        "Extension+UIAlertController.swift, so handlers run after the alert is gone.",
        exempt=frozenset({ALERT_HELPER_PATH}),
    )


def rule_alert_preferred_action(ctx: RepoContext) -> list[Violation]:
    alert_re = re.compile(r"\bUIAlertController\s*\(")
    preferred_re = re.compile(r"\bisPreferred\s*:\s*true\b|\.preferredAction\s*=")
    violations: list[Violation] = []
    for rel_path in ctx.swift_files("MuseAmp"):
        if rel_path == ALERT_HELPER_PATH:
            continue
        st = ctx.swift(rel_path)
        alerts = list(alert_re.finditer(st.code_only))
        if not alerts:
            continue
        preferred = list(preferred_re.finditer(st.code_only))
        if len(preferred) >= len(alerts):
            continue
        violations.append(
            Violation(
                "alert-preferred-action",
                rel_path,
                st.line_of(alerts[len(preferred)].start()),
                "Every UIAlertController needs a preferred action (`isPreferred: true`): "
                "the main action, or the only one.",
            )
        )
    return violations


def _function_body_spans(code: str) -> list[tuple[int, int]]:
    """Return `(open_brace, close_brace)` spans for func/init/deinit/subscript/accessor bodies."""
    kw_re = re.compile(r"\b(?:func|init|deinit|subscript|get|set|willSet|didSet)\b")
    stop_kw_re = re.compile(
        r"\b(?:func|init|deinit|subscript|var|let|case|enum|struct|class|"
        r"actor|protocol|extension|typealias|import|@)\b"
    )
    spans: list[tuple[int, int]] = []
    n = len(code)
    for m in kw_re.finditer(code):
        # Ignore member accesses like `.get` or `.set` or `.init(`.
        if m.start() > 0 and code[m.start() - 1] == ".":
            continue
        i = m.end()
        paren = 0
        bracket = 0
        while i < n:
            ch = code[i]
            if ch == "(":
                paren += 1
            elif ch == ")":
                paren = max(0, paren - 1)
            elif ch == "[":
                bracket += 1
            elif ch == "]":
                bracket = max(0, bracket - 1)
            elif paren == 0 and bracket == 0:
                if ch == "{":
                    close_b = find_matching(code, i, "{", "}")
                    if close_b != -1:
                        spans.append((i, close_b))
                    break
                if ch in ("}", ";", "="):
                    break
                if ch.isalpha() or ch == "_":
                    sm = stop_kw_re.match(code, i)
                    if sm and (i == 0 or not (code[i - 1].isalnum() or code[i - 1] == "_")):
                        break
            i += 1
    return spans


def _is_inside_ios_if(no_comments: str, line_no: int) -> bool:
    stack: list[bool] = []
    for idx, raw_line in enumerate(no_comments.splitlines(), 1):
        stripped = raw_line.strip()
        if idx == line_no:
            return any(stack)
        if stripped.startswith("#if "):
            stack.append("os(iOS)" in stripped)
        elif stripped.startswith("#elseif "):
            if stack:
                stack[-1] = "os(iOS)" in stripped
        elif stripped.startswith("#else"):
            if stack:
                stack[-1] = False
        elif stripped.startswith("#endif"):
            if stack:
                stack.pop()
    return False


def rule_haptic_generator_stored(ctx: RepoContext) -> list[Violation]:
    gen_re = re.compile(r"\bUIImpactFeedbackGenerator\s*\(")
    tv_targets = ctx.tv_symlink_targets
    violations: list[Violation] = []
    for rel_path in ctx.swift_files(*APP_TARGETS):
        st = ctx.swift(rel_path)
        matches = list(gen_re.finditer(st.code_only))
        if not matches:
            continue
        spans = _function_body_spans(st.code_only)
        shared_with_tv = rel_path.startswith("MuseAmpTV/") or rel_path in tv_targets
        for m in matches:
            pos = m.start()
            line_no = st.line_of(pos)
            if any(lo < pos < hi for lo, hi in spans):
                violations.append(
                    Violation(
                        "haptic-generator-stored",
                        rel_path,
                        line_no,
                        "Store UIImpactFeedbackGenerator as an instance property instead of creating it inside a function.",
                    )
                )
            elif shared_with_tv and not _is_inside_ios_if(st.no_comments, line_no):
                violations.append(
                    Violation(
                        "haptic-generator-stored",
                        rel_path,
                        line_no,
                        "Gate UIImpactFeedbackGenerator with `#if os(iOS)` in files compiled into MuseAmpTV.",
                    )
                )
    return violations


def rule_no_new_manual_datasource(ctx: RepoContext) -> list[Violation]:
    return check_regex_on_swift(
        ctx,
        "no-new-manual-datasource",
        ctx.swift_files(*APP_TARGETS),
        re.compile(r"\bUI(?:Table|Collection)ViewDataSource\b"),
        "Use UITableViewDiffableDataSource / UICollectionViewDiffableDataSource instead of manual data sources.",
        allowlist=MANUAL_DATASOURCE_ALLOWLIST,
    )


def rule_no_new_direct_userdefaults(ctx: RepoContext) -> list[Violation]:
    return check_regex_on_swift(
        ctx,
        "no-new-direct-userdefaults",
        ctx.swift_files(*APP_TARGETS),
        re.compile(r"\bUserDefaults\b"),
        "Route persisted settings through AppPreferences / ConfigurableKit instead of UserDefaults.",
        exempt=frozenset({"MuseAmp/Application/AppPreferences.swift"}),
        allowlist=USERDEFAULTS_ALLOWLIST,
    )


def rule_no_raw_urlsession_in_ui(ctx: RepoContext) -> list[Violation]:
    return check_regex_on_swift(
        ctx,
        "no-raw-urlsession-in-ui",
        ctx.swift_files(*UI_TARGETS),
        re.compile(r"\bURLSession\b"),
        "Do not call URLSession directly from Interface/; route requests through APIClient.",
    )


def rule_no_subsonic_service_outside_api(ctx: RepoContext) -> list[Violation]:
    files = [
        p
        for p in ctx.swift_files(*APP_TARGETS)
        if not p.startswith("MuseAmp/Backend/API/")
    ]
    return check_regex_on_swift(
        ctx,
        "no-subsonic-service-outside-api",
        files,
        re.compile(r"\bSubsonicMusicService\b"),
        "Use SubsonicMusicService only inside MuseAmp/Backend/API/ (via APIClient).",
    )


def rule_no_raw_artwork_url(ctx: RepoContext) -> list[Violation]:
    exempt = frozenset({"MuseAmp/Backend/API/APIClient.swift"})
    app = ctx.swift_files(*APP_TARGETS)
    out = check_regex_on_swift(
        ctx,
        "no-raw-artwork-url",
        app,
        re.compile(r"\.imageURL\s*\(|\bArtwork\.resolvedURLString\s*\("),
        "Resolve artwork URLs via APIClient instead of calling `.imageURL(` or `Artwork.resolvedURLString(`.",
        exempt=exempt,
    )
    out.extend(
        check_regex_on_swift(
            ctx,
            "no-raw-artwork-url",
            app,
            re.compile(r"\{[wh]\}"),
            "Do not replace `{w}`/`{h}` artwork placeholders outside APIClient.swift.",
            exempt=exempt,
            use_no_comments=True,
        )
    )
    return out


def rule_no_nscache_ios(ctx: RepoContext) -> list[Violation]:
    # Files symlinked into MuseAmpTV/ are excluded dynamically because MuseAmpTV
    # does not link LRUCache.
    return check_regex_on_swift(
        ctx,
        "no-nscache-ios",
        ctx.swift_files("MuseAmp"),
        re.compile(r"\bNSCache\b"),
        "Use LRUCache instead of NSCache in iOS-only MuseAmp/ files.",
        exempt=ctx.tv_symlink_targets,
    )


def rule_scroll_view_soft_edge_effects(ctx: RepoContext) -> list[Violation]:
    sv_re = re.compile(r"\bUI(?:Scroll|Table|Collection|Text)View\s*\(")
    violations: list[Violation] = []
    for rel_path in ctx.swift_files(*APP_TARGETS):
        st = ctx.swift(rel_path)
        m = sv_re.search(st.code_only)
        if m and "applySoftEdgeEffects" not in st.code_only:
            violations.append(
                Violation(
                    "scroll-view-soft-edge-effects",
                    rel_path,
                    st.line_of(m.start()),
                    "Call `applySoftEdgeEffects()` on scroll/table/collection/text views created here.",
                )
            )
    return violations


def rule_no_visual_state_in_viewwillappear(ctx: RepoContext) -> list[Violation]:
    fn_re = re.compile(r"\bfunc\s+viewWillAppear\s*\([^)]*\)\s*\{")
    state_re = re.compile(r"\.(?:alpha|transform|isHidden)\s*=")
    violations: list[Violation] = []
    for rel_path in ctx.swift_files(*UI_TARGETS):
        st = ctx.swift(rel_path)
        for m in fn_re.finditer(st.code_only):
            open_b = m.end() - 1
            close_b = find_matching(st.code_only, open_b, "{", "}")
            if close_b == -1:
                continue
            body = st.code_only[open_b + 1 : close_b]
            for sm in state_re.finditer(body):
                violations.append(
                    Violation(
                        "no-visual-state-in-viewwillappear",
                        rel_path,
                        st.line_of(open_b + 1 + sm.start()),
                        "Set initial visual state in viewDidLoad, not viewWillAppear.",
                    )
                )
    return violations


def rule_no_adhoc_concurrency_boxes(ctx: RepoContext) -> list[Violation]:
    return check_regex_on_swift(
        ctx,
        "no-adhoc-concurrency-boxes",
        ctx.swift_files(*APP_TARGETS),
        re.compile(r"\bclass\s+\w*(?:Box|Guard|Latch|Once)\b[^{]*@unchecked\s+Sendable\b"),
        "Reuse helpers from MuseAmp/Backend/Supplement/ConcurrencyHelpers.swift instead of ad-hoc boxes/guards.",
        exempt=frozenset({"MuseAmp/Backend/Supplement/ConcurrencyHelpers.swift"}),
    )


def rule_test_waits_allow_ci_load(ctx: RepoContext) -> list[Violation]:
    # CI runs the whole app suite in parallel on three cores, where a wait for
    # a background result can take well over 15 seconds. The shared waitUntil
    # helpers allow 30 seconds for that; shorter limits failed CI three times
    # (album page waits, the Now Playing palette, the search session). A
    # one-minute time limit on a test with such waits failed CI as well.
    patterns = (
        re.compile(
            r"\bwaitUntil\s*\((?:[^()]|\([^()]*\))*?\btimeout:\s*(?:\.seconds\(\s*)?(\d+(?:\.\d+)?)"
        ),
        re.compile(r"\bdeadline\s*=\s*Date\(\)\.addingTimeInterval\(\s*(\d+(?:\.\d+)?)\s*\)"),
        re.compile(r"\bdeadline\s*=\s*ContinuousClock\.now\s*\+\s*\.seconds\(\s*(\d+(?:\.\d+)?)\s*\)"),
        re.compile(r"\.wait\(\s*timeout:\s*\.now\(\)\s*\+\s*(\d+(?:\.\d+)?)\s*\)"),
    )
    violations: list[Violation] = []
    for rel_path in ctx.swift_files("MuseAmpTests"):
        st = ctx.swift(rel_path)
        if re.search(r"\b(?:waitUntil|eventually)\s*[({]", st.code_only):
            for m in re.finditer(r"\.timeLimit\(\s*\.minutes\(\s*(\d+)\s*\)\s*\)", st.code_only):
                if int(m.group(1)) < 3:
                    violations.append(
                        Violation(
                            "test-waits-allow-ci-load",
                            rel_path,
                            st.line_of(m.start()),
                            "Give tests that wait up to 30 seconds a time limit of at least 3 minutes.",
                        )
                    )
        for pat in patterns:
            for m in pat.finditer(st.code_only):
                if float(m.group(1)) < 30:
                    violations.append(
                        Violation(
                            "test-waits-allow-ci-load",
                            rel_path,
                            st.line_of(m.start()),
                            "Let a test wait up to 30 seconds (or use the shared waitUntil default); CI runs the suite in parallel on three cores.",
                        )
                    )
    return violations


def rule_log_scan_ignores_known_noise(ctx: RepoContext) -> list[Violation]:
    # System noise has failed runs whose tests all passed: the Process Instance
    # Registry notice cut at a new character three times, and the Contacts
    # store block with a new error code. The scanner must drop both, and still
    # report the same shapes for another service or store, or a real error.
    script = "Resources/DevKit/scripts/run_xcodebuild.sh"
    notice = "2026-01-01 00:00:00.000000-0700 MuseAmp[1:2] [Connection] Unable to re-register with Process Instance Registry, error: "
    named = 'Error Domain=NSCocoaErrorDomain Code=4097 "connection to service named com.apple.'
    after = "2026-01-01 00:00:00.000001-0700 MuseAmp[1:2] "
    noise = [
        notice + full[:cut] + after + "fine"
        for full in (named + "linkd.autoShortcut", named + "contactsd.persistence")
        for cut in range(len(full) + 1)
    ]
    store = [
        "CoreData: error: addPersistentStoreWithType:configuration:URL:options:error: returned error NSCocoaErrorDomain (134060)",
        "CoreData: error: storeType: NSXPCStore",
        "CoreData: error: URL: file:///x/Library/Application%20Support/",
    ]
    cases = (
        ("cut notices", noise, 0),
        ("the Contacts store block CI prints", store[:2] + [store[2] + "AddressBook/AddressBook-v22.abcddb"], 0),
        ("another store", store[:2] + [store[2] + "Other/Other.sqlite"], 1),
        ("another service", [notice + named + "other" + after + "fine"], 1),
        ("real error after a cut", [notice + named[:20] + after + "/x/y.swift:1:1: error: real failure"], 1),
    )
    violations: list[Violation] = []
    with tempfile.TemporaryDirectory(prefix="museamp-lint-scan-") as td:
        log = Path(td) / "xcodebuild.log"
        for label, lines, want in cases:
            log.write_text("\n".join(lines) + "\n")
            got = subprocess.run([ctx.root / script, "--scan-log", log], capture_output=True).returncode
            if (got == 0) != (want == 0):
                violations.append(
                    Violation("log-scan-ignores-known-noise", script, 0, f"--scan-log on {label} exits {got}, expected {want}.")
                )
    return violations


def rule_no_optional_cooldown_date(ctx: RepoContext) -> list[Violation]:
    return check_regex_on_swift(
        ctx,
        "no-optional-cooldown-date",
        ctx.swift_files(*APP_TARGETS),
        re.compile(
            r"\bvar\s+\w*(?:deadline|cooldown|throttle|last\w*Date|last\w*Time)\s*:\s*Date\?"
        ),
        "Use `Date = .distantPast` instead of `Date?` for cooldown/throttle timestamps.",
    )


def rule_no_date_ge_le(ctx: RepoContext) -> list[Violation]:
    # Xcode 27.2 marks Foundation.Date's `>=` and `<=` as @backDeployed(before: 27.2),
    # which branches to a NULL weak import on iOS/tvOS 27.2 betas (commit d5d95e3).
    # Compare `.timeIntervalSinceNow` / `.timeIntervalSince(...)` or `<` / `>` instead.
    date_expr = (
        r"(?:\b(?:Foundation\.)?Date\s*\([^)]*\)(?!\.)"
        r"|\b(?:Foundation\.)?Date\.(?:now|distantPast|distantFuture)\b(?!\s*[(.])"
        r"|(?<![\w.])\.(?:now|distantPast|distantFuture)\b(?!\s*[(.])"
        r"|\b[A-Za-z_]\w*(?:Deadline|SuppressedUntil|CooldownUntil|BlockedUntil)\b(?!\.)"
        r"|\bdeadline\b(?!\.))"
    )
    pat = re.compile(rf"(?:{date_expr}\s*(?:>=|<=)|(?:>=|<=)\s*{date_expr})")
    return check_regex_on_swift(
        ctx,
        "no-date-ge-le",
        ctx.swift_files(*SWIFT_TARGETS_ALL),
        pat,
        "Avoid `Date` `>=`/`<=` (crashes on iOS/tvOS 27.2 betas); compare `.timeIntervalSinceNow` or `.timeIntervalSince(...)` instead.",
    )


def rule_no_sensitive_applog(ctx: RepoContext) -> list[Violation]:
    log_re = re.compile(r"\bAppLog\.(?:verbose|info|warning|error)\s*\(")
    interp_re = re.compile(r"\\#*\(([^)]*)\)")
    sens_word_re = re.compile(
        r"(?:password|token|secret|authorization|credential|salt)",
        re.IGNORECASE,
    )
    safe_meta_re = re.compile(
        r"^[A-Za-z_]\w*(?:\??\.[A-Za-z_]\w*)*"
        r"(?:\??\.(?:isEmpty|count)|\s*[!=]=\s*nil)$"
    )
    violations: list[Violation] = []
    for rel_path in ctx.swift_files(*APP_TARGETS):
        st = ctx.swift(rel_path)
        for m in log_re.finditer(st.code_only):
            open_p = st.code_only.find("(", m.start())
            close_p = find_matching(st.code_only, open_p, "(", ")")
            if close_p == -1:
                continue
            call = st.no_comments[open_p : close_p + 1]
            for im in interp_re.finditer(call):
                expr = im.group(1).strip()
                if sens_word_re.search(expr) and not safe_meta_re.match(expr):
                    violations.append(
                        Violation(
                            "no-sensitive-applog",
                            rel_path,
                            st.line_of(open_p + im.start()),
                            "Do not interpolate sensitive values (password/token/secret/credential/salt) into AppLog.",
                        )
                    )
    return violations


def rule_uiaction_task_mainactor(ctx: RepoContext) -> list[Violation]:
    action_re = re.compile(r"\bUIAction\s*\(")
    task_re = re.compile(r"\bTask\s*\{([^\n]*)")
    violations: list[Violation] = []
    for rel_path in ctx.swift_files(*APP_TARGETS):
        st = ctx.swift(rel_path)
        for m in action_re.finditer(st.code_only):
            open_p = st.code_only.find("(", m.start())
            close_p = find_matching(st.code_only, open_p, "(", ")")
            if close_p == -1:
                continue
            brace_pos = skip_ws(st.code_only, close_p + 1)
            if brace_pos >= len(st.code_only) or st.code_only[brace_pos] != "{":
                continue
            brace_end = find_matching(st.code_only, brace_pos, "{", "}")
            if brace_end == -1:
                continue
            body = st.code_only[brace_pos + 1 : brace_end]
            for tm in task_re.finditer(body):
                if "@MainActor" not in tm.group(1):
                    violations.append(
                        Violation(
                            "uiaction-task-mainactor",
                            rel_path,
                            st.line_of(brace_pos + 1 + tm.start()),
                            "Use `Task { @MainActor in }` for async work inside UIAction handlers.",
                        )
                    )
    return violations


def rule_no_hardcoded_personal_paths(ctx: RepoContext) -> list[Violation]:
    skip = frozenset({SELF_REL_PATH, "CLAUDE.md"})
    violations: list[Violation] = []
    for rel_p in ctx.iter_text_files((".",), skip_rel_files=skip):
        content = read_text_if_nonbinary(ctx.root / rel_p)
        if content is None or PERSONAL_PATH_PREFIX not in content:
            continue
        for idx, line in enumerate(content.splitlines(), 1):
            if PERSONAL_PATH_PREFIX in line:
                violations.append(
                    Violation(
                        "no-hardcoded-personal-paths",
                        rel_p,
                        idx,
                        f"Hardcoded personal path prefix `{PERSONAL_PATH_PREFIX}` is forbidden.",
                    )
                )
    return violations


def rule_no_legacy_agent_dumps(ctx: RepoContext) -> list[Violation]:
    violations: list[Violation] = []
    wf_dir = ctx.root / ".claude" / "workflows"
    if wf_dir.is_dir():
        for entry in sorted(wf_dir.glob("*.js")):
            violations.append(
                Violation(
                    "no-legacy-agent-dumps",
                    ctx.rel(entry),
                    0,
                    "Legacy `.claude/workflows/*.js` files must not be re-added.",
                )
            )
    reviews_dir = ctx.root / "Resources" / "DevKit" / "reviews"
    if reviews_dir.exists():
        violations.append(
            Violation(
                "no-legacy-agent-dumps",
                "Resources/DevKit/reviews",
                0,
                "Legacy `Resources/DevKit/reviews/` directory must not be re-added.",
            )
        )
    return violations


def rule_no_wcdb_nil_ternary(ctx: RepoContext) -> list[Violation]:
    # WCDB's Expression is ExpressibleByNilLiteral: in `flag ? nil : Row.Properties.x == y`
    # the nil becomes SQL NULL, and `WHERE NULL` silently matches no row.
    pat = re.compile(r"\?\s*nil\s*:[^\n]*\bProperties\.|\?[^\n:?]*\bProperties\.[^\n]*:\s*nil\b")
    return check_regex_on_swift(
        ctx,
        "no-wcdb-nil-ternary",
        ctx.swift_files("MuseAmpDatabaseKit"),
        pat,
        "A nil branch next to a WCDB expression becomes SQL NULL; use `optional.map { ... }` or an explicit `Optional.none`.",
    )


def rule_wcdb_create_table_through_lock(ctx: RepoContext) -> list[Violation]:
    # WCDB applies a row type's constraints on its first create(table:) without a lock.
    return check_regex_on_swift(
        ctx,
        "wcdb-create-table-through-lock",
        ctx.swift_files("MuseAmpDatabaseKit"),
        re.compile(r"\.create\(\s*(?:table|virtualTable):"),
        "Create WCDB tables with `createTable(_:of:)`, which serializes first creations.",
    )


def rule_browse_maintenance_in_every_app(ctx: RepoContext) -> list[Violation]:
    # Only this pass runs a rebuild after index recovery, or a deferred upgrade.
    call = re.compile(r"\.startBrowseIndexMaintenance\(\)")
    return [
        Violation("browse-maintenance-in-every-app", app, 0, "Call `libraryDatabase.startBrowseIndexMaintenance()` after launch.")
        for app in ("MuseAmp", "MuseAmpTV")
        if not any(call.search(ctx.swift(f).code_only) for f in ctx.swift_files(app))
    ]


def _named_function_bodies(code: str, name: str) -> list[tuple[int, int]]:
    """Return `(open_brace, close_brace)` for every `func <name>(...)` body."""
    spans: list[tuple[int, int]] = []
    for m in re.finditer(rf"\bfunc\s+{re.escape(name)}\s*\(", code):
        open_p = m.end() - 1
        close_p = find_matching(code, open_p, "(", ")")
        if close_p == -1:
            continue
        brace = code.find("{", close_p)
        if brace == -1:
            continue
        end = find_matching(code, brace, "{", "}")
        if end != -1:
            spans.append((brace, end))
    return spans


def rule_playerkit_single_start_site(ctx: RepoContext) -> list[Violation]:
    # The playback audio session does not mix with other apps, so turning it
    # on stops their audio. Only the path that makes the engine audible may
    # turn it on; a restore that stays paused must not.
    rule = "playerkit-single-start-site"
    play_re = re.compile(r"\bengine\s*\.\s*play\s*\(\s*\)")
    activate_re = re.compile(r"(?<!func )\bactivateIfNeeded\s*\(\s*\)")
    session_on_re = re.compile(r"\bsetActive\s*\(\s*true\b")
    violations: list[Violation] = []
    for rel_path in ctx.swift_files("MuseAmpPlayerKit/Sources"):
        st = ctx.swift(rel_path)
        code = st.code_only
        start_spans = _named_function_bodies(code, "startEngine")
        activate_spans = _named_function_bodies(code, "activateIfNeeded")

        def inside(pos: int, spans: list[tuple[int, int]]) -> bool:
            return any(open_b < pos < close_b for open_b, close_b in spans)

        for m in play_re.finditer(code):
            if not inside(m.start(), start_spans):
                violations.append(
                    Violation(
                        rule,
                        rel_path,
                        st.line_of(m.start()),
                        "Call `engine.play()` only from `startEngine()`, which turns the audio session on first.",
                    )
                )
        for m in activate_re.finditer(code):
            if not inside(m.start(), start_spans):
                violations.append(
                    Violation(
                        rule,
                        rel_path,
                        st.line_of(m.start()),
                        "Turn the audio session on only from `startEngine()`: a paused or restored player must not stop other apps' audio.",
                    )
                )
        for m in session_on_re.finditer(code):
            if not inside(m.start(), activate_spans):
                violations.append(
                    Violation(
                        rule,
                        rel_path,
                        st.line_of(m.start()),
                        "Turn the audio session on only through `AudioSessionManager.activateIfNeeded()`.",
                    )
                )
        for open_b, close_b in start_spans:
            body = code[open_b:close_b]
            if play_re.search(body) and not activate_re.search(body):
                violations.append(
                    Violation(
                        rule,
                        rel_path,
                        st.line_of(open_b),
                        "`startEngine()` must call `sessionManager.activateIfNeeded()` before `engine.play()`.",
                    )
                )
    return violations


def rule_no_dictionary_order_pick(ctx: RepoContext) -> list[Violation]:
    # A Dictionary's `.values` and `.keys` have no stable order, so `.first`
    # picks an arbitrary element (downloads once started in random order).
    return check_regex_on_swift(
        ctx,
        "no-dictionary-order-pick",
        ctx.swift_files(*SWIFT_TARGETS_ALL),
        re.compile(r"\.(?:values|keys)\s*\.\s*(?:first|last|randomElement)\b"),
        "Dictionary `.values`/`.keys` have no order; pick with `min(by:)`/`max(by:)` on an explicit key instead of `.first`/`.last`.",
    )


def rule_next_availability_single_source(ctx: RepoContext) -> list[Violation]:
    # Next on the last song with repeat off clears the queue, so every Next
    # button has to ask the same question (one once ignored repeat modes).
    mapper = "MuseAmp/Interface/NowPlaying/ViewModel/ControlIsland/NowPlayingControlIslandViewModel.swift"
    return check_regex_on_swift(
        ctx,
        "next-availability-single-source",
        [p for p in ctx.swift_files(*UI_TARGETS) if p != mapper],
        re.compile(r"\bupcoming\s*\.\s*isEmpty\b"),
        "Decide whether Next is available with `NowPlayingContentMapper.isNextAvailable(for:)`, not from `upcoming.isEmpty`.",
    )


def rule_fold_api_through_helper(ctx: RepoContext) -> list[Violation]:
    # Both APIs misbehave on a view that has left its window while folding;
    # the helper holds the checks for that.
    helper = "MuseAmp/Interface/Common/Helpers/UIView+VerticalFold.swift"
    return check_regex_on_swift(
        ctx,
        "fold-api-through-helper",
        [p for p in ctx.swift_files(*APP_TARGETS) if p != helper],
        re.compile(r"\breservedRegions\s*\(|\bUIHingeInteraction\b"),
        "Use `activeVerticalFold()` and `observeHinge(_:)` from UIView+VerticalFold.swift for the iPhone Duo fold.",
    )


def rule_playerkit_queue_change_through_publish(ctx: RepoContext) -> list[Violation]:
    # The lock screen, Control Center and CarPlay enable Next from the queue,
    # and Next on the last song with repeat off clears the queue. Queue edits
    # once told only the delegate, so those controls kept a stale Next.
    rule = "playerkit-queue-change-through-publish"
    call_re = re.compile(r"\bdidChangeQueue\s*:")
    allowed = ("publishQueueChange", "finalizeTransition", "stop")
    violations: list[Violation] = []
    for rel_path in ctx.swift_files("MuseAmpPlayerKit/Sources"):
        st = ctx.swift(rel_path)
        code = st.code_only
        spans = [span for name in allowed for span in _named_function_bodies(code, name)]
        for m in call_re.finditer(code):
            if any(open_b < m.start() < close_b for open_b, close_b in spans):
                continue
            violations.append(
                Violation(
                    rule,
                    rel_path,
                    st.line_of(m.start()),
                    "Report a queue change with `publishQueueChange()`, which also refreshes the system Next and Previous controls.",
                )
            )
    return violations


RULES: tuple[tuple[str, Callable[[RepoContext], list[Violation]]], ...] = (
    ("no-swiftui", rule_no_swiftui),
    ("no-carplay-in-backend", rule_no_carplay_in_backend),
    ("carplay-interface-guard", rule_carplay_interface_guard),
    ("single-logging-facade", rule_single_logging_facade),
    ("no-wcdb-outside-dbkit", rule_no_wcdb_outside_dbkit),
    ("no-direct-spindicator", rule_no_direct_spindicator),
    ("no-musicplayer-outside-playback", rule_no_musicplayer_outside_playback),
    ("no-remote-music-service", rule_no_remote_music_service),
    ("no-raw-uiview-animation", rule_no_raw_uiview_animation),
    ("no-remove-all-animations", rule_no_remove_all_animations),
    ("no-at-main", rule_no_at_main),
    ("only-launchscreen-storyboard", rule_only_launchscreen_storyboard),
    ("info-plist-document-types", rule_info_plist_document_types),
    ("no-phantom-interfacekit", rule_no_phantom_interfacekit),
    ("symlinks-valid", rule_symlinks_valid),
    ("extension-naming", rule_extension_naming),
    ("backend-subdomain-layout", rule_backend_subdomain_layout),
    ("no-feature-singletons", rule_no_feature_singletons),
    ("no-filemanager-injection", rule_no_filemanager_injection),
    ("no-single-anycancellable", rule_no_single_anycancellable),
    ("no-combine-notification-publisher", rule_no_combine_notification_publisher),
    ("no-combine-debounce", rule_no_combine_debounce),
    ("sink-weak-self", rule_sink_weak_self),
    ("sink-store-in-cancellables", rule_sink_store_in_cancellables),
    ("no-reload-items", rule_no_reload_items),
    ("no-deferred-menu-cached", rule_no_deferred_menu_cached),
    ("targeted-preview-in-helper", rule_targeted_preview_in_helper),
    ("menus-through-host", rule_menus_through_host),
    ("bar-menu-through-host", rule_bar_menu_through_host),
    ("present-from-topmost", rule_present_from_topmost),
    ("notification-namespace", rule_notification_namespace),
    ("notification-name-nonisolated", rule_notification_name_nonisolated),
    ("notification-userinfo-keys", rule_notification_userinfo_keys),
    ("package-localized-bundle", rule_package_localized_bundle),
    ("xcstrings-parity", rule_xcstrings_parity),
    ("no-unlocalized-ui-string", rule_no_unlocalized_ui_string),
    ("additional-licenses-single-source", rule_additional_licenses_single_source),
    ("alert-actions-through-helper", rule_alert_actions_through_helper),
    ("alert-preferred-action", rule_alert_preferred_action),
    ("haptic-generator-stored", rule_haptic_generator_stored),
    ("table-cell-inherits-tablebasecell", rule_table_cell_inherits_tablebasecell),
    ("no-new-manual-datasource", rule_no_new_manual_datasource),
    ("no-new-direct-userdefaults", rule_no_new_direct_userdefaults),
    ("no-raw-urlsession-in-ui", rule_no_raw_urlsession_in_ui),
    ("no-subsonic-service-outside-api", rule_no_subsonic_service_outside_api),
    ("no-raw-artwork-url", rule_no_raw_artwork_url),
    ("no-nscache-ios", rule_no_nscache_ios),
    ("scroll-view-soft-edge-effects", rule_scroll_view_soft_edge_effects),
    ("no-visual-state-in-viewwillappear", rule_no_visual_state_in_viewwillappear),
    ("no-adhoc-concurrency-boxes", rule_no_adhoc_concurrency_boxes),
    ("no-optional-cooldown-date", rule_no_optional_cooldown_date),
    ("test-waits-allow-ci-load", rule_test_waits_allow_ci_load),
    ("no-date-ge-le", rule_no_date_ge_le),
    ("no-wcdb-nil-ternary", rule_no_wcdb_nil_ternary),
    ("wcdb-create-table-through-lock", rule_wcdb_create_table_through_lock),
    ("browse-maintenance-in-every-app", rule_browse_maintenance_in_every_app),
    ("no-sensitive-applog", rule_no_sensitive_applog),
    ("uiaction-task-mainactor", rule_uiaction_task_mainactor),
    ("no-hardcoded-personal-paths", rule_no_hardcoded_personal_paths),
    ("no-legacy-agent-dumps", rule_no_legacy_agent_dumps),
    ("playerkit-single-start-site", rule_playerkit_single_start_site),
    ("no-dictionary-order-pick", rule_no_dictionary_order_pick),
    ("next-availability-single-source", rule_next_availability_single_source),
    ("fold-api-through-helper", rule_fold_api_through_helper),
    ("playerkit-queue-change-through-publish", rule_playerkit_queue_change_through_publish),
    ("log-scan-ignores-known-noise", rule_log_scan_ignores_known_noise),
)

RULE_MAP = dict(RULES)


def run_rules(
    root: Path,
    selected: list[str] | None = None,
) -> list[Violation]:
    ctx = RepoContext(root)
    rules_to_run = (
        [(name, RULE_MAP[name]) for name in selected] if selected else list(RULES)
    )
    violations: list[Violation] = []
    for _name, fn in rules_to_run:
        violations.extend(fn(ctx))
    return violations


# ---------------------------------------------------------------------------
# Self-test suite
# ---------------------------------------------------------------------------

def _write_files(root: Path, files: dict[str, str | bytes]) -> None:
    for rel_p, content in files.items():
        fp = root / rel_p
        fp.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(content, bytes):
            fp.write_bytes(content)
        else:
            fp.write_text(content, encoding="utf-8")


def _xcstrings(entries: dict[str, tuple[str, str]]) -> str:
    return json.dumps(
        {
            "sourceLanguage": "en",
            "strings": {
                key: {
                    "localizations": {
                        "en": {"stringUnit": {"state": "translated", "value": en}},
                        "zh-Hans": {"stringUnit": {"state": "translated", "value": zh}},
                    }
                }
                for key, (en, zh) in entries.items()
            },
            "version": "1.0",
        }
    )


def run_self_test() -> int:
    failures: list[str] = []
    cases = 0

    def check(
        label: str,
        rule: str,
        files: dict[str, str | bytes],
        expect_fail: bool,
        *,
        symlinks: dict[str, str] | None = None,
        dirs: tuple[str, ...] = (),
    ) -> None:
        nonlocal cases
        cases += 1
        with tempfile.TemporaryDirectory(prefix="museamp-lint-test-") as td:
            root = Path(td)
            for d in dirs:
                (root / d).mkdir(parents=True, exist_ok=True)
            _write_files(root, files)
            for link_rel, target in (symlinks or {}).items():
                lp = root / link_rel
                lp.parent.mkdir(parents=True, exist_ok=True)
                os.symlink(target, lp)
            got = run_rules(root, [rule])
            ok = bool(got) == expect_fail
            if not ok:
                expected = "FAIL" if expect_fail else "PASS"
                actual = f"FAIL({len(got)}: {got[0].format()})" if got else "PASS"
                failures.append(f"{label} [{rule}]: expected {expected}, got {actual}")

    # Lexer / comment & string stripping.
    check(
        "swiftui-in-comment-and-strings",
        "no-swiftui",
        {
            "MuseAmp/A.swift": (
                "// import SwiftUI\n"
                "/* nested /* import SwiftUI */ import SwiftUI */\n"
                'let a = "import SwiftUI"\n'
                'let b = """\nimport SwiftUI\n"""\n'
                'let c = #"import SwiftUI"#\n'
            )
        },
        expect_fail=False,
    )
    check("swiftui-real", "no-swiftui", {"MuseAmp/A.swift": "import SwiftUI\n"}, True)
    check(
        "swiftui-package",
        "no-swiftui",
        {"SubsonicClientKit/Sources/A.swift": "import SwiftUI\n"},
        True,
    )

    check("carplay-backend-bad", "no-carplay-in-backend", {"MuseAmp/Backend/CarPlay/A.swift": "import CarPlay\n"}, True)
    check("carplay-backend-ok", "no-carplay-in-backend", {"MuseAmp/Backend/CarPlay/A.swift": "import Foundation\n"}, False)

    check(
        "carplay-guard-ok",
        "carplay-interface-guard",
        {"MuseAmp/Interface/CarPlay/A.swift": f"// header\n\n{CARPLAY_GUARD_OPEN}\nimport CarPlay\n{CARPLAY_GUARD_CLOSE}\n"},
        False,
    )
    check(
        "carplay-guard-missing-open",
        "carplay-interface-guard",
        {"MuseAmp/Interface/CarPlay/A.swift": f"import CarPlay\n{CARPLAY_GUARD_CLOSE}\n"},
        True,
    )
    check(
        "carplay-guard-missing-close",
        "carplay-interface-guard",
        {"MuseAmp/Interface/CarPlay/A.swift": f"{CARPLAY_GUARD_OPEN}\nimport CarPlay\n"},
        True,
    )

    check("logging-dog-ok", "single-logging-facade", {"MuseAmp/Backend/Logging/AppLog.swift": "import Dog\n"}, False)
    check("logging-dog-bad", "single-logging-facade", {"MuseAmp/A.swift": "import Dog\n"}, True)
    check("logging-print-bad", "single-logging-facade", {"MuseAmpTV/A.swift": 'func f() { print("x") }\n'}, True)
    check("logging-oslog-bad", "single-logging-facade", {"MuseAmp/A.swift": "import os.log\n"}, True)
    check("logging-comment-ok", "single-logging-facade", {"MuseAmp/A.swift": '// print("x")\n'}, False)

    check("wcdb-bad", "no-wcdb-outside-dbkit", {"MuseAmp/A.swift": "import WCDBSwift\n"}, True)
    check("wcdb-ok", "no-wcdb-outside-dbkit", {"MuseAmpDatabaseKit/Sources/A.swift": "import WCDBSwift\n"}, False)

    check("spindicator-bad", "no-direct-spindicator", {"MuseAmp/Interface/A.swift": "SPIndicator.present()\n"}, True)
    check("spindicator-ok", "no-direct-spindicator", {"MuseAmp/Interface/Common/Presenters/A.swift": "SPIndicator.present()\n"}, False)

    check("musicplayer-bad", "no-musicplayer-outside-playback", {"MuseAmp/Interface/A.swift": "let p = MusicPlayer()\n"}, True)
    check("musicplayer-ok", "no-musicplayer-outside-playback", {"MuseAmp/Backend/Playback/A.swift": "let p = MusicPlayer()\n"}, False)

    check("remote-svc-bad", "no-remote-music-service", {"MuseAmp/Interface/A.swift": "let r: RemoteMusicService\n"}, True)
    check("remote-svc-ok", "no-remote-music-service", {"MuseAmp/Backend/A.swift": "let r: RemoteMusicService\n"}, False)

    check("uiview-anim-bad", "no-raw-uiview-animation", {"MuseAmpTV/A.swift": "UIView.transition(with: v) {}\n"}, True)
    check("uiview-anim-ok", "no-raw-uiview-animation", {"MuseAmp/Interface/Common/Style/Interface.swift": "UIView.animate(withDuration: 1) {}\n"}, False)

    check("remove-anim-bad", "no-remove-all-animations", {"MuseAmp/A.swift": "layer.removeAllAnimations()\n"}, True)
    check("remove-anim-allow-ok", "no-remove-all-animations", {"MuseAmp/Interface/Common/AnimatedTextLabel.swift": "layer.removeAllAnimations()\n"}, False)
    check("remove-anim-allow-cap", "no-remove-all-animations", {"MuseAmp/Interface/Common/AnimatedTextLabel.swift": "layer.removeAllAnimations()\nlayer.removeAllAnimations()\n"}, True)

    check("at-main-ok", "no-at-main", {"MuseAmp/main.swift": "", "MuseAmpTV/main.swift": ""}, False)
    check("at-main-attr", "no-at-main", {"MuseAmp/main.swift": "@main struct App {}\n"}, True)
    check("at-main-missing", "no-at-main", {"MuseAmp/App.swift": ""}, True)

    check("storyboard-ok", "only-launchscreen-storyboard", {"MuseAmp/Resources/LaunchScreen.storyboard": "", "Vendor/X/Main.storyboard": ""}, False)
    check("storyboard-bad", "only-launchscreen-storyboard", {"MuseAmp/Resources/Main.storyboard": ""}, True)

    check(
        "plist-ok",
        "info-plist-document-types",
        {"MuseAmp/Resources/Info.plist": plistlib.dumps({"CFBundleDocumentTypes": [{"LSItemContentTypes": ["com.apple.m4a-audio"]}]})},
        False,
    )
    check(
        "plist-extra",
        "info-plist-document-types",
        {"MuseAmp/Resources/Info.plist": plistlib.dumps({"CFBundleDocumentTypes": [{"LSItemContentTypes": ["com.apple.m4a-audio", "public.mp3"]}]})},
        True,
    )
    check(
        "plist-missing-m4a",
        "info-plist-document-types",
        {"MuseAmp/Resources/Info.plist": plistlib.dumps({"CFBundleDocumentTypes": [{"LSItemContentTypes": ["wiki.qaq.museamp.musiclist"]}]})},
        True,
    )

    check("phantom-bad", "no-phantom-interfacekit", {"README.md": f"Uses {PHANTOM_PACKAGE_NAME}\n"}, True)
    check("phantom-agents-default-bad", "no-phantom-interfacekit", {"AGENTS.md": f"{PHANTOM_PACKAGE_NAME}\n"}, True)
    check("phantom-self-ok", "no-phantom-interfacekit", {SELF_REL_PATH: f"{PHANTOM_PACKAGE_NAME}\n"}, False)

    check(
        "symlinks-ok",
        "symlinks-valid",
        {"AGENTS.md": "", "MuseAmp/Extension/Extension+UIView.swift": ""},
        False,
        symlinks={
            "CLAUDE.md": "AGENTS.md",
            "MuseAmpTV/Extension/Extension+UIView.swift": "../../MuseAmp/Extension/Extension+UIView.swift",
        },
    )
    check("symlinks-broken", "symlinks-valid", {}, True, symlinks={"MuseAmpTV/A.swift": "../MuseAmp/Missing.swift"})
    check("symlinks-abs", "symlinks-valid", {"MuseAmp/A.swift": ""}, True, symlinks={"MuseAmpTV/A.swift": "/tmp/x"})
    check("symlinks-tv-ext-regular", "symlinks-valid", {"MuseAmpTV/Extension/Foo.swift": ""}, True)
    check("symlinks-claude-regular", "symlinks-valid", {"AGENTS.md": "", "CLAUDE.md": ""}, True)
    check(
        "symlinks-tv-backend-dup",
        "symlinks-valid",
        {"MuseAmp/Backend/Sync/A.swift": "", "MuseAmpTV/Backend/Sync/A.swift": ""},
        True,
    )

    check("ext-name-ok", "extension-naming", {"MuseAmp/Extension/Extension+UIView.swift": ""}, False)
    check("ext-name-bad", "extension-naming", {"MuseAmp/Extension/UIView+Helper.swift": ""}, True)

    check("backend-layout-ok", "backend-subdomain-layout", {"MuseAmp/Backend/API/A.swift": ""}, False)
    check("backend-layout-bad", "backend-subdomain-layout", {"MuseAmp/Backend/Loose.swift": ""}, True)

    check("singleton-bad", "no-feature-singletons", {"MuseAmp/A.swift": "class C { static let shared = C() }\n"}, True)
    check("singleton-ok", "no-feature-singletons", {"MuseAmp/A.swift": "class C { let x = 1 }\n"}, False)

    check("fm-prop-bad", "no-filemanager-injection", {"MuseAmp/A.swift": "struct S { let fm: FileManager }\n"}, True)
    check("fm-param-bad", "no-filemanager-injection", {"MuseAmp/A.swift": "func f(fm: FileManager = .default) {}\n"}, True)
    check("fm-call-arg-ok", "no-filemanager-injection", {"MuseAmp/A.swift": "let x = Foo(url: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)\n"}, False)
    check("fm-local-default-ok", "no-filemanager-injection", {"MuseAmp/A.swift": "func f() { let fm = FileManager.default }\n"}, False)
    check("fm-nested-type-ok", "no-filemanager-injection", {"MuseAmp/A.swift": "func f(d: FileManager.SearchPathDirectory) {}\n"}, False)

    check("cancellable-bad", "no-single-anycancellable", {"MuseAmp/A.swift": "class C { var token: AnyCancellable? }\n"}, True)
    check("cancellable-set-ok", "no-single-anycancellable", {"MuseAmp/A.swift": "class C { var cancellables: Set<AnyCancellable> = [] }\n"}, False)

    check("notif-pub-bad", "no-combine-notification-publisher", {"MuseAmp/A.swift": "NotificationCenter.default.publisher(for: .x)\n"}, True)
    check("debounce-bad", "no-combine-debounce", {"MuseAmp/A.swift": "pub.debounce(for: .seconds(1), scheduler: q)\n"}, True)

    check("sink-weak-ok", "sink-weak-self", {"MuseAmp/A.swift": "p.sink { [weak self] _ in self?.go() }.store(in: &c)\n"}, False)
    check("sink-strong-bad", "sink-weak-self", {"MuseAmp/A.swift": "p.sink { _ in self.go() }.store(in: &c)\n"}, True)
    check("sink-nested-weak-bad", "sink-weak-self", {"MuseAmp/A.swift": "p.sink { Task { [weak self] in self?.go() } }.store(in: &c)\n"}, True)
    check("sink-interp-self-bad", "sink-weak-self", {"MuseAmp/A.swift": 'p.sink { print("\\(self.x)") }.store(in: &c)\n'}, True)
    check("sink-string-self-ok", "sink-weak-self", {"MuseAmp/A.swift": 'p.sink { log("self") }.store(in: &c)\n'}, False)
    check("sink-metatype-ok", "sink-weak-self", {"MuseAmp/A.swift": "p.sink { _ = Foo.self }.store(in: &c)\n"}, False)
    check("sink-nostore-bad", "sink-store-in-cancellables", {"MuseAmp/A.swift": "let t = p.sink { _ in }\n"}, True)

    check("reload-items-bad", "no-reload-items", {"MuseAmp/A.swift": "snap.reloadItems([x])\n"}, True)
    check("deferred-menu-bad", "no-deferred-menu-cached", {"MuseAmp/A.swift": "UIDeferredMenuElement { $0([]) }\n"}, True)
    check("deferred-menu-paren-bad", "no-deferred-menu-cached", {"MuseAmp/A.swift": "UIDeferredMenuElement({ $0([]) })\n"}, True)
    check("deferred-menu-ok", "no-deferred-menu-cached", {"MuseAmp/A.swift": "UIDeferredMenuElement.uncached { $0([]) }\n"}, False)
    check("targeted-preview-bad", "targeted-preview-in-helper", {"MuseAmp/Interface/A.swift": "return UITargetedPreview(view: cell)\n"}, True)
    check("targeted-preview-init-bad", "targeted-preview-in-helper", {"MuseAmp/Interface/A.swift": "return UITargetedPreview.init(view: cell)\n"}, True)
    check("targeted-preview-helper-ok", "targeted-preview-in-helper", {"MuseAmp/Backend/Menus/MenuPreview.swift": "return UITargetedPreview(view: cell)\n"}, False)
    check("targeted-preview-type-ok", "targeted-preview-in-helper", {"MuseAmp/Interface/A.swift": "func f() -> UITargetedPreview? { nil }\n"}, False)
    check("menus-config-bad", "menus-through-host", {"MuseAmp/Interface/A.swift": "return UIContextMenuConfiguration(identifier: nil, previewProvider: nil)\n"}, True)
    check("menus-swipe-bad", "menus-through-host", {"MuseAmp/Interface/A.swift": "let c = UISwipeActionsConfiguration(actions: [])\n"}, True)
    check("menus-contextual-bad", "menus-through-host", {"MuseAmp/Interface/A.swift": "let a = UIContextualAction(style: .normal, title: t) { _, _, done in done(true) }\n"}, True)
    check("menus-drag-init-bad", "menus-through-host", {"MuseAmp/Interface/A.swift": "let d = UIDragItem.init(itemProvider: p)\n"}, True)
    check("menus-host-ok", "menus-through-host", {"MuseAmp/Backend/Menus/MenuRenderer.swift": "return UISwipeActionsConfiguration(actions: [a])\n"}, False)
    check("menus-type-ok", "menus-through-host", {"MuseAmp/Interface/A.swift": "func f() -> UIContextMenuConfiguration? { nil }\n"}, False)
    check("menus-comment-ok", "menus-through-host", {"MuseAmp/Interface/A.swift": "// UIDragItem(itemProvider: p)\nlet s = \"UIDragItem(\"\n"}, False)
    check(
        "menus-allowlisted-ok",
        "menus-through-host",
        {"MuseAmp/Interface/Playlist/PlaylistDetailViewController+Table.swift": "let d = UIDragItem(itemProvider: p)\n"},
        False,
    )
    check(
        "menus-allowlist-cap-bad",
        "menus-through-host",
        {"MuseAmp/Interface/Playlist/PlaylistDetailViewController+Table.swift": "let d = UIDragItem(itemProvider: p)\nlet e = UIDragItem(itemProvider: q)\n"},
        True,
    )
    check(
        "menus-allowlist-stale-bad",
        "menus-through-host",
        {"MuseAmp/Interface/Search/SearchViewController+Table.swift": "UIContextMenuConfiguration(identifier: nil, previewProvider: nil)\n"},
        True,
    )
    check(
        "menus-allowlist-zero-bad",
        "menus-through-host",
        {"MuseAmp/Interface/Playlist/PlaylistDetailViewController+Table.swift": "let x = 1\n"},
        True,
    )
    check("bar-menu-bad", "bar-menu-through-host", {"MuseAmp/Interface/A.swift": "let b = UIBarButtonItem(\n    image: UIImage(systemName: \"ellipsis.circle\"),\n    menu: menu,\n)\n"}, True)
    check("bar-menu-title-bad", "bar-menu-through-host", {"MuseAmp/Interface/A.swift": "let b = UIBarButtonItem(title: t, image: nil, primaryAction: nil, menu: m)\n"}, True)
    check("bar-menu-host-ok", "bar-menu-through-host", {"MuseAmp/Backend/Menus/MenuHost.swift": "let b = UIBarButtonItem(title: t, image: i, menu: m)\n"}, False)
    check("bar-menu-action-ok", "bar-menu-through-host", {"MuseAmp/Interface/A.swift": "let b = UIBarButtonItem(image: UIImage(systemName: \"plus\"), primaryAction: UIAction { _ in go(1) })\n"}, False)
    check("bar-menu-later-menu-bad", "bar-menu-through-host", {"MuseAmp/Interface/A.swift": "let b = UIBarButtonItem(image: i)\nlet m = UIMenu(title: t, children: [])\nb.menu = m\n"}, True)
    check("bar-menu-optional-assign-bad", "bar-menu-through-host", {"MuseAmp/Interface/A.swift": "navigationItem.rightBarButtonItem?.menu = buildMenu()\n"}, True)
    check("bar-menu-compare-ok", "bar-menu-through-host", {"MuseAmp/Interface/A.swift": "if button.menu == nil { return }\n"}, False)
    check("bar-menu-host-menu-ok", "bar-menu-through-host", {"MuseAmp/Interface/A.swift": "let b = UIButton(type: .system)\nb.showsMenuAsPrimaryAction = true\n"}, False)
    check("bar-menu-allowlisted-ok", "bar-menu-through-host", {"MuseAmp/Interface/Settings/LogViewerController.swift": "let b = UIBarButtonItem(image: i, menu: m)\n"}, False)
    check("present-handed-in-bad", "present-from-topmost", {"MuseAmp/Interface/A.swift": "viewController.present(alert, animated: true)\n"}, True)
    check("present-optional-bad", "present-from-topmost", {"MuseAmp/Interface/A.swift": "presenter?.present(nav, animated: false)\n"}, True)
    check("present-on-top-ok", "present-from-topmost", {"MuseAmp/Interface/A.swift": "viewController.presentOnTop(alert, animated: true)\n"}, False)
    check("present-self-ok", "present-from-topmost", {"MuseAmp/Interface/A.swift": "present(alert, animated: true)\n"}, False)
    check("present-other-method-ok", "present-from-topmost", {"MuseAmp/Interface/A.swift": "presenter.present(items: items)\n"}, False)

    check("notif-ns-ok", "notification-namespace", {"MuseAmp/A.swift": 'Notification.Name("amusic.didSync")\n'}, False)
    check("notif-ns-bad", "notification-namespace", {"MuseAmp/A.swift": 'Notification.Name("other.didSync")\n'}, True)
    check("notif-noniso-ok", "notification-name-nonisolated", {"MuseAmp/A.swift": 'extension Notification.Name { nonisolated static let x = Notification.Name("amusic.x") }\n'}, False)
    check("notif-noniso-bad", "notification-name-nonisolated", {"MuseAmp/A.swift": 'extension Notification.Name { static let x = Notification.Name("amusic.x") }\n'}, True)
    check("notif-noniso-string-ok", "notification-name-nonisolated", {"MuseAmp/A.swift": 'let s = "static let x = Notification.Name(\\"amusic.x\\")"\n'}, False)
    check("notif-noniso-multiline-string-ok", "notification-name-nonisolated", {"MuseAmp/A.swift": 'let s = """\nstatic let x = Notification.Name("amusic.x")\n"""\n'}, False)
    check("notif-noniso-semicolon-bad", "notification-name-nonisolated", {"MuseAmp/A.swift": 'nonisolated static let a = Notification.Name("amusic.a"); static let b = Notification.Name("amusic.b")\n'}, True)
    check("notif-noniso-brace-bad", "notification-name-nonisolated", {"MuseAmp/A.swift": 'nonisolated func f() {} extension Notification.Name { static let x = Notification.Name("amusic.x") }\n'}, True)
    check("notif-noniso-dotinit-bad", "notification-name-nonisolated", {"MuseAmp/A.swift": 'extension Notification.Name { static let x: Foundation.Notification.Name = .init("amusic.x") }\n'}, True)
    check("cell-base-ok", "table-cell-inherits-tablebasecell", {"MuseAmp/Interface/FooCell.swift": "final class FooCell: TableBaseCell {}\n"}, False)
    check("cell-base-def-ok", "table-cell-inherits-tablebasecell", {"MuseAmp/Interface/Common/TableBaseCell.swift": "class TableBaseCell: UITableViewCell {}\n"}, False)
    check("cell-base-bad", "table-cell-inherits-tablebasecell", {"MuseAmp/Interface/FooCell.swift": "final class FooCell: UITableViewCell {}\n"}, True)
    check("cell-base-cap-ok", "table-cell-inherits-tablebasecell", {"MuseAmp/Interface/NowPlaying/LyricSheet/LyricSelectionSheetViewController.swift": "final class OneCell: UITableViewCell {}\n"}, False)
    check("cell-base-cap-bad", "table-cell-inherits-tablebasecell", {"MuseAmp/Interface/NowPlaying/LyricSheet/LyricSelectionSheetViewController.swift": "final class OneCell: UITableViewCell {}\nfinal class TwoCell: UITableViewCell {}\n"}, True)
    check("cell-base-tv-ok", "table-cell-inherits-tablebasecell", {"MuseAmpTV/Interface/FooCell.swift": "final class FooCell: UITableViewCell {}\n"}, False)
    check("notif-userinfo-bad", "notification-userinfo-keys", {"MuseAmp/A.swift": 'NotificationCenter.default.post(name: .x, object: nil, userInfo: ["id": 1])\n'}, True)

    check("pkg-loc-ok", "package-localized-bundle", {"SubsonicClientKit/Sources/A.swift": 'String(localized: "Hi)", bundle: .module)\n'}, False)
    check("pkg-loc-bad", "package-localized-bundle", {"SubsonicClientKit/Sources/A.swift": 'String(localized: "Hi")\n'}, True)

    check(
        "xcstrings-ok-and-reorder",
        "xcstrings-parity",
        {
            "MuseAmp/A.swift": 'let a = String(localized: "Play %@ by %@")\nlet b = String(localized: "100%% ok")\n',
            "MuseAmp/Resources/Localizable.xcstrings": _xcstrings(
                {
                    "Play %@ by %@": ("Play %@ by %@", "播放 %2$@ 的 %1$@"),
                    "100%% ok": ("100%% ok", "100%% 完成"),
                }
            ),
            "MuseAmpTV/Resources/Localizable.xcstrings": _xcstrings({}),
        },
        False,
        symlinks={"MuseAmpTV/A.swift": "../MuseAmp/A.swift"},
    )
    check(
        "xcstrings-missing-key",
        "xcstrings-parity",
        {
            "MuseAmp/A.swift": 'let a = String(localized: "Missing")\n',
            "MuseAmp/Resources/Localizable.xcstrings": _xcstrings({}),
        },
        True,
    )
    check(
        "xcstrings-spec-mismatch",
        "xcstrings-parity",
        {
            "MuseAmp/Resources/Localizable.xcstrings": _xcstrings({"%lld songs": ("%lld songs", "%@ 首")}),
        },
        True,
    )

    check("unloc-ui-bad", "no-unlocalized-ui-string", {"MuseAmp/Interface/A.swift": 'label.text = "Hello"\n'}, True)
    check("unloc-ui-ok", "no-unlocalized-ui-string", {"MuseAmp/Interface/A.swift": 'label.text = String(localized: "Hello")\nlabel.text = "00:00"\n'}, False)
    check("unloc-ui-allow-ok", "no-unlocalized-ui-string", {"MuseAmp/Interface/Root/BootProgressController.swift": 'statusLabel.text = "Boot Failed"\n'}, False)

    check("licenses-ok", "additional-licenses-single-source", {"Resources/AdditionalLicenses/Foo/LICENSE": ""}, False)
    check("licenses-dup", "additional-licenses-single-source", {"Resources/AdditionalLicenses/Foo/LICENSE": "", "Resources/AdditionalLicenses/Foo/COPYING": ""}, True)

    check("alert-action-raw-bad", "alert-actions-through-helper", {"MuseAmp/A.swift": 'alert.addAction(UIAlertAction(title: t, style: .default))\n'}, True)
    check("alert-action-helper-ok", "alert-actions-through-helper", {"MuseAmp/Extension/Extension+UIAlertController.swift": "let a = UIAlertAction(title: t, style: .default)\n"}, False)
    check("alert-action-tv-ok", "alert-actions-through-helper", {"MuseAmpTV/A.swift": "let a = UIAlertAction(title: t, style: .default)\n"}, False)

    check("alert-preferred-ok", "alert-preferred-action", {"MuseAmp/A.swift": 'let a = UIAlertController(title: t, message: m, preferredStyle: .alert)\na.addAction(title: ok, isPreferred: true)\n'}, False)
    check("alert-preferred-missing-bad", "alert-preferred-action", {"MuseAmp/A.swift": 'let a = UIAlertController(title: t, message: m, preferredStyle: .alert)\na.addAction(title: ok)\n'}, True)
    check("alert-preferred-tv-ok", "alert-preferred-action", {"MuseAmpTV/A.swift": 'let a = UIAlertController(title: t, message: m, preferredStyle: .alert)\n'}, False)

    check("haptic-stored-ok", "haptic-generator-stored", {"MuseAmp/A.swift": "class C { let g = UIImpactFeedbackGenerator(style: .light) }\n"}, False)
    check("haptic-func-bad", "haptic-generator-stored", {"MuseAmp/A.swift": "class C { func tap() { _ = UIImpactFeedbackGenerator(style: .light) } }\n"}, True)
    check("haptic-tv-unguarded-bad", "haptic-generator-stored", {"MuseAmp/Shared.swift": "class C { let g = UIImpactFeedbackGenerator(style: .light) }\n"}, True, symlinks={"MuseAmpTV/Shared.swift": "../MuseAmp/Shared.swift"})
    check("haptic-tv-guarded-ok", "haptic-generator-stored", {"MuseAmp/Shared.swift": "#if os(iOS)\nclass C { let g = UIImpactFeedbackGenerator(style: .light) }\n#endif\n"}, False, symlinks={"MuseAmpTV/Shared.swift": "../MuseAmp/Shared.swift"})

    check("datasource-bad", "no-new-manual-datasource", {"MuseAmp/A.swift": "class C: UITableViewDataSource {}\n"}, True)
    check("datasource-diffable-ok", "no-new-manual-datasource", {"MuseAmp/A.swift": "var ds: UITableViewDiffableDataSource<Int, Int>?\n"}, False)
    check("datasource-allow-ok", "no-new-manual-datasource", {"MuseAmpTV/Interface/NowPlaying/Lyrics/TVLyricTimelineView.swift": "extension T: UITableViewDataSource {}\n"}, False)

    check("ud-bad", "no-new-direct-userdefaults", {"MuseAmp/A.swift": "UserDefaults.standard.bool(forKey: \"x\")\n"}, True)
    check("ud-prefs-ok", "no-new-direct-userdefaults", {"MuseAmp/Application/AppPreferences.swift": "UserDefaults.standard.bool(forKey: \"x\")\n"}, False)
    check("ud-allow-ok", "no-new-direct-userdefaults", {"MuseAmp/Interface/Search/SearchState.swift": "let d: UserDefaults = .standard\n"}, False)

    check("urlsession-ui-bad", "no-raw-urlsession-in-ui", {"MuseAmp/Interface/A.swift": "URLSession.shared\n"}, True)
    check("subsonic-bad", "no-subsonic-service-outside-api", {"MuseAmp/Backend/Other/A.swift": "let s: SubsonicMusicService\n"}, True)
    check("artwork-url-bad", "no-raw-artwork-url", {"MuseAmp/Interface/A.swift": "a.imageURL(width: 600, height: 600)\n"}, True)
    check("artwork-placeholder-bad", "no-raw-artwork-url", {"MuseAmp/Interface/A.swift": 's.replacingOccurrences(of: "{w}", with: "600")\n'}, True)

    check("nscache-ios-bad", "no-nscache-ios", {"MuseAmp/A.swift": "let c = NSCache<NSString, AnyObject>()\n"}, True)
    check("nscache-shared-tv-ok", "no-nscache-ios", {"MuseAmp/Shared.swift": "let c = NSCache<NSString, AnyObject>()\n"}, False, symlinks={"MuseAmpTV/Shared.swift": "../MuseAmp/Shared.swift"})
    check("nscache-tv-ok", "no-nscache-ios", {"MuseAmpTV/A.swift": "let c = NSCache<NSString, AnyObject>()\n"}, False)

    check("scroll-edge-bad", "scroll-view-soft-edge-effects", {"MuseAmp/Interface/A.swift": "let sv = UIScrollView()\n"}, True)
    check("scroll-edge-ok", "scroll-view-soft-edge-effects", {"MuseAmp/Interface/A.swift": "let sv = UIScrollView()\nsv.applySoftEdgeEffects()\n"}, False)

    check("vwa-bad", "no-visual-state-in-viewwillappear", {"MuseAmp/Interface/A.swift": "override func viewWillAppear(_ a: Bool) { v.alpha = 0 }\n"}, True)
    check("vwa-ok", "no-visual-state-in-viewwillappear", {"MuseAmp/Interface/A.swift": "override func viewWillAppear(_ a: Bool) { super.viewWillAppear(a) }\n"}, False)

    check("box-bad", "no-adhoc-concurrency-boxes", {"MuseAmp/A.swift": "final class MyBox: @unchecked Sendable {}\n"}, True)
    check("cooldown-bad", "no-optional-cooldown-date", {"MuseAmp/A.swift": "var lastTapDate: Date?\n"}, True)
    check("wait-short-bad", "test-waits-allow-ci-load", {"MuseAmpTests/A.swift": "try await waitUntil(timeout: 15, done)\n"}, True)
    check("wait-short-duration-bad", "test-waits-allow-ci-load", {"MuseAmpTests/A.swift": "await waitUntil(\"x\", timeout: .seconds(5)) { f(a) }\n"}, True)
    check("wait-default-ok", "test-waits-allow-ci-load", {"MuseAmpTests/A.swift": "try await waitUntil(colors(of: v) != idle)\nfunc waitUntil(timeout: TimeInterval = 30, _ c: () -> Bool) {}\n"}, False)
    check("wait-long-ok", "test-waits-allow-ci-load", {"MuseAmpTests/A.swift": "await waitUntil(timeout: 60) { done }\n"}, False)
    check("wait-deadline-bad", "test-waits-allow-ci-load", {"MuseAmpTests/A.swift": "let deadline = Date().addingTimeInterval(10)\n"}, True)
    check("wait-clock-deadline-bad", "test-waits-allow-ci-load", {"MuseAmpTests/A.swift": "let deadline = ContinuousClock.now + .seconds(5)\n"}, True)
    check("wait-semaphore-bad", "test-waits-allow-ci-load", {"MuseAmpTests/A.swift": "_ = opened.wait(timeout: .now() + 10)\n"}, True)
    check("wait-time-limit-short-bad", "test-waits-allow-ci-load", {"MuseAmpTests/A.swift": "@Suite(.timeLimit(.minutes(1)))\nstruct A { func t() async { await waitUntil { done } } }\n"}, True)
    check("wait-time-limit-long-ok", "test-waits-allow-ci-load", {"MuseAmpTests/A.swift": "@Suite(.timeLimit(.minutes(3)))\nstruct A { func t() async { #expect(await eventually { done }) } }\n"}, False)
    check("time-limit-without-waits-ok", "test-waits-allow-ci-load", {"MuseAmpTests/A.swift": "@Test(.timeLimit(.minutes(1)))\nfunc t() async {}\n"}, False)
    check("wait-deadline-ok", "test-waits-allow-ci-load", {"MuseAmpTests/A.swift": "let deadline = Date().addingTimeInterval(30)\nlet stale = Date().addingTimeInterval(-3600)\nlet deadline2 = Date().addingTimeInterval(timeout)\n"}, False)

    start_site_ok = (
        "func startEngine() {\n"
        "    sessionManager.activateIfNeeded()\n"
        "    engine.play()\n"
        "}\n"
        "func activateIfNeeded() {\n"
        "    setActive(true)\n"
        "}\n"
        "func stop() { setActive(false) }\n"
    )
    check(
        "start-site-ok",
        "playerkit-single-start-site",
        {"MuseAmpPlayerKit/Sources/A.swift": start_site_ok},
        False,
    )
    check(
        "start-site-play-elsewhere",
        "playerkit-single-start-site",
        {"MuseAmpPlayerKit/Sources/A.swift": start_site_ok + "func play() { engine.play() }\n"},
        True,
    )
    check(
        "start-site-activate-in-restore",
        "playerkit-single-start-site",
        {"MuseAmpPlayerKit/Sources/A.swift": start_site_ok + "func restore() { sessionManager.activateIfNeeded() }\n"},
        True,
    )
    check(
        "start-site-session-on-elsewhere",
        "playerkit-single-start-site",
        {"MuseAmpPlayerKit/Sources/A.swift": start_site_ok + "func prepare() { sessionManager.setActive(true) }\n"},
        True,
    )
    check(
        "start-site-missing-activation",
        "playerkit-single-start-site",
        {"MuseAmpPlayerKit/Sources/A.swift": "func startEngine() {\n    engine.play()\n}\n"},
        True,
    )
    check(
        "start-site-comment-ok",
        "playerkit-single-start-site",
        {"MuseAmpPlayerKit/Sources/A.swift": "// engine.play() is called from startEngine()\n"},
        False,
    )

    check(
        "dictionary-pick-bad",
        "no-dictionary-order-pick",
        {"MuseAmp/A.swift": "let t = tasks.values\n    .first(where: { $0.isWaiting })\n"},
        True,
    )
    check("dictionary-pick-keys-bad", "no-dictionary-order-pick", {"MuseAmpTV/A.swift": "let k = map.keys.first\n"}, True)
    check(
        "dictionary-pick-min-ok",
        "no-dictionary-order-pick",
        {"MuseAmp/A.swift": "let t = tasks.values.min { $0.order < $1.order }\nlet a = items.first\n"},
        False,
    )
    check("next-availability-bad", "next-availability-single-source", {"MuseAmp/Interface/A.swift": "b.isEnabled = !snapshot.upcoming.isEmpty\n"}, True)
    check(
        "next-availability-ok",
        "next-availability-single-source",
        {
            "MuseAmp/Interface/A.swift": "let canShuffle = snapshot.upcoming.count > 1\n",
            "MuseAmp/Interface/NowPlaying/ViewModel/ControlIsland/NowPlayingControlIslandViewModel.swift": "!snapshot.upcoming.isEmpty\n",
        },
        False,
    )
    check("fold-api-bad", "fold-api-through-helper", {"MuseAmp/Interface/A.swift": "for r in view.reservedRegions(kind: .division) {}\n"}, True)
    check("fold-hinge-bad", "fold-api-through-helper", {"MuseAmp/Interface/A.swift": "let i = UIHingeInteraction { _, _ in }\n"}, True)
    check(
        "fold-api-helper-ok",
        "fold-api-through-helper",
        {"MuseAmp/Interface/Common/Helpers/UIView+VerticalFold.swift": "reservedRegions(kind: .division)\n"},
        False,
    )
    queue_publish_ok = (
        "func publishQueueChange() {\n"
        "    remoteCommandManager.updateEnabledCommands(queue: queue)\n"
        "    delegate?.musicPlayer(self, didChangeQueue: queue)\n"
        "}\n"
        "func stop() { delegate?.musicPlayer(self, didChangeQueue: queue) }\n"
        "protocol P { func musicPlayer(_ player: MusicPlayer, didChangeQueue snapshot: QueueSnapshot) }\n"
    )
    check(
        "queue-publish-ok",
        "playerkit-queue-change-through-publish",
        {"MuseAmpPlayerKit/Sources/A.swift": queue_publish_ok},
        False,
    )
    check(
        "queue-publish-bad",
        "playerkit-queue-change-through-publish",
        {
            "MuseAmpPlayerKit/Sources/A.swift": queue_publish_ok
            + "func addToQueue() {\n    delegate?.musicPlayer(self, didChangeQueue: queue)\n}\n"
        },
        True,
    )
    check("date-ge-bad", "no-date-ge-le", {"MuseAmpTV/A.swift": "let ok = Date() >= userInteractionDeadline\n"}, True)
    check("date-le-bad", "no-date-ge-le", {"MuseAmp/A.swift": "let ok = blockedUntil <= Date()\n"}, True)
    check("date-now-bad", "no-date-ge-le", {"MuseAmp/A.swift": "let ok = Date.now >= other\n"}, True)
    check("date-interval-ok", "no-date-ge-le", {"MuseAmpTV/A.swift": "let ok = userInteractionDeadline.timeIntervalSinceNow <= 0\n"}, False)
    check("date-dispatch-now-ok", "no-date-ge-le", {"MuseAmp/A.swift": "let ok = t >= .now()\n"}, False)
    check("date-now-interval-ok", "no-date-ge-le", {"MuseAmp/A.swift": "let ok = 0 >= Date.now.timeIntervalSinceNow\n"}, False)
    check("date-clock-now-ok", "no-date-ge-le", {"MuseAmp/A.swift": "let ok = ContinuousClock.now >= t\n"}, False)
    check("wcdb-nil-ternary-bad", "no-wcdb-nil-ternary", {"MuseAmpDatabaseKit/A.swift": "let c: Expression? = all ? nil : Row.Properties.id == x\n"}, True)
    check("wcdb-nil-ternary-map-ok", "no-wcdb-nil-ternary", {"MuseAmpDatabaseKit/A.swift": "let c = ids.map { _ in Row.Properties.id.in(chunk) }\n"}, False)
    check("applog-secret-bad", "no-sensitive-applog", {"MuseAmp/A.swift": 'AppLog.info(self, "pw=\\(password)")\n'}, True)
    check("applog-secret-prefix-bad", "no-sensitive-applog", {"MuseAmp/A.swift": 'AppLog.info(self, "pw=\\(password.prefix(4))")\n'}, True)
    check("applog-secret-meta-ok", "no-sensitive-applog", {"MuseAmp/A.swift": 'AppLog.info(self, "has=\\(password != nil) len=\\(password.count)")\n'}, False)
    check("uiaction-task-bad", "uiaction-task-mainactor", {"MuseAmp/A.swift": 'UIAction(title: "x") { _ in Task { await go() } }\n'}, True)
    check("uiaction-task-ok", "uiaction-task-mainactor", {"MuseAmp/A.swift": 'UIAction(title: "x") { _ in Task { @MainActor in await go() } }\n'}, False)

    check("personal-path-bad", "no-hardcoded-personal-paths", {"MuseAmp/A.swift": f'let p = "{PERSONAL_PATH_PREFIX}alice/repo"\n'}, True)
    check("personal-path-agents-bad", "no-hardcoded-personal-paths", {"AGENTS.md": f"see {PERSONAL_PATH_PREFIX}alice/repo\n"}, True)
    check("personal-path-gitfile-ok", "no-hardcoded-personal-paths", {".git": f"gitdir: {PERSONAL_PATH_PREFIX}alice/repo/.git/worktrees/x\n"}, False)
    check("legacy-wf-bad", "no-legacy-agent-dumps", {".claude/workflows/old.js": ""}, True)
    check("legacy-reviews-bad", "no-legacy-agent-dumps", {}, True, dirs=("Resources/DevKit/reviews",))

    if failures:
        print(f"[fail] self-test: {len(failures)}/{cases} failed:", file=sys.stderr)
        for item in failures:
            print(f"  - {item}", file=sys.stderr)
        return 1
    print(f"[*] self-test passed ({cases} cases across {len(RULES)} rules)")
    return 0


def main(argv: list[str] | None = None) -> int:
    default_root = Path(__file__).resolve().parents[3]
    parser = argparse.ArgumentParser(description="Lint MuseAmp repository rules.")
    parser.add_argument("--root", type=Path, default=default_root, help="Repository root path.")
    parser.add_argument(
        "--rule",
        action="append",
        dest="rules",
        choices=sorted(RULE_MAP),
        help="Run only the named rule (may be repeated).",
    )
    parser.add_argument("--list-rules", action="store_true", help="Print all rule IDs and exit.")
    parser.add_argument("--self-test", action="store_true", help="Run built-in self-tests and exit.")
    args = parser.parse_args(argv)

    if args.list_rules:
        for name, _fn in RULES:
            print(name)
        return 0

    if args.self_test:
        return run_self_test()

    root = args.root.resolve()
    if not root.is_dir():
        print(f"[!] repository root does not exist: {root}", file=sys.stderr)
        return 1

    violations = run_rules(root, selected=args.rules)
    if violations:
        print(f"[!] {len(violations)} repo-rule violation(s):", file=sys.stderr)
        for v in violations:
            print(f"  - {v.format()}", file=sys.stderr)
        return 1

    count = len(args.rules) if args.rules else len(RULES)
    print(f"[*] all {count} repo rules passed ({root.name})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
