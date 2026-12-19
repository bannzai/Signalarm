import { readdirSync, readFileSync } from "node:fs";
import { join, relative } from "node:path";
import ts from "typescript";
import { describe, expect, it } from "vitest";

/** 応答の error.message に出る文の 1 つ。どのファイルの何行目の、どの式かを指す */
interface ErrorMessageSite {
  /** src からの相対パスと行番号 (`lib/errors.ts:62` の形) */
  location: string;
  /** message になる式のソースの文字列 (文字列リテラルなら引用符を含む) */
  text: string;
}

// package.json に "type": "module" が無く、tsc はテストを CommonJS として型検査するため import.meta ではなく __dirname を使う
const srcDir = join(__dirname, "..", "src");

/** 日本語の文字 (ひらがな・カタカナ・漢字・全角の記号) */
const japaneseCharacter = /[\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Han}\u3000-\u303f\uff00-\uffef]/u;

/** dir の下 (下位のディレクトリを含む) にある .ts ファイルの絶対パスを返す */
function sourceFiles(dir: string): string[] {
  return readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const path = join(dir, entry.name);
    if (entry.isDirectory()) {
      return sourceFiles(path);
    }
    return entry.name.endsWith(".ts") ? [path] : [];
  });
}

/**
 * 応答の error.message になる式を集める。
 * `new ApiError(status, code, message)` の message と、オブジェクトの `message` プロパティ
 * (zod の検査の文は badRequestFromZod で、errors.ts の固定の応答はそのまま error.message になる)
 */
function errorMessageSites(): ErrorMessageSite[] {
  const sites: ErrorMessageSite[] = [];
  for (const path of sourceFiles(srcDir)) {
    const source = ts.createSourceFile(path, readFileSync(path, "utf8"), ts.ScriptTarget.Latest, true);
    const push = (node: ts.Node) => {
      const { line } = source.getLineAndCharacterOfPosition(node.getStart(source));
      sites.push({ location: `${relative(srcDir, path)}:${line + 1}`, text: node.getText(source) });
    };
    const visit = (node: ts.Node) => {
      if (ts.isNewExpression(node) && ts.isIdentifier(node.expression) && node.expression.text === "ApiError") {
        const message = node.arguments?.[2];
        if (message) {
          push(message);
        }
      }
      if (ts.isPropertyAssignment(node) && ts.isIdentifier(node.name) && node.name.text === "message") {
        push(node.initializer);
      }
      ts.forEachChild(node, visit);
    };
    visit(source);
  }
  return sites;
}

describe("日本語の文字の判定", () => {
  it.each([
    ["ひらがな", "fire_at を指定してください"],
    ["カタカナ", "API トークン"],
    ["漢字", "内部エラー"],
    ["全角の括弧", "App Check token（required）"],
  ])("%s を含む文を日本語と判定する", (_label, text) => {
    expect(japaneseCharacter.test(text)).toBe(true);
  });

  it.each([
    ["英文", "Internal error"],
    ["記号と例の値を含む英文", 'device_id must not contain "/" (e.g. Asia/Tokyo, 2026-09-03T07:00:00Z)'],
    ["ラテン文字の発音記号", "Café résumé"],
  ])("%s は日本語と判定しない", (_label, text) => {
    expect(japaneseCharacter.test(text)).toBe(false);
  });
});

describe("API の応答の error.message", () => {
  it("ApiError の message と固定の応答の message を集める", () => {
    const texts = errorMessageSites().map((site) => site.text);
    expect(texts).toContain('"Internal error"');
    expect(texts).toContain('"Endpoint not found"');
    expect(texts).toContain("`${APP_CHECK_HEADER} header (App Check token) is required`");
    expect(texts).toContain('"Specify exactly one of fire_at or fire_in"');
  });

  it("英語で書かれ、日本語の文字を含まない", () => {
    expect(errorMessageSites().filter((site) => japaneseCharacter.test(site.text))).toEqual([]);
  });
});
