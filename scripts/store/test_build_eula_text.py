#!/usr/bin/env python3
"""build_eula_text.py のテスト。実行: python3 scripts/store/test_build_eula_text.py"""
import json
import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

from build_eula_text import OUTPUT_PATH, REPOSITORY_ROOT, eula_text, main  # noqa: E402


class EULATextTests(unittest.TestCase):
    """Markdown の利用規約から、登録する本文への変換を確かめる。"""

    def test_heading_marks_are_removed_and_heading_text_stays(self):
        """見出しは記号だけが外れ、見出しの文は残る。"""
        self.assertEqual(eula_text("# Terms of Use\n\n## Article 1 (Scope)\nBody.\n"), "Terms of Use\n\nArticle 1 (Scope)\nBody.\n")

    def test_html_comment_at_end_of_line_is_removed_with_its_leading_space(self):
        """行末の HTML コメントは、前の空白ごと外れる。"""
        self.assertEqual(eula_text("1. A clause. <!-- source: path/to/file.ts -->\n2. Next.\n"), "1. A clause.\n2. Next.\n")

    def test_text_between_two_html_comments_stays(self):
        """コメントが 2 つある時、間の本文は残る。"""
        self.assertEqual(
            eula_text("First. <!-- a -->\nKept between comments.\nLast. <!-- b -->\n"),
            "First.\nKept between comments.\nLast.\n",
        )

    def test_html_comment_spanning_lines_is_removed(self):
        """複数行にまたがる HTML コメントも外れる。"""
        self.assertEqual(eula_text("Before.<!-- first\nsecond -->\nAfter.\n"), "Before.\nAfter.\n")

    def test_hash_without_a_following_space_is_not_a_heading(self):
        """行頭の # の後に空白が無い行 (#3 のような表記) は見出しとして扱わず、変えない。"""
        self.assertEqual(eula_text("Intro.\n#3 is a reference, not a heading.\n"), "Intro.\n#3 is a reference, not a heading.\n")

    def test_heading_mark_removal_does_not_join_the_next_line(self):
        """# だけの行 (後ろに空白も文も無い) は見出しとして扱わず、次の行とつなげない。"""
        self.assertEqual(eula_text("Intro.\n##\nBody.\n"), "Intro.\n##\nBody.\n")

    def test_hash_in_the_middle_of_a_line_stays(self):
        """行頭でない # (条文の中の番号の表記など) は変えない。"""
        self.assertEqual(eula_text("See item #3 of Article 2.\n"), "See item #3 of Article 2.\n")

    def test_items_all_written_as_one_are_numbered_in_order(self):
        """全項目を「1.」と書いた並びは、並んだ順の番号になる。字下げした箇条書きは並びを切らない。"""
        self.assertEqual(
            eula_text("Intro.\n1. First\n1. Second\n  - nested\n1. Third\n"),
            "Intro.\n1. First\n2. Second\n  - nested\n3. Third\n",
        )

    def test_numbering_restarts_after_a_heading_or_a_paragraph(self):
        """見出しや段落をはさむと、番号は 1 から振り直す。番号どおりに書いた並びは変わらない。"""
        self.assertEqual(
            eula_text("## Article 1\n1. A\n1. B\n\n## Article 2\n1. C\n2. D\n"),
            "Article 1\n1. A\n2. B\n\nArticle 2\n1. C\n2. D\n",
        )

    def test_numbering_restarts_after_a_paragraph_without_a_blank_line(self):
        """空行をはさまずに段落や見出しが続いても、並びはそこで終わり、次の並びは書かれた番号から始まる。"""
        self.assertEqual(
            eula_text("1. A\n1. B\nA paragraph right after the list.\n1. C\n1. D\n## Next\n1. E\n"),
            "1. A\n2. B\nA paragraph right after the list.\n1. C\n2. D\nNext\n1. E\n",
        )

    def test_list_continued_after_a_blank_line_starts_from_its_written_number(self):
        """空行の後に「6.」から書き始めた並びは、6 から 1 ずつ増える。"""
        self.assertEqual(eula_text("1. A\n1. B\n  - nested\n\n6. C\n1. D\n"), "1. A\n2. B\n  - nested\n\n6. C\n7. D\n")

    def test_empty_document_is_rejected(self):
        """本文が空になる入力は登録用の本文にしない。"""
        for markdown in ("", "\n\n", "<!-- only a comment -->\n"):
            with self.assertRaises(ValueError):
                eula_text(markdown)

    def test_current_terms_keep_every_article_and_have_no_marks_left(self):
        """今の docs/Terms-en.md から作った本文に、見出しの記号と HTML コメントが残らず、全部の条の見出しが残る。"""
        markdown = (REPOSITORY_ROOT / "docs" / "Terms-en.md").read_text(encoding="utf-8")
        text = eula_text(markdown)
        self.assertNotIn("<!--", text)
        self.assertFalse([line for line in text.splitlines() if line.startswith("#")])
        for heading in [line[3:] for line in markdown.splitlines() if line.startswith("## ")]:
            self.assertIn(heading, text.splitlines())
        self.assertIn("10. Apple and Apple's subsidiaries are third-party beneficiaries of these Terms.", text)

    def test_main_writes_the_file_that_the_store_config_registers(self):
        """main() は、課金の設定ファイルの eula.agreementTextFile が指す場所に本文を書く。"""
        config_path = REPOSITORY_ROOT / "fastlane" / "in_app_purchases" / "appstore.config.json"
        self.assertEqual(
            (config_path.parent / json.loads(config_path.read_text(encoding="utf-8"))["eula"]["agreementTextFile"]).resolve(),
            OUTPUT_PATH,
        )
        main()
        self.assertEqual(
            OUTPUT_PATH.read_text(encoding="utf-8"),
            eula_text((REPOSITORY_ROOT / "docs" / "Terms-en.md").read_text(encoding="utf-8")),
        )


if __name__ == "__main__":
    unittest.main()
