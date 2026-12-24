#!/usr/bin/env python3
"""App Store Connect に登録する利用規約の本文を、docs/Terms-en.md から作る。

App Store は利用規約を整形せずそのまま表示するため、Markdown の見出しの記号と、
根拠のコードの場所を書いた HTML コメントを外した文にする。条文そのものは変えない。

使い方: python3 scripts/store/build_eula_text.py
出力: tmp/eula/Terms-en.txt (fastlane/in_app_purchases/appstore.config.json の eula.agreementTextFile が指す)。
冪等: 入力が同じなら同じ内容を書き直すだけ。
"""
import pathlib
import re

REPOSITORY_ROOT = pathlib.Path(__file__).resolve().parents[2]


def eula_text(markdown: str) -> str:
    """Markdown の利用規約から、HTML コメントと行頭の見出しの記号を外した本文を返す。"""
    return re.sub(r"^#+\s*", "", re.sub(r"\s*<!--.*?-->", "", markdown, flags=re.S), flags=re.M).strip() + "\n"


def main() -> None:
    """docs/Terms-en.md を読み、tmp/eula/Terms-en.txt に書く。"""
    output_path = REPOSITORY_ROOT / "tmp" / "eula" / "Terms-en.txt"
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(eula_text((REPOSITORY_ROOT / "docs" / "Terms-en.md").read_text(encoding="utf-8")), encoding="utf-8")
    print(output_path)


if __name__ == "__main__":
    main()
