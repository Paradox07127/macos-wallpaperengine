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


if __name__ == "__main__":
    unittest.main()
