import plistlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import comment_ratchet as ratchet


class CommentRatchetTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.temp.cleanup)
        cls.reader = ratchet.build_swift_reader(cls.temp.name)

    def texts(self, path, source):
        return [c.text for c in ratchet.comments(path, source.encode(), self.reader)]

    def test_language_boundaries(self):
        swift = 'let samples = ["/**", " * sample", " */"]\nlet url = #"https://host"# // note\n/* outer /* nested */ end */'
        self.assertEqual(self.texts("a.swift", swift), ["// note", "/* outer /* nested */ end */"])
        self.assertEqual(self.texts("Package.swift", "// swift-tools-version: 6.0\n// note"), ["// note"])
        self.assertEqual(self.texts("s.sh", "#!/bin/sh\ncat <<'END'\n# data\nEND\necho '# value' # note"), ["# note"])
        self.assertEqual(self.texts("p.py", '"""# docs"""\nx = "#value"  # note'), ["# note"])
        self.assertEqual(self.texts("c.cpp", 'auto s = R"tag(/* literal */)tag"; /* note */'), ["/* note */"])
        self.assertEqual(self.texts("ci.yml", 'run: |\n  echo "# data"\n# note'), ["# note"])
        self.assertEqual(self.texts("a.plist", '<a><![CDATA[<!-- data -->]]><!-- note --></a>'), ["<!-- note -->"])
        self.assertEqual(self.texts("Makefile", "key := a\\#b # cfg\nall: ; echo '#' # shell\n\t@# more"),
                         ["# cfg", "# shell", "# more"])
        self.assertIsNone(ratchet.language(ratchet.WPE + "CHarfBuzz/src/hb.h"))
        self.assertEqual(ratchet.language(ratchet.WPE + "CFreeType/include/CFreeTypeShim.h"), "cpp")
        self.assertEqual(ratchet.language("LiveWallpaperTests/Fixtures/workshop/challenge_page.html"), "html")

    def test_git_preserves_moves_and_rejects_replacements_and_copies(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(ratchet, "ROOT", Path(tmp)):
            root = Path(tmp)
            ratchet.git("init", "--quiet")
            old = root / "old.swift"
            old.write_text("// move\n// retired\n")
            ratchet.git("add", ".")
            ratchet.git("-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                        "-c", "commit.gpgsign=false", "commit", "--quiet", "-m", "fixture")
            base = ratchet.git("rev-parse", "HEAD").decode().strip()
            old.unlink()
            moved = root / "new name.swift"
            moved.write_text("// move\n")

            def findings():
                return list(ratchet.violations(ratchet.delta(base, change, self.reader)
                                               for change in ratchet.changes(base)))

            self.assertEqual(findings(), [])
            moved.write_text("// move\n// replacement\n// move\n")
            ratchet.git("add", "-A")
            self.assertEqual(findings(), ["new name.swift:2: // replacement", "new name.swift:3: // move"])

    def changed_findings(self, name, data):
        with tempfile.TemporaryDirectory() as tmp, patch.object(ratchet, "ROOT", Path(tmp)):
            (Path(tmp) / "a.swift").write_text("let a = 1\n")
            ratchet.git("init", "--quiet")
            ratchet.git("add", ".")
            ratchet.git("-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                        "-c", "commit.gpgsign=false", "commit", "--quiet", "-m", "fixture")
            base = ratchet.git("rev-parse", "HEAD").decode().strip()
            (Path(tmp) / name).write_bytes(data)
            return list(ratchet.violations(ratchet.delta(base, change, self.reader)
                                           for change in ratchet.changes(base)))

    def unsafe_findings(self, source):
        return self.changed_findings("a.swift", source.encode())

    def test_binary_property_list_has_no_comments(self):
        data = plistlib.dumps({"key": b"\xff\xfe"}, fmt=plistlib.FMT_BINARY)
        self.assertEqual(self.changed_findings("b.plist", data), [])

    def test_comments_on_unsafe_declarations_pass(self):
        source = ("// guarded by lock\n/// shared\nnonisolated(unsafe) var cache = 0\n"
                  "final class Box: @unchecked Sendable {} // immutable\n"
                  "/* lock */ nonisolated(unsafe) var inline = 0\n"
                  "// immutable\n@available(macOS 14, *)\nfinal class Late: @unchecked Sendable {}\n"
                  "// immutable\nfinal class Wrapped:\n    @unchecked Sendable {}\n")
        self.assertEqual(self.unsafe_findings(source), [])

    def test_comments_on_other_declarations_fail(self):
        self.assertEqual(self.unsafe_findings("// note\nvar cache = 0\n"), ["a.swift:1: // note"])
        self.assertEqual(self.unsafe_findings("/* note */ var y = 0\nnonisolated(unsafe) var x = 0\n"),
                         ["a.swift:1: /* note */"])
        self.assertEqual(self.unsafe_findings('// note\nlet text = "@unchecked Sendable"\n'),
                         ["a.swift:1: // note"])
        self.assertEqual(self.unsafe_findings("final class Box: @unchecked Sendable {\n    // note\n    var y = 0\n}\n"),
                         ["a.swift:2: // note"])
        self.assertEqual(self.changed_findings("p.py", b'# note\nPATTERN = "@unchecked Sendable"\n'),
                         ["p.py:1: # note"])

    def test_blank_line_breaks_unsafe_declaration_comment(self):
        source = "// guarded by lock\n\nnonisolated(unsafe) var cache = 0\n"
        self.assertEqual(self.unsafe_findings(source), ["a.swift:1: // guarded by lock"])


if __name__ == "__main__":
    unittest.main()
