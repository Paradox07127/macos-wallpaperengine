import argparse
import collections
import concurrent.futures
import dataclasses
import json
import os
import shutil
import re
import subprocess
import sys
import tempfile
import xml.parsers.expat
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
WPE = "Packages/LiveWallpaperProWPE/Sources/"
VENDORED = (WPE + "CFreeType/src/", WPE + "CFreeType/include/freetype/",
            WPE + "CHarfBuzz/src/", WPE + "CWPESDF/vendor/")
CAPTURES = {
    WPE + "CFreeType/include/ft2build.h",
    "Packages/LiveWallpaperProWPE/Tests/Fixtures/ParityScript/baseclasses.js",
    "LiveWallpaperTests/Fixtures/workshop/browse_trend7_p1.html",
    "LiveWallpaperTests/Fixtures/workshop/creator_empty_page.html",
}
LANGUAGES = {
    ".swift": "swift", ".metal": "cpp", ".c": "c", ".h": "cpp", ".cc": "cpp",
    ".cpp": "cpp", ".hpp": "cpp", ".hh": "cpp", ".m": "objc", ".mm": "cpp",
    ".py": "python", ".sh": "bash", ".bash": "bash", ".js": "javascript",
    ".ts": "typescript", ".css": "css", ".html": "html", ".yaml": "yaml",
    ".yml": "yaml", ".xcconfig": "cpp", ".xcproj": "json", ".modulemap": "cpp",
    ".xml": "xml", ".plist": "xml", ".xcscheme": "xml", ".entitlements": "xml",
    ".xcprivacy": "xml",
}
UNSAFE_DECLARATION = re.compile(r"@unchecked\s+Sendable|nonisolated\(unsafe\)")


@dataclasses.dataclass(frozen=True)
class Comment:
    line: int
    end: int
    text: str


def language(path):
    if path.startswith(VENDORED) or path in CAPTURES:
        return None
    name = Path(path).name
    if name in ("Makefile", "GNUmakefile") or name.endswith(".mk"):
        return "make"
    if name in (".gitignore", ".gitattributes", ".swiftformat"):
        return "hash-lines"
    return LANGUAGES.get(Path(path).suffix.lower())


def syntax_comments(lang, data):
    cmd = ["ast-grep", "run", "--lang", lang, "--kind", "comment", "--stdin", "--json=stream"]
    result = subprocess.run(cmd, input=data, capture_output=True)
    if result.returncode not in (0, 1):
        raise ValueError(result.stderr.decode(errors="replace"))
    for record in result.stdout.splitlines():
        match = json.loads(record)
        span = match["range"]
        yield Comment(span["start"]["line"] + 1, span["end"]["line"] + 1, match["text"])


def build_swift_reader(directory):
    if sys.platform == "darwin":
        compiler = subprocess.check_output(["xcrun", "--find", "swiftc"], text=True).strip()
    else:
        compiler = shutil.which("swiftc")
        if not compiler:
            raise ValueError("swiftc is required to read Swift comments")
    host = str(Path(compiler).resolve().parents[1] / "lib/swift/host")
    binary = Path(directory) / "swift-comments"
    driver = ["xcrun", "--sdk", "macosx", "swiftc"] if sys.platform == "darwin" else [compiler]
    subprocess.run([*driver, "-I", host, "-L", host, "-Xlinker", "-rpath", "-Xlinker", host,
                    "-module-cache-path", str(Path(directory) / "modules"),
                    str(Path(__file__).with_name("swift_comment_tokens.swift")), "-o", binary], check=True)
    return binary


def swift_comments(binary, data):
    rows = json.loads(subprocess.check_output([binary], input=data))
    return [Comment(row["line"], row["line"] + row["text"].count("\n"), row["text"]) for row in rows]


def xml_comments(data):
    if data.startswith(b"bplist00"):
        return []
    parser = xml.parsers.expat.ParserCreate()
    found = []

    def visit(text):
        line = parser.CurrentLineNumber
        found.append(Comment(line, line + text.count("\n"), "<!--" + text + "-->"))

    parser.CommentHandler = visit
    parser.Parse(data, True)
    return found


def make_comments(data):
    lines = data.decode().splitlines()
    recipes = []
    continued_recipe = continued_comment = False
    for index, line in enumerate(lines, 1):
        if continued_comment:
            yield Comment(index, index, line)
            continued_comment = line.endswith("\\")
            recipes.append("")
            continue
        rule, separator, recipe = line.partition(";")
        inline = separator and re.match(r"^[^:#=]+:(?![=])[^#]*$", rule)
        if line.startswith("\t") or continued_recipe or inline:
            command = recipe if inline and not (line.startswith("\t") or continued_recipe) else line.removeprefix("\t")
            if not continued_recipe:
                command = command.lstrip().lstrip("@-+")
            recipes.append(command)
            continued_recipe = line.endswith("\\")
            continue
        recipes.append("")
        match = re.search(r"(?<!\\)(?:\\\\)*(#.*)", line)
        if match:
            yield Comment(index, index, match[1])
            continued_comment = line.endswith("\\")
    yield from syntax_comments("bash", "\n".join(recipes).encode())


def comments(path, data, reader):
    lang = language(path)
    if lang == "swift":
        found = swift_comments(reader, data)
    elif lang == "xml":
        found = xml_comments(data)
    elif lang == "make":
        found = make_comments(data)
    elif lang == "hash-lines":
        found = [Comment(i, i, line) for i, line in enumerate(data.decode().splitlines(), 1)
                 if line.startswith("#")]
    else:
        found = syntax_comments(lang, data)
    for item in found:
        if item.line == 1 and lang in ("bash", "python", "javascript") and re.fullmatch(r"#!/[^\n]+", item.text):
            continue
        if item.line == 1 and Path(path).name == "Package.swift" and re.fullmatch(r"//\s*swift-tools-version:\s*[\d.]+\s*", item.text):
            continue
        yield item


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT)


def paths(*args):
    return [os.fsdecode(p) for p in git(*args).split(b"\0") if p]


def workfile(path):
    file = ROOT / path
    if file.is_symlink() or not file.is_file():
        return None
    return file.read_bytes()


def inventory(path, reader, revision):
    data = git("show", f"{revision}:{path}") if revision else workfile(path)
    if data is None:
        return path, []
    try:
        return path, list(comments(path, data, reader))
    except (ValueError, OSError, xml.parsers.expat.ExpatError) as exc:
        raise ValueError(f"{path}: {exc}") from exc


def changes(base):
    entries = iter(paths("diff", "--name-status", "-z", "--no-renames", base, "--"))
    for status, path in zip(entries, entries):
        if language(path):
            yield path, status != "A", status != "D"
    for path in paths("ls-files", "--others", "--exclude-standard", "-z"):
        if language(path):
            yield path, False, True


def code_before(lines, item):
    return lines[item.line - 1].partition(item.text.partition("\n")[0])[0]


def documents_unsafe_declaration(lines, item, starts):
    code = code_before(lines, item)
    end = item.end
    while not code.strip():
        following = starts.get(end + 1)
        if not following:
            return end < len(lines) and bool(UNSAFE_DECLARATION.search(lines[end]))
        code = code_before(lines, following)
        end = following.end
    return bool(UNSAFE_DECLARATION.search(code))


def delta(base, change, reader):
    path, existed, exists = change
    old = git("show", f"{base}:{path}") if existed else b""
    new = workfile(path) if exists else None
    if old == new:
        return {}, []
    try:
        remaining = collections.Counter((language(path), c.text) for c in comments(path, old, reader)) if old else {}
        added = []
        found = list(comments(path, new, reader)) if new else []
        lines = new.decode().splitlines() if new else []
        starts = {item.line: item for item in reversed(found)}
        for item in found:
            key = (language(path), item.text)
            if remaining.get(key, 0):
                remaining[key] -= 1
            elif not documents_unsafe_declaration(lines, item, starts):
                added.append((key, path, item.line))
        return remaining, added
    except (ValueError, OSError, xml.parsers.expat.ExpatError) as exc:
        raise ValueError(f"{path}: {exc}") from exc


def violations(deltas):
    removed = collections.Counter()
    added = []
    for remaining, new in deltas:
        removed.update(remaining)
        added.extend(new)
    for key, path, line in added:
        if removed[key]:
            removed[key] -= 1
        else:
            first_line = key[1].partition("\n")[0]
            yield f"{path}:{line}: {first_line}"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", help="Git baseline for lint or immutable tree to inventory")
    parser.add_argument("--inventory", action="store_true", help="emit JSON lines for individual comment tokens")
    parser.add_argument("paths", nargs="*", help="limit inventory to these Git pathspecs")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory, concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
        if args.inventory:
            revision = git("rev-parse", "--verify", f"{args.base}^{{tree}}").decode().strip() if args.base else None
            if revision:
                files = paths("ls-tree", "-rz", "--name-only", revision, "--", *args.paths)
            else:
                files = paths("ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", *args.paths)
            files = [f for f in sorted(set(files)) if language(f)]
            reader = build_swift_reader(directory) if any(language(f) == "swift" for f in files) else None
            for path, items in pool.map(lambda f: inventory(f, reader, revision), files):
                for item in items:
                    print(json.dumps(dict(path=path, **dataclasses.asdict(item)), ensure_ascii=False))
            return 0
        if args.paths:
            parser.error("paths require --inventory")
        base = git("rev-parse", "--verify", f"{args.base or 'HEAD'}^{{tree}}").decode().strip()
        changed = list(changes(base))
        reader = build_swift_reader(directory) if any(language(path) == "swift" for path, _, _ in changed) else None
        findings = list(violations(pool.map(lambda change: delta(base, change, reader), changed)))
    for message in findings:
        print(message)
    print(f"Comment ratchet: {len(findings)} new or rewritten comment(s)")
    return int(bool(findings))


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        sys.exit(f"Comment scan failed: {exc}")
