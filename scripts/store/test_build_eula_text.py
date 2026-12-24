#!/usr/bin/env python3
"""build_eula_text.py の本文の変換のテスト。実行: python3 scripts/store/test_build_eula_text.py"""
import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

from build_eula_text import REPOSITORY_ROOT, eula_text  # noqa: E402


class EulaTextTests(unittest.TestCase):
    """Markdown の利用規約から、登録する本文への変換を確かめる。"""

    def test_heading_marks_are_removed_and_heading_text_stays(self):
        """見出しは記号だけが外れ、見出しの文は残る。"""
        self.assertEqual(eula_text("# Terms of Use\n\n## Article 1 (Scope)\nBody.\n"), "Terms of Use\n\nArticle 1 (Scope)\nBody.\n")

    def test_html_comment_at_end_of_line_is_removed_with_its_leading_space(self):
        """行末の HTML コメントは、前の空白ごと外れる。"""
        self.assertEqual(eula_text("1. A clause. <!-- source: path/to/file.ts -->\n2. Next.\n"), "1. A clause.\n2. Next.\n")

    def test_html_comment_spanning_lines_is_removed(self):
        """複数行にまたがる HTML コメントも外れる。"""
        self.assertEqual(eula_text("Before.<!-- first\nsecond -->\nAfter.\n"), "Before.\nAfter.\n")

    def test_hash_in_the_middle_of_a_line_stays(self):
        """行頭でない # (条文の中の番号の表記など) は変えない。"""
        self.assertEqual(eula_text("See item #3 of Article 2.\n"), "See item #3 of Article 2.\n")

    def test_text_without_marks_is_unchanged_except_for_trailing_newline(self):
        """記号もコメントも無い本文は、末尾の改行を 1 つに揃えるだけで変えない。"""
        self.assertEqual(eula_text("Plain line.\n\n\n"), "Plain line.\n")

    def test_current_terms_have_no_marks_left_and_keep_the_app_store_article(self):
        """今の docs/Terms-en.md から作った本文に、見出しの記号と HTML コメントが残らず、App Store の条が残る。"""
        text = eula_text((REPOSITORY_ROOT / "docs" / "Terms-en.md").read_text(encoding="utf-8"))
        self.assertNotIn("<!--", text)
        self.assertFalse([line for line in text.splitlines() if line.startswith("#")])
        self.assertIn("Article 23 (Terms for Apps Obtained Through the App Store)", text)


if __name__ == "__main__":
    unittest.main()
