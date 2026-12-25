#!/usr/bin/env python3
"""App Store Connect に登録する利用規約の本文を、docs/Terms-en.md から作る。

App Store Connect API は利用規約の本文 (agreementText) を 1 つの文字列として保存する。登録の後に API で読み直すと、
渡した文字列と 1 バイトも違わなかった (2026-12-24 の実測)。Markdown として整形されるという記載は API のリファレンス
(https://developer.apple.com/documentation/appstoreconnectapi/enduserlicenseagreement ) に無いため、
Markdown の記法が文字のまま読まれても意味が通る本文にする:

- 行頭の見出しの記号 (# と、それに続く空白) を外す
- 根拠のコードの場所を書いた HTML コメントを外す
- 番号付きの項目を、Markdown が表示する時の番号 (最初の項目の番号から 1 ずつ増える) に振り直す (元の文書は全項目を「1.」と書く条がある)

条文そのものは変えない。

使い方: python3 scripts/store/build_eula_text.py (出力先は OUTPUT_PATH)。
冪等: 入力が同じなら同じ内容を書き直すだけ。
"""
import pathlib
import re

# このリポジトリの最上位のディレクトリ (このファイルは scripts/store/ にある)。
REPOSITORY_ROOT = pathlib.Path(__file__).resolve().parents[2]
# 登録する利用規約の原文。登録する本文は全地域で 1 つ (fastlane/in_app_purchases/appstore.config.json の eula.territories) のため、
# アプリが日本語以外の表示言語で開く規約 (Alarmify/Features/Settings/LegalLinks.swift) と同じ英語版にする。
INPUT_PATH = REPOSITORY_ROOT / "docs" / "Terms-en.md"
# fastlane/in_app_purchases/appstore.config.json の eula.agreementTextFile と同じ場所 (test_build_eula_text.py が一致を確かめる)。
OUTPUT_PATH = REPOSITORY_ROOT / "tmp" / "eula" / "Terms-en.txt"


def renumbered_lines(lines: list[str]) -> list[str]:
    """行頭が「数字.」の項目を、続いて並ぶ項目の中での順番の番号に振り直した行を返す。

    並びの最初の項目に書かれた番号から始め、続く項目は 1 ずつ増やす (空行の後に「6.」から続ける書き方に合わせる)。
    字下げした行 (項目の下の箇条書き) は項目の並びを切らず、それ以外の行 (空行・段落・見出し) で並びを終える。
    これはこのスクリプトの規則で、Markdown の仕様の全部 (字下げの幅で親子を決める規則など) は写していない。
    """
    renumbered = []
    position = 0
    for line in lines:
        written_number = re.match(r"(\d+)\.\s", line)
        if written_number:
            position = position + 1 if position else int(written_number.group(1))
            renumbered.append(re.sub(r"^\d+", str(position), line))
            continue
        if not line.startswith((" ", "\t")):
            position = 0
        renumbered.append(line)
    return renumbered


def eula_text(markdown: str) -> str:
    """Markdown の利用規約から、HTML コメントと行頭の見出しの記号を外し、項目の番号を振り直した本文を返す。

    本文が空になる入力 (空の文書・コメントだけの文書) は ValueError にする (空の規約を登録させないため)。
    """
    text = "\n".join(
        renumbered_lines(re.sub(r"^#+[ \t]+", "", re.sub(r"[ \t]*<!--.*?-->", "", markdown, flags=re.S), flags=re.M).strip().split("\n"))
    )
    if not text:
        raise ValueError("利用規約の本文が空です")
    return text + "\n"


def main() -> None:
    """INPUT_PATH を読み、OUTPUT_PATH に書く。"""
    OUTPUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    OUTPUT_PATH.write_text(eula_text(INPUT_PATH.read_text(encoding="utf-8")), encoding="utf-8")
    print(OUTPUT_PATH)


if __name__ == "__main__":
    main()
