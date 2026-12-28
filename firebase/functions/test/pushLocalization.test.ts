import { existsSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { describe, expect, it } from "vitest";
import { alarmPushBodyLocKeys, buildAlarmMessage, type AlarmPushInput } from "../src/lib/push.js";

/** ひらがな・カタカナ・CJK 統合漢字 */
const japaneseCharacters = /[\u3040-\u30ff\u4e00-\u9fff]/;

/** 登録の指示に付ける発火時刻。本文の言語に関わらない任意の時刻 */
const fireAt = new Date("2026-09-03T07:00:00Z");

/** notification-service の配送経路で、渡した指示の push を組み立てる */
function visibleMessage(input: Pick<AlarmPushInput, "action" | "fireAt" | "title">) {
  return buildAlarmMessage({
    fcmToken: "fcm-token",
    id: "3B0E0C6E-9F1B-4C0A-9E7D-1F2A3B4C5D6E",
    silent: false,
    generation: new Date("2026-09-02T00:00:00Z"),
    sound: null,
    tokenID: "token-1",
    mode: "notification-service",
    ...input,
  });
}

/** アプリの String Catalog。loc-key は端末がこのカタログ (ビルド後の Localizable.strings) から本文を引く */
interface StringCatalog {
  /** キーを書いた開発言語。この言語ではキーそのものが表示される文になる */
  sourceLanguage: string;
  /** キーごとの言語別の訳 */
  strings: Record<string, { localizations?: Record<string, { stringUnit?: { value: string } }> }>;
}

/** 実行時の作業ディレクトリ (firebase/functions/ か firebase/) の差を吸収して、リポジトリの Alarmify/Localizable.xcstrings を探す */
function findCatalogPath(): string {
  let directory = process.cwd();
  // リポジトリのルートは firebase/functions/ から 2 つ上。firestoreRules.test.ts と同じ上限で探す
  for (let depth = 0; depth < 5; depth += 1) {
    const candidate = join(directory, "Alarmify", "Localizable.xcstrings");
    if (existsSync(candidate)) {
      return candidate;
    }
    directory = dirname(directory);
  }
  throw new Error("Alarmify/Localizable.xcstrings が見つかりません");
}

/** リポジトリの Alarmify/Localizable.xcstrings の中身 */
const catalog = JSON.parse(readFileSync(findCatalogPath(), "utf8")) as StringCatalog;

/** カタログから引いた表示言語の本文。開発言語 (en) はキーそのものを訳として使うため、訳が無ければキーを返す */
function displayedBody(key: string, language: string): string {
  return catalog.strings[key]?.localizations?.[language]?.stringUnit?.value ?? key;
}

/**
 * 表示言語が language の端末に出る通知の本文。
 * alert に body があればそのまま、loc-key があればカタログから引いた文 (APNs の loc-key の仕様) を返す
 */
function displayedNotificationBody(input: Pick<AlarmPushInput, "action" | "fireAt" | "title">, language: string): string {
  const alert = visibleMessage(input).apns?.payload?.aps.alert;
  if (typeof alert !== "object") {
    throw new Error("visible push には alert の辞書が要る");
  }
  if (alert.locKey !== undefined) {
    return displayedBody(alert.locKey, language);
  }
  if (alert.body === undefined) {
    throw new Error("alert に body も loc-key も無い");
  }
  return alert.body;
}

describe("登録と取り消しの通知の本文", () => {
  for (const each of [
    { name: "タイトル無しの登録", input: { action: "schedule", fireAt, title: null }, ja: "アラームを登録しました" },
    { name: "取り消し", input: { action: "cancel", fireAt: null, title: null }, ja: "アラームを取り消しました" },
    // 空の本文の通知を出さないため、空文字のタイトルはタイトル無しと同じに扱う (PR #246 の仕様)
    { name: "空文字のタイトルの登録", input: { action: "schedule", fireAt, title: "" }, ja: "アラームを登録しました" },
    // 取り消しの通知は、登録時のタイトルが付いていても取り消しの本文にする
    { name: "タイトル付きの取り消し", input: { action: "cancel", fireAt: null, title: "Deploy finished" }, ja: "アラームを取り消しました" },
  ] as const) {
    it(`${each.name}は固定の本文を送らず、アプリのカタログのキーで表示言語の本文を引かせる`, () => {
      const alert = visibleMessage(each.input).apns?.payload?.aps.alert;
      if (typeof alert !== "object" || alert === undefined) {
        throw new Error("visible push には alert の辞書が要る");
      }
      expect(alert.body).toBeUndefined();
      expect(alert.locKey).toBeDefined();
      expect(JSON.stringify(alert)).not.toMatch(japaneseCharacters);
      expect(catalog.strings[alert.locKey as string]).toBeDefined();
    });

    it(`表示言語が English の時、${each.name}の本文に日本語の文字が無い`, () => {
      expect(catalog.sourceLanguage).toBe("en");
      expect(displayedNotificationBody(each.input, "en")).not.toMatch(japaneseCharacters);
    });

    it(`表示言語が日本語の時、${each.name}の本文が日本語で出る`, () => {
      expect(displayedNotificationBody(each.input, "ja")).toBe(each.ja);
    });
  }

  it("タイトルを付けた登録の本文は、送られた title のまま出す", () => {
    const input = { action: "schedule", fireAt, title: "Deploy finished" } as const;
    expect(visibleMessage(input).apns?.payload?.aps.alert).toEqual({ title: "Signalarm", body: "Deploy finished" });
    expect(displayedNotificationBody(input, "en")).toBe("Deploy finished");
    expect(displayedNotificationBody(input, "ja")).toBe("Deploy finished");
  });

  it("本文のキーはすべてカタログに日本語の訳がある", () => {
    for (const key of Object.values<string>(alarmPushBodyLocKeys)) {
      expect(displayedBody(key, "ja")).toMatch(japaneseCharacters);
    }
  });
});
