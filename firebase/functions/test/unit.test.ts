import { Timestamp } from "firebase-admin/firestore";
import { afterEach, describe, expect, it, vi } from "vitest";
import type { Message, Messaging, TokenMessage } from "firebase-admin/messaging";
import {
  API_TOKEN_PREFIX,
  displayPrefix,
  generateApiToken,
  hashApiToken,
  hashEquals,
  parseBearerToken,
} from "../src/lib/apiToken.js";
import { devicePushesOf } from "../src/lib/alarmDelivery.js";
import { parseAppCheckEnforcementMode } from "../src/lib/appCheck.js";
import { crashlyticsNewFatalIssueToSlack } from "../src/lib/crashlyticsAlert.js";
import { effectivePlan, monthKey } from "../src/lib/plan.js";
import {
  buildAlarmMessage,
  createFcmPushSender,
  FCM_UNREGISTERED_ERROR_CODE,
  parsePushDeliveryMode,
  toIso8601Seconds,
} from "../src/lib/push.js";
import { createRateLimiter, createRecentKeys } from "../src/lib/rateLimit.js";
import { isInQuietHours } from "../src/lib/quietHours.js";
import { quietHoursSchema } from "../src/schema/index.js";
import { contactInquirySlackChannel, NOTIFICATION_SLACK_CHANNEL } from "../src/lib/slackChannel.js";
import {
  isAnonymousAppUserId,
  planUpdatesOf,
  PRO_ENTITLEMENT_ID,
  resolveUid,
  type RevenueCatEvent,
} from "../src/lib/revenueCat.js";

describe("お問い合わせの投稿先 Slack チャンネル", () => {
  it("テスト用の引数が付いた時は共通のテスト用チャンネル", () => {
    expect(contactInquirySlackChannel(true)).toBe("#test-notification");
  });

  it("テスト用の引数が無い時は本番の通知チャンネル", () => {
    expect(contactInquirySlackChannel(false)).toBe("#alarmify-notification");
  });
});

describe("Crashlytics のアラートの投稿先 Slack チャンネル", () => {
  afterEach(() => {
    vi.unstubAllGlobals();
    vi.unstubAllEnvs();
  });

  it("お問い合わせ・予算アラートと同じ本番の通知チャンネルへ投稿する", async () => {
    vi.stubEnv("SLACK_BOT_TOKEN", "xoxb-test");
    const fetchMock = vi.fn(async () => new Response(JSON.stringify({ ok: true }), { status: 200 }));
    vi.stubGlobal("fetch", fetchMock);

    await crashlyticsNewFatalIssueToSlack.run({
      id: "event-1",
      appId: "1:000000000000:ios:0000000000000000",
      data: { payload: { issue: { id: "issue-1", title: "Crash", subtitle: "main", appVersion: "1.0 (1)" } } },
    } as unknown as Parameters<typeof crashlyticsNewFatalIssueToSlack.run>[0]);

    expect(fetchMock).toHaveBeenCalledTimes(1);
    expect(
      JSON.parse((fetchMock.mock.calls[0] as unknown as [string, RequestInit])[1].body as string).channel,
    ).toBe(NOTIFICATION_SLACK_CHANNEL);
  });
});

describe("API トークン", () => {
  it("平文は接頭辞つきで、毎回異なる", () => {
    const first = generateApiToken();
    const second = generateApiToken();
    expect(first.token.startsWith(API_TOKEN_PREFIX)).toBe(true);
    expect(first.token).not.toBe(second.token);
  });

  it("保存するのは SHA-256 のハッシュと表示用プレフィックスだけ", () => {
    const generated = generateApiToken();
    expect(generated.hash).toBe(hashApiToken(generated.token));
    expect(generated.hash).toHaveLength(64);
    expect(generated.hash).not.toContain(generated.token);
    expect(generated.prefix).toBe(displayPrefix(generated.token));
    expect(generated.prefix.length).toBeLessThan(generated.token.length);
  });

  it("ハッシュの比較は長さ違いでも例外にならない", () => {
    expect(hashEquals("abc", "abc")).toBe(true);
    expect(hashEquals("abc", "abcd")).toBe(false);
    expect(hashEquals("abc", "abd")).toBe(false);
  });

  it("Authorization ヘッダーから Bearer を取り出す", () => {
    expect(parseBearerToken("Bearer alm_xyz")).toBe("alm_xyz");
    expect(parseBearerToken("bearer alm_xyz")).toBe("alm_xyz");
    expect(parseBearerToken("Basic alm_xyz")).toBeNull();
    expect(parseBearerToken(undefined)).toBeNull();
  });
});

describe("プラン", () => {
  it("月間上限のキーは UTC の YYYY-MM", () => {
    expect(monthKey(new Date("2026-09-02T00:00:00Z"))).toBe("2026-09");
    expect(monthKey(new Date("2026-12-31T23:59:59Z"))).toBe("2026-12");
    // JST では翌月でも UTC では 8 月
    expect(monthKey(new Date("2026-09-01T00:00:00+09:00"))).toBe("2026-08");
  });

  it("pro は失効日時を過ぎるまで有効で、失効日時ちょうどは失効済み", () => {
    const now = new Date("2026-09-02T00:00:00Z");
    expect(effectivePlan({ plan: "free" }, now)).toBe("free");
    // free に残った失効日時は pro に昇格させない
    expect(
      effectivePlan({ plan: "free", proExpiresAt: Timestamp.fromMillis(now.getTime() + 1000) }, now),
    ).toBe("free");
    // 失効日時が無い pro は期限なし
    expect(effectivePlan({ plan: "pro" }, now)).toBe("pro");
    expect(effectivePlan({ plan: "pro", proExpiresAt: null }, now)).toBe("pro");
    expect(
      effectivePlan({ plan: "pro", proExpiresAt: Timestamp.fromMillis(now.getTime() + 1) }, now),
    ).toBe("pro");
    expect(
      effectivePlan({ plan: "pro", proExpiresAt: Timestamp.fromMillis(now.getTime()) }, now),
    ).toBe("free");
    expect(
      effectivePlan({ plan: "pro", proExpiresAt: Timestamp.fromMillis(now.getTime() - 1) }, now),
    ).toBe("free");
  });
});

describe("RevenueCat の webhook イベント", () => {
  const NOW = new Date("2026-09-02T00:00:00Z");
  const EXPIRES_AT = new Date(NOW.getTime() + 30 * 24 * 60 * 60 * 1000);
  const ANONYMOUS_APP_USER_ID = "$RCAnonymousID:a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6";

  /** 指定しないフィールドは「test-uid の pro entitlement を NOW 時点で通知する」既定値にする */
  function revenueCatEvent(
    overrides: Partial<RevenueCatEvent> & Pick<RevenueCatEvent, "type">,
  ): RevenueCatEvent {
    return {
      id: "event-1",
      event_timestamp_ms: NOW.getTime(),
      app_user_id: "test-uid",
      entitlement_ids: [PRO_ENTITLEMENT_ID],
      ...overrides,
    };
  }

  it("pro の entitlement は失効日時つきで反映し、失効日時を過ぎていれば free にする", () => {
    expect(
      planUpdatesOf(
        revenueCatEvent({ type: "INITIAL_PURCHASE", expiration_at_ms: EXPIRES_AT.getTime() }),
        NOW,
      ),
    ).toEqual([{ uid: "test-uid", plan: "pro", proExpiresAt: EXPIRES_AT }]);
    // 失効日時が無いイベント (買い切り等) は期限なしの pro
    expect(planUpdatesOf(revenueCatEvent({ type: "RENEWAL" }), NOW)).toEqual([
      { uid: "test-uid", plan: "pro", proExpiresAt: null },
    ]);
    // 失効日時ちょうども失効済みとして free で保存する
    expect(
      planUpdatesOf(
        revenueCatEvent({ type: "EXPIRATION", expiration_at_ms: NOW.getTime() }),
        NOW,
      ),
    ).toEqual([{ uid: "test-uid", plan: "free", proExpiresAt: null }]);
  });

  it("請求猶予期間の終了日時が失効日時より後なら、そちらまで pro にする", () => {
    const graceEndsAt = new Date(EXPIRES_AT.getTime() + 16 * 24 * 60 * 60 * 1000);
    expect(
      planUpdatesOf(
        revenueCatEvent({
          type: "BILLING_ISSUE",
          expiration_at_ms: EXPIRES_AT.getTime(),
          grace_period_expiration_at_ms: graceEndsAt.getTime(),
        }),
        NOW,
      ),
    ).toEqual([{ uid: "test-uid", plan: "pro", proExpiresAt: graceEndsAt }]);
  });

  it("TEST・pro 以外の entitlement・匿名 ID だけのイベントは更新しない", () => {
    expect(planUpdatesOf(revenueCatEvent({ type: "TEST" }), NOW)).toEqual([]);
    expect(
      planUpdatesOf(revenueCatEvent({ type: "INITIAL_PURCHASE", entitlement_ids: ["legacy"] }), NOW),
    ).toEqual([]);
    expect(
      planUpdatesOf(revenueCatEvent({ type: "INITIAL_PURCHASE", entitlement_ids: null }), NOW),
    ).toEqual([]);
    expect(
      planUpdatesOf(
        revenueCatEvent({
          type: "INITIAL_PURCHASE",
          app_user_id: ANONYMOUS_APP_USER_ID,
          aliases: [ANONYMOUS_APP_USER_ID],
        }),
        NOW,
      ),
    ).toEqual([]);
  });

  it("TRANSFER は失う側を free、受け取る側を期限なしの pro にし、匿名 ID は除く", () => {
    expect(
      planUpdatesOf(
        revenueCatEvent({
          type: "TRANSFER",
          transferred_from: ["uid-a", ANONYMOUS_APP_USER_ID],
          transferred_to: ["uid-b"],
          expiration_at_ms: EXPIRES_AT.getTime(),
        }),
        NOW,
      ),
    ).toEqual([
      { uid: "uid-a", plan: "free", proExpiresAt: null },
      { uid: "uid-b", plan: "pro", proExpiresAt: null },
    ]);
  });

  it("同じイベントからは何度でも同じ更新を返す (冪等)", () => {
    const purchase = revenueCatEvent({
      type: "INITIAL_PURCHASE",
      expiration_at_ms: EXPIRES_AT.getTime(),
    });
    expect(planUpdatesOf(purchase, NOW)).toEqual(planUpdatesOf(purchase, NOW));
  });

  it("uid は app_user_id を優先し、匿名 ID なら aliases から探す", () => {
    expect(resolveUid({ app_user_id: "test-uid" })).toBe("test-uid");
    expect(resolveUid({ app_user_id: "test-uid", aliases: ["other-uid"] })).toBe("test-uid");
    expect(
      resolveUid({ app_user_id: ANONYMOUS_APP_USER_ID, aliases: [ANONYMOUS_APP_USER_ID, "test-uid"] }),
    ).toBe("test-uid");
    expect(resolveUid({ app_user_id: ANONYMOUS_APP_USER_ID, aliases: [] })).toBeNull();
    expect(resolveUid({ app_user_id: ANONYMOUS_APP_USER_ID, aliases: null })).toBeNull();
    expect(resolveUid({})).toBeNull();
  });

  it("匿名 App User ID は $RCAnonymousID: と英数字 32 文字の形式だけを指す", () => {
    expect(isAnonymousAppUserId(ANONYMOUS_APP_USER_ID)).toBe(true);
    expect(isAnonymousAppUserId("test-uid")).toBe(false);
    // 32 文字に足りない・余る値は匿名 ID として扱わない
    expect(isAnonymousAppUserId("$RCAnonymousID:a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d")).toBe(false);
    expect(isAnonymousAppUserId(`${ANONYMOUS_APP_USER_ID}0`)).toBe(false);
    expect(isAnonymousAppUserId("$RCAnonymousID:A1B2C3D4E5F6A7B8C9D0E1F2A3B4C5D6")).toBe(false);
  });
});

describe("push payload", () => {
  const fireAt = new Date("2026-09-03T07:00:00.123Z");
  /** 指示の世代。ミリ秒が落ちないことを見るため、秒未満を持つ値にする */
  const generation = new Date("2026-09-02T00:00:00.456Z");

  it("fire_at は小数秒を含まない ISO 8601 にする (iOS の ISO8601DateFormatter が既定で解釈できる形式)", () => {
    expect(toIso8601Seconds(fireAt)).toBe("2026-09-03T07:00:00Z");
  });

  it("notification-service では mutable-content の visible push を作る", () => {
    const message = buildAlarmMessage({
      fcmToken: "fcm-token",
      id: "3B0E0C6E-9F1B-4C0A-9E7D-1F2A3B4C5D6E",
      action: "schedule",
      fireAt,
      title: "Deploy finished",
      silent: false,
      generation,
      sound: null,
      tokenID: "token-1",
      mode: "notification-service",
    });
    expect(message.apns?.payload?.aps.sound).toBe("default");
    expect(message.apns?.headers?.["apns-push-type"]).toBe("alert");
    expect(message.apns?.payload?.aps.mutableContent).toBe(true);
    expect(message.apns?.payload?.aps.contentAvailable).toBeUndefined();
    expect(message.apns?.payload?.alarm).toEqual({
      id: "3B0E0C6E-9F1B-4C0A-9E7D-1F2A3B4C5D6E",
      action: "schedule",
      fire_at: "2026-09-03T07:00:00Z",
      title: "Deploy finished",
      generation: "2026-09-02T00:00:00.456Z",
      token_id: "token-1",
    });
  });

  it("音を鳴らさないアラームは、登録の指示に silent を載せ、登録と取り消しの通知の音も鳴らさない", () => {
    const input = { fcmToken: "fcm-token", id: "alarm-1", title: "Quiet", silent: true, sound: null, tokenID: "token-1", generation, mode: "notification-service" } as const;
    const scheduled = buildAlarmMessage({ ...input, action: "schedule", fireAt });
    expect(scheduled.apns?.payload?.alarm).toEqual({
      id: "alarm-1",
      action: "schedule",
      fire_at: "2026-09-03T07:00:00Z",
      title: "Quiet",
      silent: true,
      generation: "2026-09-02T00:00:00.456Z",
      token_id: "token-1",
    });
    expect(scheduled.apns?.payload?.aps.mutableContent).toBe(true);
    expect(scheduled.apns?.payload?.aps).not.toHaveProperty("sound");
    const canceled = buildAlarmMessage({ ...input, action: "cancel", fireAt: null });
    expect(canceled.apns?.payload?.alarm).toEqual({
      id: "alarm-1",
      action: "cancel",
      title: "Quiet",
      generation: "2026-09-02T00:00:00.456Z",
    });
    expect(canceled.apns?.payload?.aps).not.toHaveProperty("sound");
  });

  it("音の名前は登録の指示にだけ載せ、通知の音は変えない", () => {
    const input = { fcmToken: "fcm-token", id: "alarm-1", title: null, silent: false, sound: "my_voice", tokenID: "token-1", generation, mode: "notification-service" } as const;
    const scheduled = buildAlarmMessage({ ...input, action: "schedule", fireAt });
    expect(scheduled.apns?.payload?.alarm).toMatchObject({ sound: "my_voice", token_id: "token-1" });
    expect(scheduled.apns?.payload?.aps.sound).toBe("default");
    expect(buildAlarmMessage({ ...input, action: "cancel", fireAt: null }).apns?.payload?.alarm).toEqual({
      id: "alarm-1",
      action: "cancel",
      generation: "2026-09-02T00:00:00.456Z",
    });
  });

  it("background では content-available の silent push を作る", () => {
    const message = buildAlarmMessage({
      fcmToken: "fcm-token",
      id: "3B0E0C6E-9F1B-4C0A-9E7D-1F2A3B4C5D6E",
      action: "cancel",
      fireAt: null,
      title: null,
      silent: false,
      generation,
      sound: null,
      tokenID: "token-1",
      mode: "background",
    });
    expect(message.apns?.headers?.["apns-push-type"]).toBe("background");
    expect(message.apns?.payload?.aps.contentAvailable).toBe(true);
    expect(message.apns?.payload?.aps.alert).toBeUndefined();
    // cancel は発火時刻とタイトルが無くてもよい (AlarmRequest.swift)
    expect(message.apns?.payload?.alarm).toEqual({
      id: "3B0E0C6E-9F1B-4C0A-9E7D-1F2A3B4C5D6E",
      action: "cancel",
      generation: "2026-09-02T00:00:00.456Z",
    });
  });

  it("配送経路は環境変数で切り替え、未知の値は既定に落とす", () => {
    expect(parsePushDeliveryMode("background")).toBe("background");
    expect(parsePushDeliveryMode("notification-service")).toBe("notification-service");
    expect(parsePushDeliveryMode(undefined)).toBe("notification-service");
    expect(parsePushDeliveryMode("unknown")).toBe("notification-service");
  });
});

describe("App Check", () => {
  it("適用段階は環境変数で切り替え、未知の値と未設定は監視のみに落とす", () => {
    expect(parseAppCheckEnforcementMode("enforce")).toBe("enforce");
    expect(parseAppCheckEnforcementMode("monitor")).toBe("monitor");
    expect(parseAppCheckEnforcementMode(undefined)).toBe("monitor");
    expect(parseAppCheckEnforcementMode("unknown")).toBe("monitor");
  });
});

describe("レート制限", () => {
  it("ウィンドウ内は上限まで通し、超えたら拒否する", () => {
    let now = new Date("2026-09-02T00:00:00Z");
    const limiter = createRateLimiter({ limit: 2, windowMs: 1000, now: () => now });
    expect(limiter.consume("a")).toBe(true);
    expect(limiter.consume("a")).toBe(true);
    expect(limiter.consume("a")).toBe(false);
    // キーが違えば独立して数える
    expect(limiter.consume("b")).toBe(true);
    // ウィンドウが変われば数え直す
    now = new Date(now.getTime() + 1000);
    expect(limiter.consume("a")).toBe(true);
  });

  it("保持するキーは上限を超えない", () => {
    const now = new Date("2026-09-02T00:00:00Z");
    const limiter = createRateLimiter({ limit: 1, windowMs: 60_000, now: () => now, maxKeys: 2 });
    for (let index = 0; index < 10; index += 1) {
      expect(limiter.consume(`key-${index}`)).toBe(true);
    }
    // 追い出された古いキーは数え直しになるが、上限を超えたキーは拒否され続ける
    expect(limiter.consume("key-9")).toBe(false);
  });
});

describe("直近に見たキー", () => {
  it("期限が切れたら忘れる", () => {
    let now = new Date("2026-09-02T00:00:00Z");
    const known = createRecentKeys({ now: () => now, ttlMs: 1000, maxKeys: 10 });
    known.add("token");
    expect(known.has("token")).toBe(true);
    now = new Date(now.getTime() + 1000);
    expect(known.has("token")).toBe(false);
  });

  it("件数の上限を超えたら古いものから忘れる", () => {
    const now = new Date("2026-09-02T00:00:00Z");
    const known = createRecentKeys({ now: () => now, ttlMs: 60_000, maxKeys: 2 });
    known.add("first");
    known.add("second");
    known.add("third");
    expect(known.has("first")).toBe(false);
    expect(known.has("third")).toBe(true);
  });
});

describe("鳴らさない時間帯", () => {
  // 23:00〜07:00 (日本時間)。日付をまたぐ時間帯
  const overnight = { startMinute: 23 * 60, endMinute: 7 * 60, timeZone: "Asia/Tokyo" };
  // 09:00〜18:00 (日本時間)。日付をまたがない時間帯
  const daytime = { startMinute: 9 * 60, endMinute: 18 * 60, timeZone: "Asia/Tokyo" };

  it.each([
    ["始まりの分は含む (23:00 JST)", "2026-09-02T14:00:00Z", true],
    ["日付をまたいだ後 (03:00 JST)", "2026-09-02T18:00:00Z", true],
    ["終わりの直前 (06:59 JST)", "2026-09-02T21:59:00Z", true],
    ["終わりの分は含まない (07:00 JST)", "2026-09-02T22:00:00Z", false],
    ["始まりの直前 (22:59 JST)", "2026-09-02T13:59:00Z", false],
    ["昼 (12:00 JST)", "2026-09-02T03:00:00Z", false],
  ])("日付をまたぐ時間帯: %s", (_label, fireAt, expected) => {
    expect(isInQuietHours(new Date(fireAt), overnight)).toBe(expected);
  });

  it.each([
    ["始まりの分は含む (09:00 JST)", "2026-09-02T00:00:00Z", true],
    ["終わりの直前 (17:59 JST)", "2026-09-02T08:59:00Z", true],
    ["終わりの分は含まない (18:00 JST)", "2026-09-02T09:00:00Z", false],
    ["始まりの直前 (08:59 JST)", "2026-09-01T23:59:00Z", false],
    ["夜中 (03:00 JST)", "2026-09-02T18:00:00Z", false],
  ])("日付をまたがない時間帯: %s", (_label, fireAt, expected) => {
    expect(isInQuietHours(new Date(fireAt), daytime)).toBe(expected);
  });

  it("同じ時刻でもタイムゾーンで判定が変わる (03:00 JST = 18:00 UTC)", () => {
    const fireAt = new Date("2026-09-02T18:00:00Z");
    expect(isInQuietHours(fireAt, overnight)).toBe(true);
    expect(isInQuietHours(fireAt, { ...overnight, timeZone: "UTC" })).toBe(false);
  });

  it("夏時間のあるタイムゾーンは発火日の時差で判定する (America/New_York の 23:30)", () => {
    const newYork = { ...overnight, timeZone: "America/New_York" };
    // 7 月は EDT (UTC-4)、1 月は EST (UTC-5)。どちらも現地 23:30
    expect(isInQuietHours(new Date("2026-07-02T03:30:00Z"), newYork)).toBe(true);
    expect(isInQuietHours(new Date("2027-01-02T04:30:00Z"), newYork)).toBe(true);
    // 現地 22:30 は時間帯の外
    expect(isInQuietHours(new Date("2027-01-02T03:30:00Z"), newYork)).toBe(false);
  });

  it("時間帯が無ければ常に鳴らす", () => {
    expect(isInQuietHours(new Date("2026-09-02T18:00:00Z"), null)).toBe(false);
    expect(isInQuietHours(new Date("2026-09-02T18:00:00Z"), undefined)).toBe(false);
  });

  it("保存する形の検査: 始まりと終わりが同じ・範囲外の分・不明なタイムゾーンは受け付けない", () => {
    expect(quietHoursSchema.safeParse(overnight).success).toBe(true);
    expect(quietHoursSchema.safeParse({ ...overnight, endMinute: 23 * 60 }).success).toBe(false);
    expect(quietHoursSchema.safeParse({ ...overnight, startMinute: 24 * 60 }).success).toBe(false);
    expect(quietHoursSchema.safeParse({ ...overnight, endMinute: -1 }).success).toBe(false);
    expect(quietHoursSchema.safeParse({ ...overnight, startMinute: 1.5 }).success).toBe(false);
    expect(quietHoursSchema.safeParse({ ...overnight, timeZone: "Asia/Nowhere" }).success).toBe(false);
    // 範囲の両端 (0 と 1439) は受け付ける
    expect(quietHoursSchema.safeParse({ ...overnight, startMinute: 1439, endMinute: 0 }).success).toBe(true);
  });
});

describe("createFcmPushSender", () => {
  /** 送ったトークンごとに、sendEach が返すエラーコードを決めた偽の Messaging (null は成功) */
  function fakeMessaging(errorCodes: Record<string, string | null>): Messaging {
    return {
      sendEach: async (messages: Message[]) => {
        const responses = messages.map((message) => {
          const code = errorCodes[(message as TokenMessage).token];
          return code === null ? { success: true } : { success: false, error: { code } };
        });
        return {
          responses,
          successCount: responses.filter((each) => each.success).length,
          failureCount: responses.filter((each) => !each.success).length,
        };
      },
    } as unknown as Messaging;
  }

  /** トークン token 宛ての取り消しの push */
  function cancelMessage(token: string): Message {
    return buildAlarmMessage({ fcmToken: token, id: "alarm-1", action: "cancel", fireAt: null, title: null, silent: false, sound: null, tokenID: "token-1", generation: new Date("2026-09-02T00:00:00Z"), mode: "notification-service" });
  }

  it("届いた送り先のトークンを deliveredFCMTokens に、登録されていないと返した送り先のトークンだけを unregisteredFCMTokens に、送った順に合わせて集める", async () => {
    expect(
      await createFcmPushSender(
        fakeMessaging({
          "fcm-gone": FCM_UNREGISTERED_ERROR_CODE,
          "fcm-invalid": "messaging/invalid-registration-token",
          "fcm-ok": null,
          "fcm-unavailable": "messaging/server-unavailable",
        }),
      )(["fcm-gone", "fcm-invalid", "fcm-ok", "fcm-unavailable"].map(cancelMessage)),
    ).toEqual({
      successCount: 1,
      failureCount: 3,
      errors: [FCM_UNREGISTERED_ERROR_CODE, "messaging/invalid-registration-token", "messaging/server-unavailable"],
      deliveredFCMTokens: ["fcm-ok"],
      unregisteredFCMTokens: ["fcm-gone"],
    });
  });

  it("送るものが無ければ送らずに空の結果を返す", async () => {
    expect(await createFcmPushSender(fakeMessaging({}))([])).toEqual({
      successCount: 0,
      failureCount: 0,
      errors: [],
      deliveredFCMTokens: [],
      unregisteredFCMTokens: [],
    });
  });
});

describe("devicePushesOf", () => {
  const oldDevice = { deviceId: "device-old", fcmToken: "fcm-old", createdAt: Timestamp.fromMillis(0) };
  const newDevice = { deviceId: "device-new", fcmToken: "fcm-new", createdAt: Timestamp.fromMillis(0) };
  const generation = new Date("2026-09-04T00:00:00Z");
  const schedulePush = { id: "alarm-1", action: "schedule" as const, fireAt: new Date("2026-09-04T06:00:00Z"), title: null, silent: false, sound: null, tokenID: "token-1", generation };
  const cancelPush = { id: "alarm-1", action: "cancel" as const, fireAt: null, title: null, silent: false, sound: null, tokenID: "token-1", generation };

  /** 送り先の端末の id と指示の組 */
  function actionsOf(pushes: ReturnType<typeof devicePushesOf>): [string, string][] {
    return pushes.map(({ device, alarm }) => [device.deviceId, alarm.action]);
  }

  it("取り消しは取り消した端末を除く全端末へ送る", () => {
    expect(actionsOf(devicePushesOf([oldDevice, newDevice], "free", cancelPush, ["device-new"], true))).toEqual([
      ["device-old", "cancel"],
    ]);
  });

  it("取り消した端末からの記録でも、登録し直した状態の登録は全端末から選んだ配送先へ送り、外れた端末には取り消しを送る", () => {
    // 取り消した端末 (最後に登録した端末) を除いてから配送先を選ぶと、古い端末へ登録が送られてしまう
    expect(actionsOf(devicePushesOf([oldDevice, newDevice], "free", schedulePush, ["device-new"], true))).toEqual([
      ["device-old", "cancel"],
      ["device-new", "schedule"],
    ]);
  });

  it("同じ id の登録し直しでは、登録を配送先へ、取り消しを外れた端末へ送る", () => {
    expect(actionsOf(devicePushesOf([oldDevice, newDevice], "free", schedulePush, [], true))).toEqual([
      ["device-old", "cancel"],
      ["device-new", "schedule"],
    ]);
    expect(actionsOf(devicePushesOf([oldDevice, newDevice], "pro", schedulePush, [], true))).toEqual([
      ["device-old", "schedule"],
      ["device-new", "schedule"],
    ]);
  });

  it("初めての登録では、外れた端末へは何も送らない (取り消しの通知を出さない)", () => {
    expect(actionsOf(devicePushesOf([oldDevice, newDevice], "free", schedulePush, [], false))).toEqual([
      ["device-new", "schedule"],
    ]);
    expect(actionsOf(devicePushesOf([oldDevice, newDevice], "pro", schedulePush, [], false))).toEqual([
      ["device-old", "schedule"],
      ["device-new", "schedule"],
    ]);
  });

  it("初めての登録の文書が無くても、取り消しは全端末へ送る", () => {
    expect(actionsOf(devicePushesOf([oldDevice, newDevice], "free", cancelPush, [], false))).toEqual([
      ["device-old", "cancel"],
      ["device-new", "cancel"],
    ]);
  });
});
