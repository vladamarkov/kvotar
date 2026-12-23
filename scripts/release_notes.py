"""Check pending notes and collect them for the next release."""
from pathlib import Path
import re
import subprocess
import sys

FOLDER = Path("docs/changes")


def require(condition, message):
    if not condition:
        sys.exit(f"prepare_release: {message}")


def collect(changelog, releasing=False):
    """Keep existing Unreleased bullets first while older branches are landing."""
    lines = Path(changelog).read_text(encoding="utf-8").splitlines(keepends=True)
    titles = [i for i, line in enumerate(lines) if line.strip() == "## Unreleased"]
    require(len(titles) == 1 and lines[titles[0]].rstrip() == "## Unreleased",
            f"expected one ## Unreleased heading in {changelog}")
    start = titles[0] + 1
    end = next((i for i in range(start, len(lines)) if lines[i].startswith("## ")), len(lines))
    while start < end and not lines[start].strip():
        start += 1
    legacy = "".join(lines[start:end]).rstrip("\n")
    entries = []
    seen = {}

    def add(text, source):
        rows = text.splitlines()
        require(rows and rows[0].startswith("- ") and rows[0][2:].strip()
                and all(row.startswith("  ") and row.strip() for row in rows[1:])
                and not any(c in text for c in ("\x00", "\r")), f"expected one Markdown bullet in {source}")
        key = " ".join(text.split())
        require(key not in seen, f"duplicate entry in {source} and {seen.get(key)}")
        seen[key] = source
        entries.append(text)

    if legacy:
        for entry in re.split(r"\n+(?=- )", legacy):
            add(entry, changelog)

    require(FOLDER.is_dir() and not FOLDER.is_symlink(), f"invalid directory {FOLDER}")
    guide = FOLDER / "README.md"
    require(guide.is_file() and not guide.is_symlink(), f"expected the guide at {guide}")
    notes = {}
    for path in sorted(FOLDER.iterdir()):
        if path.name in ("README.md", ".DS_Store"):
            continue
        require(re.fullmatch(r"[a-z0-9]+(-[a-z0-9]+)*\.md", path.name)
                and not path.is_symlink() and path.is_file(), f"invalid note path {path}")
        notes[path] = path.read_bytes()
        try:
            text = notes[path].decode("utf-8")
        except UnicodeDecodeError:
            sys.exit(f"prepare_release: expected UTF-8 in {path}")
        add(text.replace("\r\n", "\n").rstrip("\n"), path)

    if releasing:
        tracked = subprocess.check_output(["git", "ls-files", "-z", "--", FOLDER]).split(b"\0")
        expected = {str(p).encode() for p in notes} | {b"docs/changes/README.md"}
        require(set(tracked[:-1]) == expected, "pending files differ from tracked files in docs/changes")
        require(entries, "no pending changes to release")

    # Preserve the original section verbatim when only older entries are pending.
    body = "".join(lines[start:])
    if notes:
        body = "\n".join(entries) + "\n\n" + "".join(lines[end:])
    return "".join(lines[:start]), body, notes


if __name__ == "__main__":
    collect("CHANGELOG.md")
