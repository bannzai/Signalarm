import type { Server } from "node:http";
import { DocumentReference, FieldValue, GrpcStatus, Query, Timestamp } from "firebase-admin/firestore";
import type { TokenMessage } from "firebase-admin/messaging";
import request from "supertest";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { createAppApi } from "../src/api/appApi.js";
import { createExternalApi } from "../src/api/externalApi.js";
import { APP_CHECK_HEADER } from "../src/lib/appCheck.js";
import {
  cancelAlarm,
  countPendingAlarms,
  MAX_DELIVERY_ATTEMPTS,
  PENDING_ALARM_PAGE_SIZE,
  recordDelivery,
  resendPendingCancels,
} from "../src/lib/alarmDelivery.js";
import { toIso8601Seconds } from "../src/lib/push.js";
import { clearUnregisteredFCMTokens, expiresAfter, listDevices, MAX_DEVICES_PER_USER } from "../src/lib/store.js";
import { MAX_FIRE_AT_AHEAD_DAYS, MIN_FIRE_AT_LEAD_SECONDS } from "../src/api/externalApi.js";
import { userRef } from "../src/lib/store.js";
import { accountMergeFields, collections, deletedAccountFields } from "../src/schema/index.js";
import {
  ANONYMOUS_ID_TOKEN,
  ANONYMOUS_UID,
  clearFirestore,
  createTestContext,
  startTestServer,
  stopTestServer,
  TEST_NOW,
  VALID_APP_CHECK_TOKEN,
  VALID_ID_TOKEN,
  type TestContext,
} from "./helpers.js";

const FIRE_AT = new Date("2026-09-03T07:00:00Z");
/** 鳴らさない時間帯の設定。23:00〜07:00 (日本時間) */
const OVERNIGHT = { start_minute: 23 * 60, end_minute: 7 * 60, time_zone: "Asia/Tokyo" };
/** OVERNIGHT に入る鳴る時刻。03:00 JST */
const QUIET_FIRE_AT = new Date("2026-09-02T18:00:00Z");

let context: TestContext;
let appApi: Server;
let externalApi: Server;

async function registerDevice(deviceId = "device-1", fcmToken = "fcm-token-1"): Promise<void> {
  await request(appApi)
    .post("/v1/devices")
    .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
    .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
    .send({ device_id: deviceId, fcm_token: fcmToken })
    .expect(200);
}

/** アプリ向け API の取り消しを呼ぶ。応答を確かめられるよう supertest の Test を返す */
function cancelFromApp(alarmID: string, body: Record<string, unknown>) {
  return request(appApi)
    .post(`/v1/alarms/${alarmID}/cancel`)
    .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
    .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
    .send(body);
}

/** API トークン token で外部サービス向け API の POST /v1/alarms を呼ぶ。応答を確かめられるよう supertest の Test を返す */
function postFromService(token: string, body: Record<string, unknown>) {
  return request(externalApi).post("/v1/alarms").set("authorization", `Bearer ${token}`).send(body);
}

/** テストのユーザーの月間の登録数 (users/{uid}.monthlyUsage) */
async function monthlyUsage() {
  return (await userRef(context.deps.firestore, context.uid).get()).get("monthlyUsage");
}

/** API トークン token で外部サービス向け API の取り消しを呼ぶ。応答を確かめられるよう supertest の Test を返す */
function cancelFromService(token: string, alarmID: string) {
  return request(externalApi).delete(`/v1/alarms/${alarmID}`).set("authorization", `Bearer ${token}`);
}

/** ユーザー uid の端末のうち、FCM トークンが fcmTokens にあるものを、FCM が登録されていないと返した端末として送り先から外す */
async function clearFCMTokens(uid: string, fcmTokens: string[]): Promise<void> {
  await clearUnregisteredFCMTokens(
    context.deps.firestore,
    uid,
    await listDevices(context.deps.firestore, uid),
    fcmTokens,
  );
}

/**
 * テストのユーザーに端末を上限まで登録し、device-3 と device-5 を送り先から外す。
 * device-5 の方が登録が古くなるよう、番号の大きい端末から 1 秒ずつずらして登録する (id の順と登録順を逆にする)
 */
async function registerMaxDevicesWithTwoCleared(): Promise<void> {
  for (let index = MAX_DEVICES_PER_USER - 1; index >= 0; index -= 1) {
    context.setNow(new Date(TEST_NOW.getTime() + (MAX_DEVICES_PER_USER - index) * 1000));
    await registerDevice(`device-${index}`, `fcm-token-${index}`);
  }
  await clearFCMTokens(context.uid, ["fcm-token-3", "fcm-token-5"]);
}

/** ユーザー uid の devices にある端末の id (送り先から外れた端末を含む) */
async function deviceIds(uid: string): Promise<string[]> {
  return (await userRef(context.deps.firestore, uid).collection(collections.devices).get()).docs.map((doc) => doc.id);
}

async function issueApiToken(name = "github-actions"): Promise<{ id: string; token: string }> {
  const response = await request(appApi)
    .post("/v1/api-tokens")
    .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
    .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
    .send({ name })
    .expect(201);
  return { id: response.body.id, token: response.body.token };
}

beforeEach(async () => {
  await clearFirestore();
  context = createTestContext();
  appApi = await startTestServer(createAppApi(context.deps));
  externalApi = await startTestServer(createExternalApi(context.deps));
});

afterEach(async () => {
  await Promise.all([stopTestServer(appApi), stopTestServer(externalApi)]);
});

describe("アプリ向け API", () => {
  it("ID トークンが無ければ 401", async () => {
    const response = await request(appApi)
      .post("/v1/api-tokens")
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .send({})
      .expect(401);
    expect(response.body.error.code).toBe("unauthenticated");
  });

  it("ID トークンが不正なら 401", async () => {
    await request(appApi)
      .post("/v1/api-tokens")
      .set("authorization", "Bearer invalid")
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .send({})
      .expect(401);
  });

  it("App Check トークンが無ければ 401 (ID トークンが有効でも通さない)", async () => {
    const response = await request(appApi)
      .post("/v1/api-tokens")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .send({})
      .expect(401);
    expect(response.body.error.code).toBe("app_check_required");
  });

  it("App Check トークンが不正なら 401", async () => {
    const response = await request(appApi)
      .post("/v1/api-tokens")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, "invalid-app-check-token")
      .send({})
      .expect(401);
    expect(response.body.error.code).toBe("app_check_invalid");
  });

  it("monitor では App Check トークンが無くても通る (強制適用の前段)", async () => {
    context.setAppCheckEnforcementMode("monitor");
    await request(appApi)
      .post("/v1/devices")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .send({ device_id: "device-1", fcm_token: "fcm-token-1" })
      .expect(200);
  });

  it("monitor では不正な App Check トークンも通る (記録するだけで拒否しない)", async () => {
    context.setAppCheckEnforcementMode("monitor");
    await request(appApi)
      .post("/v1/devices")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, "invalid-app-check-token")
      .send({ device_id: "device-1", fcm_token: "fcm-token-1" })
      .expect(200);
  });

  it("外部サービス向け API は App Check を要求しない (API トークンで守る)", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT), title: "Deploy finished" })
      .expect(201);
  });

  it("同じ device_id への再登録は上書きになる (冪等)", async () => {
    await registerDevice("device-1", "fcm-token-1");
    await registerDevice("device-1", "fcm-token-2");
    const snapshot = await userRef(context.deps.firestore, context.uid)
      .collection(collections.devices)
      .get();
    expect(snapshot.size).toBe(1);
    expect(snapshot.docs[0].get("fcmToken")).toBe("fcm-token-2");
    expect((snapshot.docs[0].get("createdAt") as Timestamp).toMillis()).toBe(TEST_NOW.getTime());
  });

  it("登録できる端末数には上限があり、既存端末の更新は上限に関係なく通る", async () => {
    for (let index = 0; index < MAX_DEVICES_PER_USER; index += 1) {
      await registerDevice(`device-${index}`, `fcm-token-${index}`);
    }
    const response = await request(appApi)
      .post("/v1/devices")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .send({ device_id: "device-over", fcm_token: "fcm-token-over" })
      .expect(403);
    expect(response.body.error.code).toBe("device_limit_exceeded");
    await registerDevice("device-0", "fcm-token-updated");
  });

  it("端末数の上限に達していても、送り先から外れた端末があれば、そのうち登録の最も古い端末と入れ替えて登録できる", async () => {
    await registerMaxDevicesWithTwoCleared();

    await registerDevice("device-over", "fcm-token-over");

    const deviceIDs = await deviceIds(context.uid);
    expect(deviceIDs).toHaveLength(MAX_DEVICES_PER_USER);
    expect(deviceIDs).toContain("device-over");
    expect(deviceIDs).toContain("device-3");
    expect(deviceIDs).not.toContain("device-5");
  });

  it('device_id に "/" を含む登録は 400', async () => {
    await request(appApi)
      .post("/v1/devices")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .send({ device_id: "a/b/c", fcm_token: "fcm-token" })
      .expect(400);
  });

  it("登録済みの端末を一覧できる", async () => {
    await registerDevice("device-1", "fcm-token-1");
    await registerDevice("device-2", "fcm-token-2");
    const response = await request(appApi)
      .get("/v1/devices")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(response.body.devices.map((device: { device_id: string }) => device.device_id)).toEqual([
      "device-1",
      "device-2",
    ]);
  });

  it("送り先から外れた端末は、アプリが登録し直すまで一覧に出さない", async () => {
    /** 端末の一覧の API が返す端末の id */
    const listedDeviceIDs = async () =>
      (
        await request(appApi)
          .get("/v1/devices")
          .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
          .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
          .expect(200)
      ).body.devices.map((device: { device_id: string }) => device.device_id);
    await registerDevice("device-1", "fcm-token-1");
    await registerDevice("device-2", "fcm-token-2");
    await clearFCMTokens(context.uid, ["fcm-token-1"]);
    expect(await listedDeviceIDs()).toEqual(["device-2"]);

    await registerDevice("device-1", "fcm-token-1-new");

    expect(await listedDeviceIDs()).toEqual(["device-1", "device-2"]);
  });

  it("平文のトークンは保存せず、ハッシュとプレフィックスだけを持つ", async () => {
    const issued = await issueApiToken();
    const stored = await userRef(context.deps.firestore, context.uid)
      .collection(collections.apiTokens)
      .doc(issued.id)
      .get();
    expect(stored.get("hash")).toHaveLength(64);
    expect(stored.get("prefix")).toBe(issued.token.slice(0, 12));
    expect(JSON.stringify(stored.data())).not.toContain(issued.token);
  });

  it("無料プランでは API トークンを 1 つまでしか発行できない", async () => {
    await issueApiToken("first");
    const response = await request(appApi)
      .post("/v1/api-tokens")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .send({ name: "second" })
      .expect(403);
    expect(response.body.error.code).toBe("plan_limit_exceeded");
  });

  it("失効させたトークンは一覧から消え、再度発行できる", async () => {
    const issued = await issueApiToken();
    await request(appApi)
      .delete(`/v1/api-tokens/${issued.id}`)
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(204);
    const list = await request(appApi)
      .get("/v1/api-tokens")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(list.body.api_tokens).toHaveLength(0);
    expect(list.body.next_cursor).toBeNull();
    await issueApiToken("second");
  });
});

describe("外部サービス向け API", () => {
  it("API トークン発行 → POST /v1/alarms → FCM 送信関数が呼ばれる", async () => {
    await registerDevice();
    const issued = await issueApiToken();

    const response = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT), title: "Deploy finished" })
      .expect(201);

    expect(response.body.id).toMatch(/^[0-9a-f-]{36}$/);
    expect(response.body.status).toBe("scheduled");
    expect(response.body.delivery).toEqual({ success_count: 1, failure_count: 0 });

    expect(context.sentBatches).toHaveLength(1);
    const [messages] = context.sentBatches;
    expect(messages).toHaveLength(1);
    expect((messages[0] as TokenMessage).token).toBe("fcm-token-1");
    expect(messages[0].apns?.payload?.alarm).toEqual({
      id: response.body.id,
      action: "schedule",
      fire_at: "2026-09-03T07:00:00Z",
      title: "Deploy finished",
      generation: TEST_NOW.toISOString(),
      token_id: issued.id,
    });

    const stored = await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .doc(response.body.id)
      .get();
    expect(stored.get("status")).toBe("scheduled");
    expect(stored.get("tokenId")).toBe(issued.id);
    expect(stored.get("delivery").successCount).toBe(1);
    // 保持期間 30 日は発火時刻を基準に取る (発火まで取り消せる必要があるため)
    expect((stored.get("expiresAt") as Timestamp).toMillis()).toBe(
      FIRE_AT.getTime() + 30 * 24 * 60 * 60 * 1000,
    );
  });

  it("送信に失敗した数もアラームに記録する", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    context.failNextPush();
    const response = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(201);
    expect(response.body.delivery).toEqual({ success_count: 0, failure_count: 1 });
    const stored = await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .doc(response.body.id)
      .get();
    expect(stored.get("delivery").errors).toEqual(["messaging/invalid-registration-token"]);
  });

  it("無効な API トークンは 401", async () => {
    await registerDevice();
    await issueApiToken();
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", "Bearer alm_unknown")
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(401);
    expect(context.sentBatches).toHaveLength(0);
  });

  it("失効済みの API トークンは 401", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await request(appApi)
      .delete(`/v1/api-tokens/${issued.id}`)
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(204);
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(401);
  });

  it.each([
    ["アラーム", { fire_at: toIso8601Seconds(FIRE_AT) }],
    ["通知だけの要求", { title: "Notice", notification_only: true }],
  ])("認証の後、%s を確定する前にトークンが失効したら 401 で登録も配送もしない (失効と同時の取り消しの後に登録が残らない)", async (_, body) => {
    await registerDevice();
    const issued = await issueApiToken();
    const firestore = context.deps.firestore;
    // 認証を通った後、登録のトランザクションの直前に失効が確定した状態を作る
    const racingExternalApi = await startTestServer(
      createExternalApi({
        ...context.deps,
        firestore: new Proxy(firestore, {
          get(target, property) {
            if (property === "runTransaction") {
              return async (...args: Parameters<typeof firestore.runTransaction>) => {
                await userRef(target, context.uid)
                  .collection(collections.apiTokens)
                  .doc(issued.id)
                  .update({ revokedAt: Timestamp.fromDate(TEST_NOW) });
                return target.runTransaction(...args);
              };
            }
            const value = Reflect.get(target, property, target);
            return typeof value === "function" ? value.bind(target) : value;
          },
        }),
      }),
    );
    try {
      await request(racingExternalApi)
        .post("/v1/alarms")
        .set("authorization", `Bearer ${issued.token}`)
        .send(body)
        .expect(401);
    } finally {
      await stopTestServer(racingExternalApi);
    }

    expect((await userRef(firestore, context.uid).collection(collections.alarms).get()).size).toBe(0);
    expect(context.sentBatches).toHaveLength(0);
  });

  it("fire_in は受信からの秒数で発火時刻を決め、リードタイム未満は最小値へ繰り上げる", async () => {
    await registerDevice();
    const issued = await issueApiToken();

    const later = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_in: 300, title: "Backup finished" })
      .expect(201);
    expect(later.body.fire_at).toBe(new Date(TEST_NOW.getTime() + 300 * 1000).toISOString());

    const asap = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_in: 0 })
      .expect(201);
    expect(asap.body.fire_at).toBe(
      new Date(TEST_NOW.getTime() + MIN_FIRE_AT_LEAD_SECONDS * 1000).toISOString(),
    );

    // 受信時刻に秒未満があっても、秒単位への丸めでリードタイムを割り込まない (切り上げ)
    context.setNow(new Date(TEST_NOW.getTime() + 500));
    const subSecond = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_in: 0 })
      .expect(201);
    expect(subSecond.body.fire_at).toBe(
      new Date(TEST_NOW.getTime() + (MIN_FIRE_AT_LEAD_SECONDS + 1) * 1000).toISOString(),
    );

    // 上限ちょうど (365 日) も、秒への切り上げで境界をはみ出した分を理由に弾かない
    const maxDelay = MAX_FIRE_AT_AHEAD_DAYS * 24 * 60 * 60;
    const atMax = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_in: maxDelay })
      .expect(201);
    expect(atMax.body.fire_at).toBe(
      new Date(TEST_NOW.getTime() + 1000 + maxDelay * 1000).toISOString(),
    );
  });

  it("fire_at と fire_in は両方指定・両方省略とも 400", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const both = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT), fire_in: 60 })
      .expect(400);
    expect(both.body.error.code).toBe("invalid_argument");
    const neither = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ title: "no time" })
      .expect(400);
    expect(neither.body.error.code).toBe("invalid_argument");
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_in: -1 })
      .expect(400);
    // Date の範囲を超える値は 500 ではなく 400
    const huge = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_in: 9_000_000_000_000 })
      .expect(400);
    expect(huge.body.error.code).toBe("invalid_argument");
  });

  it("fire_at が過去・形式不正なら 400", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const past = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: "2026-09-01T00:00:00Z" })
      .expect(400);
    expect(past.body.error.code).toBe("invalid_argument");
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: "2026/09/03 07:00" })
      .expect(400);
  });

  it("端末が未登録なら 409", async () => {
    const issued = await issueApiToken();
    const response = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(409);
    expect(response.body.error.code).toBe("no_device_registered");
  });

  it("無料プランの月 50 件を超えると 403", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await userRef(context.deps.firestore, context.uid).update({
      monthlyUsage: { month: "2026-09", scheduledAlarmCount: 50 },
    });
    const response = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(403);
    expect(response.body.error.code).toBe("plan_limit_exceeded");
  });

  it.each([
    ["free", 50],
    ["pro", 1000],
  ] as const)("%s は月 %i 件目まで登録でき再送は加算せず次の登録を拒否する", async (plan, limit) => {
    await registerDevice();
    const issued = await issueApiToken();
    await userRef(context.deps.firestore, context.uid).update({
      plan,
      monthlyUsage: { month: "2026-09", scheduledAlarmCount: limit - 1 },
    });
    const created = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(201);
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ id: created.body.id, fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(200);
    const rejected = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(403);
    expect(rejected.body.error.code).toBe("plan_limit_exceeded");
    expect((await userRef(context.deps.firestore, context.uid).get()).get("monthlyUsage.scheduledAlarmCount"))
      .toBe(limit);
  });

  it("月が変わると月間の登録数を数え直す", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await userRef(context.deps.firestore, context.uid).update({
      monthlyUsage: { month: "2026-08", scheduledAlarmCount: 50 },
    });
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(201);
    const user = await userRef(context.deps.firestore, context.uid).get();
    expect(user.get("monthlyUsage")).toEqual({ month: "2026-09", scheduledAlarmCount: 1 });
  });

  it("DELETE /v1/alarms/{id} は取り消しの push を送り、繰り返しても同じ結果になる (冪等)", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const created = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT), title: "Deploy finished" })
      .expect(201);

    for (let attempt = 0; attempt < 2; attempt += 1) {
      const response = await request(externalApi)
        .delete(`/v1/alarms/${created.body.id}`)
        .set("authorization", `Bearer ${issued.token}`)
        .expect(200);
      expect(response.body.status).toBe("canceled");
    }
    const cancelMessages = context.sentBatches.slice(1);
    expect(cancelMessages).toHaveLength(2);
    for (const messages of cancelMessages) {
      expect(messages[0].apns?.payload?.alarm).toEqual({
        id: created.body.id,
        action: "cancel",
        title: "Deploy finished",
        // 登録と同じ時刻に受けた取り消しも、登録より新しい世代にする。繰り返した取り消しは送り直しなので同じ世代のまま
        generation: new Date(TEST_NOW.getTime() + 1).toISOString(),
      });
    }
  });

  it("先に受けた要求が後に確定しても、後に確定した指示の generation が前の指示より新しくなる", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const send = (body: object) =>
      request(externalApi).post("/v1/alarms").set("authorization", `Bearer ${issued.token}`).send(body);
    const alarmID = (await send({ fire_at: toIso8601Seconds(FIRE_AT) }).expect(201)).body.id as string;
    const sentBefore = context.sentBatches.length;
    // 2 秒後に受けた要求が確定した後に、1 秒後・1.5 秒後に受けた要求が確定した形
    for (const { receivedAt, run } of [
      { receivedAt: 2000, run: () => send({ id: alarmID, fire_at: toIso8601Seconds(new Date(FIRE_AT.getTime() + 60_000)) }).expect(200) },
      { receivedAt: 1000, run: () => send({ id: alarmID, fire_at: toIso8601Seconds(FIRE_AT) }).expect(200) },
      { receivedAt: 1500, run: () => cancelFromService(issued.token, alarmID).expect(200) },
    ]) {
      context.setNow(new Date(TEST_NOW.getTime() + receivedAt));
      await run();
    }

    expect(
      context.sentBatches.slice(sentBefore).map(([message]) => (message.apns?.payload?.alarm as { generation: string }).generation),
    ).toEqual([2000, 2001, 2002].map((elapsed) => new Date(TEST_NOW.getTime() + elapsed).toISOString()));
  });

  it("世代を持たない既存のアラームを同じ時刻に登録し直す・取り消すと、更新日時より新しい世代を付け、更新日時は書き換えた時刻にする", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    for (const run of [
      (alarmID: string) =>
        request(externalApi)
          .post("/v1/alarms")
          .set("authorization", `Bearer ${issued.token}`)
          .send({ id: alarmID, fire_at: toIso8601Seconds(FIRE_AT) })
          .expect(200),
      (alarmID: string) => cancelFromService(issued.token, alarmID).expect(200),
    ]) {
      const alarmID = (
        await request(externalApi)
          .post("/v1/alarms")
          .set("authorization", `Bearer ${issued.token}`)
          .send({ fire_at: toIso8601Seconds(FIRE_AT) })
          .expect(201)
      ).body.id as string;
      const alarmRef = userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(alarmID);
      await alarmRef.update({ generation: FieldValue.delete(), "delivery.generation": FieldValue.delete() });

      await run(alarmID);

      const snapshot = await alarmRef.get();
      expect((snapshot.get("generation") as Timestamp).toMillis()).toBe(TEST_NOW.getTime() + 1);
      expect((snapshot.get("updatedAt") as Timestamp).toMillis()).toBe(TEST_NOW.getTime());
      expect((snapshot.get("delivery").generation as Timestamp).toMillis()).toBe(TEST_NOW.getTime() + 1);
      expect(context.sentBatches.at(-1)?.[0].apns?.payload?.alarm).toMatchObject({
        generation: new Date(TEST_NOW.getTime() + 1).toISOString(),
      });
    }
  });

  it("保持期間より先の fire_at でも、発火まではアラームの記録が残る", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const farFuture = new Date(TEST_NOW.getTime() + 90 * 24 * 60 * 60 * 1000);
    const created = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(farFuture) })
      .expect(201);
    const stored = await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .doc(created.body.id)
      .get();
    expect((stored.get("expiresAt") as Timestamp).toMillis()).toBe(
      farFuture.getTime() + 30 * 24 * 60 * 60 * 1000,
    );
  });

  it("暦日として存在しない fire_at は 400 (Date.parse の丸めを受け入れない)", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const response = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: "2027-02-29T07:00:00Z" })
      .expect(400);
    expect(response.body.error.code).toBe("invalid_argument");
  });

  it("形式が違うトークンは Firestore を引かずに 401", async () => {
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", "Bearer alm_short")
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(401);
  });

  it("実在しないトークンの流量は呼び出し元によらずインスタンス単位で頭打ちにする", async () => {
    // X-Forwarded-For を詐称しても回避できないことを、呼び出しごとに別の値を送って確かめる
    const limited = await startTestServer(
      createExternalApi(context.deps, { globalRateLimit: { limit: 2, windowMs: 60_000 } }),
    );
    try {
      const token = `alm_${"a".repeat(43)}`;
      for (let count = 0; count < 2; count += 1) {
        await request(limited)
          .post("/v1/alarms")
          .set("authorization", `Bearer ${token}`)
          .set("x-forwarded-for", `203.0.113.${count}`)
          .send({})
          .expect(401);
      }
      const response = await request(limited)
        .post("/v1/alarms")
        .set("authorization", `Bearer ${token}`)
        .set("x-forwarded-for", "203.0.113.99")
        .send({})
        .expect(429);
      expect(response.body.error.code).toBe("rate_limited");
    } finally {
      await stopTestServer(limited);
    }
  });

  it("実在しないトークンの大量送信で、実在するトークンの呼び出しが止まらない", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const limited = await startTestServer(
      createExternalApi(context.deps, { globalRateLimit: { limit: 1, windowMs: 60_000 } }),
    );
    try {
      // 先に 1 度通して、実在するトークンだと分かっている状態にする
      await request(limited)
        .post("/v1/alarms")
        .set("authorization", `Bearer ${issued.token}`)
        .send({ fire_at: toIso8601Seconds(FIRE_AT) })
        .expect(201);
      // 実在しないトークンで共有の枠を使い切る
      for (let count = 0; count < 2; count += 1) {
        await request(limited)
          .post("/v1/alarms")
          .set("authorization", `Bearer alm_${"b".repeat(43)}`)
          .send({});
      }
      await request(limited)
        .delete("/v1/alarms/00000000-0000-4000-8000-000000000000")
        .set("authorization", `Bearer ${issued.token}`)
        .expect(404);
    } finally {
      await stopTestServer(limited);
    }
  });

  it("認証後の上限は API トークン単位で数える", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const limited = await startTestServer(
      createExternalApi(context.deps, { tokenRateLimit: { limit: 1, windowMs: 60_000 } }),
    );
    try {
      await request(limited)
        .post("/v1/alarms")
        .set("authorization", `Bearer ${issued.token}`)
        .send({ fire_at: toIso8601Seconds(FIRE_AT) })
        .expect(201);
      await request(limited)
        .post("/v1/alarms")
        .set("authorization", `Bearer ${issued.token}`)
        .send({ fire_at: toIso8601Seconds(FIRE_AT) })
        .expect(429);
    } finally {
      await stopTestServer(limited);
    }
  });

  it("同じ id での再送は二重登録せず、push だけ送り直す", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const alarmId = "3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e";
    const body = { id: alarmId, fire_at: toIso8601Seconds(FIRE_AT), title: "Deploy finished" };

    const first = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send(body)
      .expect(201);
    const second = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send(body)
      .expect(200);
    expect(second.body.id).toBe(first.body.id);
    expect(second.body.fire_at).toBe(first.body.fire_at);

    const alarms = await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .get();
    expect(alarms.docs.map((doc) => doc.id)).toEqual([alarmId]);
    // 月間上限は 1 回しか消費しない
    const user = await userRef(context.deps.firestore, context.uid).get();
    expect(user.get("monthlyUsage")).toEqual({ month: "2026-09", scheduledAlarmCount: 1 });
    // 配送だけが失敗した場合に再試行できるよう、push は毎回送る
    expect(context.sentBatches).toHaveLength(2);
  });

  it("同じ id に別の fire_at を送ると再スケジュールになる", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const alarmId = "3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e";
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ id: alarmId, fire_at: toIso8601Seconds(FIRE_AT), title: "first" })
      .expect(201);

    const rescheduled = new Date(FIRE_AT.getTime() + 60 * 60 * 1000);
    const response = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ id: alarmId, fire_at: toIso8601Seconds(rescheduled), title: "second" })
      .expect(200);
    expect(response.body.fire_at).toBe(rescheduled.toISOString());
    expect(response.body.title).toBe("second");
    // 内容が変わる再スケジュールは新しい登録として月間上限を消費する
    const user = await userRef(context.deps.firestore, context.uid).get();
    expect(user.get("monthlyUsage")).toEqual({ month: "2026-09", scheduledAlarmCount: 2 });
    expect(context.sentBatches.at(-1)?.[0].apns?.payload?.alarm).toEqual({
      id: alarmId,
      action: "schedule",
      fire_at: toIso8601Seconds(rescheduled),
      title: "second",
      generation: expect.any(String),
      token_id: issued.id,
    });
  });

  it("取り消したアラームは同じ id への POST で登録し直せる", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const alarmId = "3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e";
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ id: alarmId, fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(201);
    await request(externalApi)
      .delete(`/v1/alarms/${alarmId}`)
      .set("authorization", `Bearer ${issued.token}`)
      .expect(200);

    const response = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ id: alarmId, fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(200);
    expect(response.body.status).toBe("scheduled");
  });

  it("取り消したアラームの保持期限は取り消し時点から数え直す", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const farFuture = new Date(TEST_NOW.getTime() + 365 * 24 * 60 * 60 * 1000);
    const created = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(farFuture) })
      .expect(201);
    await request(externalApi)
      .delete(`/v1/alarms/${created.body.id}`)
      .set("authorization", `Bearer ${issued.token}`)
      .expect(200);

    const stored = await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .doc(created.body.id)
      .get();
    expect((stored.get("expiresAt") as Timestamp).toMillis()).toBe(
      TEST_NOW.getTime() + 30 * 24 * 60 * 60 * 1000,
    );
  });

  it("push の送信に失敗しても登録は成立し、id と失敗の記録を返す", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    context.throwNextPush();
    const response = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(201);
    expect(response.body.delivery).toEqual({ success_count: 0, failure_count: 1 });

    const stored = await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .doc(response.body.id)
      .get();
    expect(stored.get("delivery").errors).toEqual(["fcm unavailable"]);
  });

  it("取り消しの配送結果もアラームに記録する", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const created = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(201);
    context.failNextPush();
    await request(externalApi)
      .delete(`/v1/alarms/${created.body.id}`)
      .set("authorization", `Bearer ${issued.token}`)
      .expect(200);

    const stored = await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .doc(created.body.id)
      .get();
    expect(stored.get("delivery").errors).toEqual(["messaging/invalid-registration-token"]);
  });

  it("大文字小文字が違う同じ UUID は 1 件として扱う", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const alarmId = "3B0E0C6E-9F1B-4C0A-9E7D-1F2A3B4C5D6E";
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ id: alarmId, fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(201);
    const second = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ id: alarmId.toLowerCase(), fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(200);
    expect(second.body.id).toBe(alarmId.toLowerCase());

    const alarms = await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .get();
    expect(alarms.size).toBe(1);
  });

  it("fire_at が先すぎると 400", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const tooFar = new Date(TEST_NOW.getTime() + (MAX_FIRE_AT_AHEAD_DAYS + 1) * 24 * 60 * 60 * 1000);
    const response = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(tooFar) })
      .expect(400);
    expect(response.body.error.code).toBe("invalid_argument");
  });

  it("再スケジュールした時は、そのトークンを履歴の出どころにする", async () => {
    await registerDevice();
    const first = await issueApiToken("first");
    const alarmId = "3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e";
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${first.token}`)
      .send({ id: alarmId, fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(201);

    // 1 つ目を失効させて 2 つ目を発行する (無料プランは同時に 1 つまで)
    await request(appApi)
      .delete(`/v1/api-tokens/${first.id}`)
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(204);
    const second = await issueApiToken("second");

    // 内容が同じでもトークンが違えば、そのトークンの登録として出どころと上限を付け替える
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${second.token}`)
      .send({ id: alarmId, fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(200);

    const stored = await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .doc(alarmId)
      .get();
    expect(stored.get("tokenId")).toBe(second.id);
    const user = await userRef(context.deps.firestore, context.uid).get();
    expect(user.get("monthlyUsage").scheduledAlarmCount).toBe(2);
  });

  it("大文字の UUID で取り消しても同じアラームに届く", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const alarmId = "3B0E0C6E-9F1B-4C0A-9E7D-1F2A3B4C5D6E";
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ id: alarmId, fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(201);
    const response = await request(externalApi)
      .delete(`/v1/alarms/${alarmId}`)
      .set("authorization", `Bearer ${issued.token}`)
      .expect(200);
    expect(response.body.id).toBe(alarmId.toLowerCase());
    await request(externalApi)
      .delete("/v1/alarms/not-a-uuid")
      .set("authorization", `Bearer ${issued.token}`)
      .expect(400);
  });

  it("fire_at は小数秒を切り捨て、配送に要する余裕より近い日時は 400", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    context.setNow(new Date("2026-09-02T12:00:00.800Z"));
    // 切り捨てると 12:00:30 で、リードタイム (30 秒) にわずかに足りない
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: "2026-09-02T12:00:30.900Z" })
      .expect(400);
    const response = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: `2026-09-02T12:00:${MIN_FIRE_AT_LEAD_SECONDS + 1}.900Z` })
      .expect(201);
    expect(response.body.fire_at).toBe(`2026-09-02T12:00:${MIN_FIRE_AT_LEAD_SECONDS + 1}.000Z`);
  });

  it("id が UUID でなければ 400", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ id: "not-a-uuid", fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(400);
  });

  it("ボディが上限を超えたら 413", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const response = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .set("content-type", "application/json")
      .send(JSON.stringify({ fire_at: toIso8601Seconds(FIRE_AT), title: "a".repeat(40 * 1024) }))
      .expect(413);
    expect(response.body.error.code).toBe("payload_too_large");
  });

  it("存在しないアラームの取り消しは 404", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await request(externalApi)
      .delete("/v1/alarms/00000000-0000-4000-8000-000000000000")
      .set("authorization", `Bearer ${issued.token}`)
      .expect(404);
  });
});

describe("プラン別の配送先端末", () => {
  /**
   * 2 台を登録順が分かる形で用意する。
   * createdAt は deps.now() で決まるため、時刻を進めて同着にせず、
   * device_id の辞書順と登録順が逆になる名前にして「登録順で選んでいるか」を確かめられるようにする
   */
  async function registerTwoDevices(): Promise<void> {
    await registerDevice("device-b", "fcm-token-first");
    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    await registerDevice("device-a", "fcm-token-second");
  }

  /** batchIndex 回目の送信が、どの端末の FCM トークンへ宛てられたかを送った順に返す */
  function sentTokens(batchIndex: number): string[] {
    return context.sentBatches[batchIndex].map((message) => (message as TokenMessage).token);
  }

  /** batchIndex 番目に送った push の、宛先の FCM トークンと指示 (schedule / cancel) の組 */
  function sentActions(batchIndex: number): [string, unknown][] {
    return context.sentBatches[batchIndex].map((message) => [
      (message as TokenMessage).token,
      (message.apns?.payload?.alarm as { action?: unknown } | undefined)?.action,
    ]);
  }

  it("無料プランは 2 台登録していても最後に登録した 1 台だけへ登録を送り、初めての登録ではほかの端末へ何も送らない (機種変更した新しい iPhone が鳴る)", async () => {
    await registerTwoDevices();
    const issued = await issueApiToken();

    const response = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT), title: "Deploy finished" })
      .expect(201);
    expect(response.body.delivery).toEqual({ success_count: 1, failure_count: 0 });
    expect(sentActions(0)).toEqual([["fcm-token-second", "schedule"]]);

    // 2 台目以降の端末登録自体は受け付けたまま (登録は拒否せず配送先だけを絞る)
    const devices = await request(appApi)
      .get("/v1/devices")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(devices.body.devices.map((device: { device_id: string }) => device.device_id)).toEqual([
      "device-b",
      "device-a",
    ]);
  });

  it("pro プランは登録済みの全端末へ配送する", async () => {
    await registerTwoDevices();
    const issued = await issueApiToken();
    await userRef(context.deps.firestore, context.uid).update({ plan: "pro", proExpiresAt: null });

    const response = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT), title: "Deploy finished" })
      .expect(201);
    expect(response.body.delivery).toEqual({ success_count: 2, failure_count: 0 });
    expect(sentTokens(0)).toEqual(["fcm-token-first", "fcm-token-second"]);
  });

  it("pro の失効日時を過ぎていれば、plan が pro のままでも最後に登録した 1 台だけへ配送する", async () => {
    await registerTwoDevices();
    const issued = await issueApiToken();
    await userRef(context.deps.firestore, context.uid).update({
      plan: "pro",
      proExpiresAt: Timestamp.fromMillis(TEST_NOW.getTime() - 1),
    });

    const response = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(201);
    expect(response.body.delivery).toEqual({ success_count: 1, failure_count: 0 });
    expect(sentActions(0)).toEqual([["fcm-token-second", "schedule"]]);
  });

  it("無料プランで登録の後に新しい端末を登録してから同じ id で登録し直すと、前の端末へ取り消しを送る (前の時刻に鳴らさない)", async () => {
    await registerDevice("device-1", "fcm-token-1");
    const issued = await issueApiToken();
    const created = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(201);
    expect(sentActions(0)).toEqual([["fcm-token-1", "schedule"]]);
    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    await registerDevice("device-2", "fcm-token-2");

    expect(
      (
        await request(externalApi)
          .post("/v1/alarms")
          .set("authorization", `Bearer ${issued.token}`)
          .send({ id: created.body.id, fire_at: toIso8601Seconds(new Date(FIRE_AT.getTime() + 60_000)) })
          .expect(200)
      ).body.delivery,
    ).toEqual({ success_count: 2, failure_count: 0 });
    expect(sentActions(context.sentBatches.length - 1)).toEqual([
      ["fcm-token-1", "cancel"],
      ["fcm-token-2", "schedule"],
    ]);
  });

  it("無料プランで登録の後に新しい端末を登録しても、取り消しは登録を受け取った前の端末にも届く", async () => {
    await registerDevice("device-1", "fcm-token-1");
    const issued = await issueApiToken();
    const created = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(201);
    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    await registerDevice("device-2", "fcm-token-2");

    await request(externalApi)
      .delete(`/v1/alarms/${created.body.id}`)
      .set("authorization", `Bearer ${issued.token}`)
      .expect(200);

    expect(sentActions(context.sentBatches.length - 1)).toEqual([
      ["fcm-token-1", "cancel"],
      ["fcm-token-2", "cancel"],
    ]);
  });

  it("2 台のうち 1 台だけ失敗した配送を、全台成功として報告しない", async () => {
    await registerTwoDevices();
    const issued = await issueApiToken();
    await userRef(context.deps.firestore, context.uid).update({ plan: "pro", proExpiresAt: null });
    context.failNextPushForToken("fcm-token-second");

    const response = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(201);
    expect(response.body.delivery).toEqual({ success_count: 1, failure_count: 1 });

    const stored = await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .doc(response.body.id)
      .get();
    expect(stored.get("delivery").failureCount).toBe(1);
    expect(stored.get("delivery").errors).toEqual(["messaging/invalid-registration-token"]);
  });

  it("取り消しは全端末へ届ける (pro で両方の端末に登録した後に失効しても、配送先から外れた端末のアラームも消す)", async () => {
    await registerTwoDevices();
    const issued = await issueApiToken();
    await userRef(context.deps.firestore, context.uid).update({ plan: "pro", proExpiresAt: null });
    const created = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT), title: "Deploy finished" })
      .expect(201);
    expect(sentTokens(0)).toEqual(["fcm-token-first", "fcm-token-second"]);

    await userRef(context.deps.firestore, context.uid).update({ plan: "free" });
    const canceled = await request(externalApi)
      .delete(`/v1/alarms/${created.body.id}`)
      .set("authorization", `Bearer ${issued.token}`)
      .expect(200);
    expect(canceled.body.delivery).toEqual({ success_count: 2, failure_count: 0 });
    expect(sentActions(1)).toEqual([
      ["fcm-token-first", "cancel"],
      ["fcm-token-second", "cancel"],
    ]);
  });

  it("登録の push に FCM が登録されていないと返した端末は送り先から外れ、無料プランの次の登録は残った端末へ送る", async () => {
    await registerTwoDevices();
    const issued = await issueApiToken();
    context.unregisterFCMToken("fcm-token-second");

    expect(
      (
        await request(externalApi)
          .post("/v1/alarms")
          .set("authorization", `Bearer ${issued.token}`)
          .send({ fire_at: toIso8601Seconds(FIRE_AT) })
          .expect(201)
      ).body.delivery,
    ).toEqual({ success_count: 0, failure_count: 1 });
    expect((await listDevices(context.deps.firestore, context.uid)).map((device) => device.deviceId)).toEqual([
      "device-b",
    ]);

    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(201);
    expect(sentActions(1)).toEqual([["fcm-token-first", "schedule"]]);
  });

  it("無料プランで、送り先から外れた古い端末が新しいトークンで登録し直しても、配送先は後から登録した端末のまま変わらない", async () => {
    await registerTwoDevices();
    const issued = await issueApiToken();
    /** アラームを 1 件登録し、その id を返す */
    async function postAlarm(): Promise<string> {
      return (
        await request(externalApi)
          .post("/v1/alarms")
          .set("authorization", `Bearer ${issued.token}`)
          .send({ fire_at: toIso8601Seconds(FIRE_AT) })
          .expect(201)
      ).body.id;
    }
    const alarmID = await postAlarm();
    context.unregisterFCMToken("fcm-token-first");
    // 取り消しは全端末へ送るため、古い端末のトークンが登録されていないと返る
    await cancelFromService(issued.token, alarmID).expect(200);
    context.setNow(new Date(TEST_NOW.getTime() + 2000));
    await registerDevice("device-b", "fcm-token-first-new");

    await postAlarm();

    expect(sentActions(context.sentBatches.length - 1)).toEqual([["fcm-token-second", "schedule"]]);
  });

  it("送った後に同じ端末が新しい FCM トークンで登録し直していたら、古いトークンが登録されていないと返されても送り先から外さない", async () => {
    await registerDevice("device-a", "fcm-token-old");
    const sentDevices = await listDevices(context.deps.firestore, context.uid);
    await registerDevice("device-a", "fcm-token-new");

    await clearUnregisteredFCMTokens(context.deps.firestore, context.uid, sentDevices, ["fcm-token-old"]);

    expect(await listDevices(context.deps.firestore, context.uid)).toMatchObject([
      { deviceId: "device-a", fcmToken: "fcm-token-new" },
    ]);
  });

  /**
   * 端末の文書を読んだ直後に operation を割り込ませて、device-a の古いトークンを送り先から外す処理を実行する。
   * 外す処理が読んだ内容は、割り込みの前の (古いトークンの) ものになる
   */
  async function clearOldTokenWithInterruptionAfterRead(operation: () => Promise<unknown>): Promise<void> {
    const sentDevices = await listDevices(context.deps.firestore, context.uid);
    const originalGet = DocumentReference.prototype.get;
    const deviceReadSpy = vi
      .spyOn(DocumentReference.prototype, "get")
      .mockImplementationOnce(async function (this: DocumentReference) {
        const snapshot = await originalGet.call(this);
        await operation();
        return snapshot;
      });
    try {
      await clearUnregisteredFCMTokens(context.deps.firestore, context.uid, sentDevices, ["fcm-token-old"]);
    } finally {
      deviceReadSpy.mockRestore();
    }
  }

  it("端末の文書を読んだ後、書く前に新しいトークンで登録し直されたら、新しいトークンを残す", async () => {
    await registerDevice("device-a", "fcm-token-old");

    await clearOldTokenWithInterruptionAfterRead(() => registerDevice("device-a", "fcm-token-new"));

    expect(await listDevices(context.deps.firestore, context.uid)).toMatchObject([
      { deviceId: "device-a", fcmToken: "fcm-token-new" },
    ]);
  });

  it("端末の文書を読んだ後、書く前に端末が削除されたら、文書を作り直さずに終わる", async () => {
    await registerDevice("device-a", "fcm-token-old");
    const deviceRef = userRef(context.deps.firestore, context.uid).collection(collections.devices).doc("device-a");

    await clearOldTokenWithInterruptionAfterRead(() => deviceRef.delete());

    expect((await deviceRef.get()).exists).toBe(false);
  });

  /** 端末の文書の書き込みを error で 1 回失敗させて、device-a を送り先から外す */
  async function clearOldTokenWithUpdateError(error: Error): Promise<void> {
    await registerDevice("device-a", "fcm-token-old");
    const deviceUpdateSpy = vi.spyOn(DocumentReference.prototype, "update").mockRejectedValueOnce(error);
    try {
      await clearFCMTokens(context.uid, ["fcm-token-old"]);
    } finally {
      deviceUpdateSpy.mockRestore();
    }
  }

  it("端末の文書が無いという理由 (NOT_FOUND) で書き込みに失敗したら、外すものが無いため例外にしない", async () => {
    await expect(
      clearOldTokenWithUpdateError(Object.assign(new Error("no document"), { code: GrpcStatus.NOT_FOUND })),
    ).resolves.toBeUndefined();
  });

  it("条件の不一致でも文書の不在でもない理由で書き込みに失敗したら、外せたことにせず例外を返す", async () => {
    await expect(clearOldTokenWithUpdateError(new Error("write failed"))).rejects.toThrow("write failed");
  });

  it("FCM が登録されていないと返したトークンの端末だけを送り先から外し、文書は残す。繰り返しても同じ結果になる (冪等)", async () => {
    await registerTwoDevices();
    const devices = await listDevices(context.deps.firestore, context.uid);

    await clearUnregisteredFCMTokens(context.deps.firestore, context.uid, devices, ["fcm-token-first"]);
    await clearUnregisteredFCMTokens(context.deps.firestore, context.uid, devices, ["fcm-token-first"]);

    expect(await listDevices(context.deps.firestore, context.uid)).toMatchObject([
      { deviceId: "device-a", fcmToken: "fcm-token-second" },
    ]);
    const cleared = await userRef(context.deps.firestore, context.uid)
      .collection(collections.devices)
      .doc("device-b")
      .get();
    expect(cleared.get("fcmToken")).toBeNull();
    expect((cleared.get("createdAt") as Timestamp).toMillis()).toBe(TEST_NOW.getTime());
  });
});

describe("アラーム履歴", () => {
  it("アプリ向け API から新しい順に取得できる", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const first = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT), title: "first" })
      .expect(201);
    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    const second = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT), title: "second" })
      .expect(201);

    const history = await request(appApi)
      .get("/v1/alarms")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(history.body.alarms.map((alarm: { id: string }) => alarm.id)).toEqual([
      second.body.id,
      first.body.id,
    ]);
  });

  it("cursor で続きを取得できる", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    // 無料プランは 3 件で cursor を無視するため、cursor によるページングは pro プラン前提で確かめる
    await userRef(context.deps.firestore, context.uid).update({ plan: "pro", proExpiresAt: null });
    const ids: string[] = [];
    for (const index of [0, 1, 2]) {
      context.setNow(new Date(TEST_NOW.getTime() + index * 1000));
      const created = await request(externalApi)
        .post("/v1/alarms")
        .set("authorization", `Bearer ${issued.token}`)
        .send({ fire_at: toIso8601Seconds(FIRE_AT), title: `alarm-${index}` })
        .expect(201);
      ids.push(created.body.id);
    }

    const first = await request(appApi)
      .get("/v1/alarms?limit=2")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(first.body.alarms.map((alarm: { id: string }) => alarm.id)).toEqual([ids[2], ids[1]]);
    expect(first.body.next_cursor).not.toBeNull();

    const second = await request(appApi)
      .get(`/v1/alarms?limit=2&cursor=${first.body.next_cursor}`)
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(second.body.alarms.map((alarm: { id: string }) => alarm.id)).toEqual([ids[0]]);
    expect(second.body.next_cursor).toBeNull();
  });

  it("形式が不正な cursor は 400", async () => {
    await request(appApi)
      .get("/v1/alarms?cursor=not-a-cursor")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(400);
    // Firestore の Timestamp の範囲を外れる時刻
    const outOfRange = Buffer.from("9007199254740991:x", "utf8").toString("base64url");
    await request(appApi)
      .get(`/v1/alarms?cursor=${outOfRange}`)
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(400);
    // ドキュメント id として使えない文字を含む
    const invalidId = Buffer.from("0:a/b", "utf8").toString("base64url");
    await request(appApi)
      .get(`/v1/alarms?cursor=${invalidId}`)
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(400);
  });

  it("cursor のアラームが削除されていても続きを辿れる", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    // 無料プランは 3 件で cursor を無視するため、cursor によるページングは pro プラン前提で確かめる
    await userRef(context.deps.firestore, context.uid).update({ plan: "pro", proExpiresAt: null });
    const ids: string[] = [];
    for (const index of [0, 1, 2]) {
      context.setNow(new Date(TEST_NOW.getTime() + index * 1000));
      const created = await request(externalApi)
        .post("/v1/alarms")
        .set("authorization", `Bearer ${issued.token}`)
        .send({ fire_at: toIso8601Seconds(FIRE_AT) })
        .expect(201);
      ids.push(created.body.id);
    }
    const first = await request(appApi)
      .get("/v1/alarms?limit=2")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);

    // cursor が指すアラームが削除されても、残りを辿れる
    await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .doc(ids[1])
      .delete();

    const second = await request(appApi)
      .get(`/v1/alarms?limit=2&cursor=${first.body.next_cursor}`)
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(second.body.alarms.map((alarm: { id: string }) => alarm.id)).toEqual([ids[0]]);
  });

  it("limit が範囲外なら 400", async () => {
    await request(appApi)
      .get("/v1/alarms?limit=0")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(400);
  });

  it("各要素に delivery と updated_at が含まれる", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const created = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT), title: "Deploy finished" })
      .expect(201);

    const history = await request(appApi)
      .get("/v1/alarms")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(history.body.alarms[0]).toMatchObject({
      id: created.body.id,
      delivery: { success_count: 1, failure_count: 0 },
      updated_at: TEST_NOW.toISOString(),
      device_reports: [],
    });
  });

  it("無料プランは直近 3 件までで、cursor を渡しても next_cursor は常に null", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const ids: string[] = [];
    for (const index of [0, 1, 2, 3]) {
      context.setNow(new Date(TEST_NOW.getTime() + index * 1000));
      const created = await request(externalApi)
        .post("/v1/alarms")
        .set("authorization", `Bearer ${issued.token}`)
        .send({ fire_at: toIso8601Seconds(FIRE_AT), title: `alarm-${index}` })
        .expect(201);
      ids.push(created.body.id);
    }

    const response = await request(appApi)
      .get("/v1/alarms")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(response.body.alarms.map((alarm: { id: string }) => alarm.id)).toEqual([
      ids[3],
      ids[2],
      ids[1],
    ]);
    expect(response.body.next_cursor).toBeNull();

    // 形式として妥当な cursor でも、無料プランでは先頭ページに固定する
    const validCursor = Buffer.from("0:some-id", "utf8").toString("base64url");
    const withCursor = await request(appApi)
      .get(`/v1/alarms?cursor=${validCursor}`)
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(withCursor.body.alarms.map((alarm: { id: string }) => alarm.id)).toEqual([
      ids[3],
      ids[2],
      ids[1],
    ]);
    expect(withCursor.body.next_cursor).toBeNull();

    const limited = await request(appApi)
      .get("/v1/alarms?limit=1")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(limited.body.alarms.map((alarm: { id: string }) => alarm.id)).toEqual([ids[3]]);
  });

  it("pro プランは全件返り、limit を渡すと next_cursor が返る", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await userRef(context.deps.firestore, context.uid).update({ plan: "pro", proExpiresAt: null });
    const ids: string[] = [];
    for (const index of [0, 1, 2, 3]) {
      context.setNow(new Date(TEST_NOW.getTime() + index * 1000));
      const created = await request(externalApi)
        .post("/v1/alarms")
        .set("authorization", `Bearer ${issued.token}`)
        .send({ fire_at: toIso8601Seconds(FIRE_AT), title: `alarm-${index}` })
        .expect(201);
      ids.push(created.body.id);
    }

    const all = await request(appApi)
      .get("/v1/alarms")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(all.body.alarms).toHaveLength(4);
    expect(all.body.next_cursor).toBeNull();

    const paged = await request(appApi)
      .get("/v1/alarms?limit=2")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(paged.body.alarms).toHaveLength(2);
    expect(paged.body.next_cursor).not.toBeNull();
  });
});

describe("端末からの反映結果の報告", () => {
  async function createAlarm(): Promise<{ id: string; token: string }> {
    await registerDevice();
    const issued = await issueApiToken();
    const created = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT), title: "Deploy finished" })
      .expect(201);
    return { id: created.body.id, token: issued.token };
  }

  function postDeviceReport(alarmId: string, body: Record<string, unknown>) {
    return request(appApi)
      .post(`/v1/alarms/${alarmId}/device-reports`)
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .send(body);
  }

  it("報告を送ると deviceReports に保存され、GET /v1/alarms の device_reports に出る (reported_at は出ない)", async () => {
    const { id } = await createAlarm();
    const response = await postDeviceReport(id, {
      device_id: "device-1",
      action: "schedule",
      result: "applied",
      occurred_at: "2026-09-02T00:00:10Z",
      fire_at: toIso8601Seconds(FIRE_AT),
    }).expect(200);
    expect(response.body).toEqual({ alarm_id: id, device_id: "device-1" });

    const history = await request(appApi)
      .get("/v1/alarms")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(history.body.alarms[0].device_reports).toEqual([
      {
        device_id: "device-1",
        action: "schedule",
        result: "applied",
        error: null,
        occurred_at: "2026-09-02T00:00:10.000Z",
      },
    ]);
  });

  it("同じ報告を 2 回送っても 1 件のまま (冪等)。内容を変えて送ると上書きされる", async () => {
    const { id } = await createAlarm();
    const base = {
      device_id: "device-1",
      action: "schedule",
      result: "applied",
      occurred_at: "2026-09-02T00:00:10Z",
      fire_at: toIso8601Seconds(FIRE_AT),
    };
    await postDeviceReport(id, base).expect(200);
    await postDeviceReport(id, base).expect(200);

    const alarmRef = userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(id);
    const afterRepeat = await alarmRef.get();
    expect(Object.keys(afterRepeat.get("deviceReports"))).toEqual(["device-1"]);

    await postDeviceReport(id, { ...base, result: "failed", error: "AlarmKit denied" }).expect(200);
    const afterOverwrite = await alarmRef.get();
    expect(Object.keys(afterOverwrite.get("deviceReports"))).toEqual(["device-1"]);
    expect(afterOverwrite.get("deviceReports")["device-1"]).toMatchObject({
      result: "failed",
      error: "AlarmKit denied",
    });
  });

  it("存在しないアラームへの報告は 404、alarmId が UUID でなければ 400、body 不正は 400", async () => {
    const { id } = await createAlarm();
    const validBody = {
      device_id: "device-1",
      action: "schedule",
      result: "applied",
      occurred_at: "2026-09-02T00:00:10Z",
      fire_at: toIso8601Seconds(FIRE_AT),
    };
    const notFound = await postDeviceReport(
      "00000000-0000-4000-8000-000000000000",
      validBody,
    ).expect(404);
    expect(notFound.body.error.code).toBe("alarm_not_found");

    await postDeviceReport("not-a-uuid", validBody).expect(400);
    await postDeviceReport(id, { ...validBody, result: "ok" }).expect(400);
  });

  it("大文字の UUID で報告しても小文字のアラームに届く", async () => {
    const { id } = await createAlarm();
    const response = await postDeviceReport(id.toUpperCase(), {
      device_id: "device-1",
      action: "schedule",
      result: "applied",
      occurred_at: "2026-09-02T00:00:10Z",
      fire_at: toIso8601Seconds(FIRE_AT),
    }).expect(200);
    expect(response.body.alarm_id).toBe(id);

    const stored = await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .doc(id)
      .get();
    expect(stored.get("deviceReports")).toHaveProperty("device-1");
  });

  it("登録していない device_id で報告すると 404 device_not_found、GET の device_reports は空のまま", async () => {
    const { id } = await createAlarm();
    const response = await postDeviceReport(id, {
      device_id: "device-unregistered",
      action: "schedule",
      result: "applied",
      occurred_at: "2026-09-02T00:00:10Z",
      fire_at: toIso8601Seconds(FIRE_AT),
    }).expect(404);
    expect(response.body.error.code).toBe("device_not_found");

    const history = await request(appApi)
      .get("/v1/alarms")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(history.body.alarms[0].device_reports).toEqual([]);
  });

  it("報告を保存した後に外部 API で再スケジュールすると device_reports が空になる。古い fire_at の報告は 409 で弾かれ、新しい fire_at の報告は入る", async () => {
    const { id, token } = await createAlarm();
    await postDeviceReport(id, {
      device_id: "device-1",
      action: "schedule",
      result: "applied",
      occurred_at: "2026-09-02T00:00:10Z",
      fire_at: toIso8601Seconds(FIRE_AT),
    }).expect(200);

    const rescheduled = new Date(FIRE_AT.getTime() + 60 * 60 * 1000);
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${token}`)
      .send({ id, fire_at: toIso8601Seconds(rescheduled), title: "Deploy finished" })
      .expect(200);

    const history = await request(appApi)
      .get("/v1/alarms")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(history.body.alarms[0].device_reports).toEqual([]);
    // 再スケジュールの push の結果 (端末 1 台への配送) が、前の登録の配送結果に上書きされず反映されている
    expect(history.body.alarms[0].delivery).toEqual({ success_count: 1, failure_count: 0 });

    const rescheduledAlarm = await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .doc(id)
      .get();
    // 再スケジュールの配送が記録されている (前の登録の delivery.sentAt が引き継がれて null のままになっていない)
    expect(rescheduledAlarm.get("delivery").sentAt).not.toBeNull();

    // 再スケジュール前の登録に対する報告が遅れて届いた場合。現在の登録の fireAt と一致しないため 409 で弾き、書き込まない
    const stale = await postDeviceReport(id, {
      device_id: "device-1",
      action: "schedule",
      result: "applied",
      occurred_at: "2026-09-02T00:00:20Z",
      fire_at: toIso8601Seconds(FIRE_AT),
    }).expect(409);
    expect(stale.body.error.code).toBe("alarm_revision_mismatch");

    const afterStale = await request(appApi)
      .get("/v1/alarms")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(afterStale.body.alarms[0].device_reports).toEqual([]);

    // 現在の登録の fireAt と一致する報告は受け付ける
    await postDeviceReport(id, {
      device_id: "device-1",
      action: "schedule",
      result: "applied",
      occurred_at: "2026-09-02T00:00:30Z",
      fire_at: toIso8601Seconds(rescheduled),
    }).expect(200);

    const afterCurrent = await request(appApi)
      .get("/v1/alarms")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(afterCurrent.body.alarms[0].device_reports).toHaveLength(1);
  });

  it("fire_at が現在の登録と 1 時間ずれた schedule 報告は 409 alarm_revision_mismatch、deviceReports は空のまま", async () => {
    const { id } = await createAlarm();
    const mismatched = new Date(FIRE_AT.getTime() + 60 * 60 * 1000);
    const response = await postDeviceReport(id, {
      device_id: "device-1",
      action: "schedule",
      result: "applied",
      occurred_at: "2026-09-02T00:00:10Z",
      fire_at: toIso8601Seconds(mismatched),
    }).expect(409);
    expect(response.body.error.code).toBe("alarm_revision_mismatch");

    const stored = await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .doc(id)
      .get();
    expect(stored.get("deviceReports")).toEqual({});
  });

  it("action が schedule で fire_at を省くと 400 invalid_argument", async () => {
    const { id } = await createAlarm();
    const response = await postDeviceReport(id, {
      device_id: "device-1",
      action: "schedule",
      result: "applied",
      occurred_at: "2026-09-02T00:00:10Z",
    }).expect(400);
    expect(response.body.error.code).toBe("invalid_argument");
  });

  it("action が cancel なら fire_at が無くても 200 で device_reports に出る", async () => {
    const { id } = await createAlarm();
    const response = await postDeviceReport(id, {
      device_id: "device-1",
      action: "cancel",
      result: "applied",
      occurred_at: "2026-09-02T00:00:10Z",
    }).expect(200);
    expect(response.body).toEqual({ alarm_id: id, device_id: "device-1" });

    const history = await request(appApi)
      .get("/v1/alarms")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(history.body.alarms[0].device_reports).toEqual([
      {
        device_id: "device-1",
        action: "cancel",
        result: "applied",
        error: null,
        occurred_at: "2026-09-02T00:00:10.000Z",
      },
    ]);
  });

  it("報告を保存した後に外部 API で同じ内容を再送しても device_reports は残る", async () => {
    const { id, token } = await createAlarm();
    await postDeviceReport(id, {
      device_id: "device-1",
      action: "schedule",
      result: "applied",
      occurred_at: "2026-09-02T00:00:10Z",
      fire_at: toIso8601Seconds(FIRE_AT),
    }).expect(200);

    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${token}`)
      .send({ id, fire_at: toIso8601Seconds(FIRE_AT), title: "Deploy finished" })
      .expect(200);

    const stored = await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .doc(id)
      .get();
    expect(Object.keys(stored.get("deviceReports"))).toEqual(["device-1"]);
  });

  it("報告を保存した後に DELETE で取り消しても device_reports は残る", async () => {
    const { id, token } = await createAlarm();
    await postDeviceReport(id, {
      device_id: "device-1",
      action: "schedule",
      result: "applied",
      occurred_at: "2026-09-02T00:00:10Z",
      fire_at: toIso8601Seconds(FIRE_AT),
    }).expect(200);

    const response = await request(externalApi)
      .delete(`/v1/alarms/${id}`)
      .set("authorization", `Bearer ${token}`)
      .expect(200);
    expect(response.body.status).toBe("canceled");

    const stored = await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .doc(id)
      .get();
    expect(stored.get("status")).toBe("canceled");
    expect(Object.keys(stored.get("deviceReports"))).toEqual(["device-1"]);
  });

  it("occurred_at が新しい失敗報告の後に古い成功報告が届いても、失敗のまま残る (200 は返す)", async () => {
    const { id } = await createAlarm();
    await postDeviceReport(id, {
      device_id: "device-1",
      action: "schedule",
      result: "failed",
      error: "AlarmKit denied",
      occurred_at: "2026-09-02T00:00:20Z",
      fire_at: toIso8601Seconds(FIRE_AT),
    }).expect(200);

    const response = await postDeviceReport(id, {
      device_id: "device-1",
      action: "schedule",
      result: "applied",
      occurred_at: "2026-09-02T00:00:10Z",
      fire_at: toIso8601Seconds(FIRE_AT),
    }).expect(200);
    // 古い報告でも、端末はキューから消してよいので通常どおり 200 を返す
    expect(response.body).toEqual({ alarm_id: id, device_id: "device-1" });

    const history = await request(appApi)
      .get("/v1/alarms")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(history.body.alarms[0].device_reports).toEqual([
      {
        device_id: "device-1",
        action: "schedule",
        result: "failed",
        error: "AlarmKit denied",
        occurred_at: "2026-09-02T00:00:20.000Z",
      },
    ]);
  });

  it("occurred_at が古い報告の後に新しい報告が届くと上書きされる", async () => {
    const { id } = await createAlarm();
    await postDeviceReport(id, {
      device_id: "device-1",
      action: "schedule",
      result: "failed",
      error: "AlarmKit denied",
      occurred_at: "2026-09-02T00:00:10Z",
      fire_at: toIso8601Seconds(FIRE_AT),
    }).expect(200);

    await postDeviceReport(id, {
      device_id: "device-1",
      action: "schedule",
      result: "applied",
      occurred_at: "2026-09-02T00:00:20Z",
      fire_at: toIso8601Seconds(FIRE_AT),
    }).expect(200);

    const history = await request(appApi)
      .get("/v1/alarms")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(history.body.alarms[0].device_reports).toEqual([
      {
        device_id: "device-1",
        action: "schedule",
        result: "applied",
        error: null,
        occurred_at: "2026-09-02T00:00:20.000Z",
      },
    ]);
  });
});

describe("匿名アカウントの統合", () => {
  /**
   * 匿名アカウント側に端末・API トークン・アラーム・利用数を書き込む (アプリの匿名認証で使っていた状態)。
   * 端末の既定の updatedAt は TEST_NOW で、Apple 側で同じ端末を登録し直した値との新旧を比べるテストだけが古い日時を渡す
   */
  async function seedAnonymousAccount(deviceId = "device-anonymous", updatedAt = TEST_NOW): Promise<void> {
    const anonymousUser = userRef(context.deps.firestore, ANONYMOUS_UID);
    const batch = context.deps.firestore.batch();
    batch.set(anonymousUser, {
      plan: "free",
      monthlyUsage: { month: "2026-09", scheduledAlarmCount: 7 },
      createdAt: Timestamp.fromDate(TEST_NOW),
      updatedAt: Timestamp.fromDate(TEST_NOW),
    });
    batch.set(anonymousUser.collection(collections.devices).doc(deviceId), {
      fcmToken: "fcm-token-anonymous",
      platform: "ios",
      createdAt: Timestamp.fromDate(new Date("2026-08-01T00:00:00Z")),
      updatedAt: Timestamp.fromDate(updatedAt),
    });
    batch.set(anonymousUser.collection(collections.apiTokens).doc("token-anonymous"), { hash: "dummy-hash", revokedAt: null });
    batch.set(anonymousUser.collection(collections.alarms).doc("alarm-anonymous"), { title: "Deploy finished" });
    await batch.commit();
  }

  /**
   * 統合先 (VALID_ID_TOKEN) として統合を呼ぶ。統合元の既定は正しい匿名アカウントのトークンで、
   * 拒否の確認をするテストだけが別のトークンを渡す
   */
  function merge(anonymousIdToken: string = ANONYMOUS_ID_TOKEN) {
    return request(appApi)
      .post("/v1/account/merge")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .send({ anonymous_id_token: anonymousIdToken });
  }

  beforeEach(() => {
    context.setSignInProvider("apple.com");
  });

  it("匿名側の端末が送り先から外れていたら、Apple 側へ移さない", async () => {
    await registerDevice("device-shared", "fcm-token-apple");
    await seedAnonymousAccount("device-shared", new Date(TEST_NOW.getTime() + 1000));
    await clearFCMTokens(ANONYMOUS_UID, ["fcm-token-anonymous"]);

    await merge().expect(200);

    expect(await listDevices(context.deps.firestore, context.uid)).toMatchObject([
      { deviceId: "device-shared", fcmToken: "fcm-token-apple" },
    ]);
  });

  it("Apple 側の同じ端末が送り先から外れていたら、匿名側の値が古くても匿名側のトークンで送れるようにする", async () => {
    await registerDevice("device-shared", "fcm-token-apple");
    await seedAnonymousAccount("device-shared", new Date(TEST_NOW.getTime() - 1000));
    await clearFCMTokens(context.uid, ["fcm-token-apple"]);

    await merge().expect(200);

    expect(await listDevices(context.deps.firestore, context.uid)).toMatchObject([
      { deviceId: "device-shared", fcmToken: "fcm-token-anonymous" },
    ]);
  });

  it("Apple 側で外れていた端末に届かなかった取り消しは、統合の後にその端末が登録した時に送る", async () => {
    await registerDevice("device-shared", "fcm-token-apple");
    const issued = await issueApiToken();
    const response = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(201);
    await clearFCMTokens(context.uid, ["fcm-token-apple"]);
    await cancelAlarm(context.deps, context.uid, response.body.id);
    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    await seedAnonymousAccount("device-shared");
    await merge().expect(200);
    const sentBefore = context.sentBatches.length;

    await registerDevice("device-shared", "fcm-token-anonymous");

    expect(
      context.sentBatches.slice(sentBefore).flat().map((message) => [(message as TokenMessage).token, message.apns?.payload?.alarm]),
    ).toMatchObject([["fcm-token-anonymous", { id: response.body.id, action: "cancel" }]]);
  });

  it("Apple 側の同じ端末がトークンを持っていても、匿名側の値の方が新しければ匿名側のトークンで上書きする", async () => {
    await registerDevice("device-shared", "fcm-token-apple");
    await seedAnonymousAccount("device-shared", new Date(TEST_NOW.getTime() + 1000));

    await merge().expect(200);

    expect(await listDevices(context.deps.firestore, context.uid)).toMatchObject([
      { deviceId: "device-shared", fcmToken: "fcm-token-anonymous" },
    ]);
  });

  it("Apple 側が端末数の上限に達していても、送り先から外れた端末があれば、そのうち登録の最も古い端末と入れ替えて匿名側の端末を移す", async () => {
    await registerMaxDevicesWithTwoCleared();
    await seedAnonymousAccount();

    await merge().expect(200);

    const deviceIDs = await deviceIds(context.uid);
    expect(deviceIDs).toHaveLength(MAX_DEVICES_PER_USER);
    expect(deviceIDs).toContain("device-anonymous");
    expect(deviceIDs).toContain("device-3");
    expect(deviceIDs).not.toContain("device-5");
  });

  it("Apple 側の上限で、送り先から外れた端末が匿名側から上書きされる時は、その端末を入れ替えに使わない", async () => {
    await registerMaxDevicesWithTwoCleared();
    await registerDevice("device-3", "fcm-token-3-new");
    await seedAnonymousAccount("device-5");
    // 入れ替えの候補が無いため、上書きではないこの端末は移らない
    await seedAnonymousAccount("device-anonymous");

    await merge().expect(200);

    const deviceIDs = await deviceIds(context.uid);
    expect(deviceIDs).toHaveLength(MAX_DEVICES_PER_USER);
    expect(deviceIDs).not.toContain("device-anonymous");
    expect(await listDevices(context.deps.firestore, context.uid)).toContainEqual(
      expect.objectContaining({ deviceId: "device-5", fcmToken: "fcm-token-anonymous" }),
    );
  });

  it("Apple 側の上限で、匿名側でも同じ端末が送り先から外れていたら、その端末と入れ替えて匿名側の別の端末を移す", async () => {
    await registerMaxDevicesWithTwoCleared();
    await registerDevice("device-3", "fcm-token-3-new");
    await seedAnonymousAccount("device-5");
    await clearFCMTokens(ANONYMOUS_UID, ["fcm-token-anonymous"]);
    await seedAnonymousAccount("device-anonymous");

    await merge().expect(200);

    const deviceIDs = await deviceIds(context.uid);
    expect(deviceIDs).toHaveLength(MAX_DEVICES_PER_USER);
    expect(deviceIDs).toContain("device-anonymous");
    expect(deviceIDs).not.toContain("device-5");
  });

  it("匿名側の端末を Apple 側へ移し、API トークンと利用数は Apple 側のまま残して匿名アカウントを消す", async () => {
    await registerDevice("device-apple", "fcm-token-apple");
    const issued = await issueApiToken("apple-token");
    await seedAnonymousAccount();
    const mergedAt = new Date("2026-09-02T01:00:00Z");
    context.setNow(mergedAt);

    const response = await merge().expect(200);

    expect(response.body.moved_devices).toBe(1);
    expect(await deviceIds(context.uid)).toEqual(["device-anonymous", "device-apple"]);
    const moved = await userRef(context.deps.firestore, context.uid)
      .collection(collections.devices)
      .doc("device-anonymous")
      .get();
    expect(moved.get("fcmToken")).toBe("fcm-token-anonymous");
    // 移した端末は移した時刻で登録したことにする (無料プランでは最後に登録した 1 台が配送先になる)
    expect((moved.get("createdAt") as Timestamp).toMillis()).toBe(mergedAt.getTime());
    const tokens = await userRef(context.deps.firestore, context.uid).collection(collections.apiTokens).get();
    expect(tokens.docs.map((doc) => doc.id)).toEqual([issued.id]);
    const appleUser = await userRef(context.deps.firestore, context.uid).get();
    expect(appleUser.get("monthlyUsage.scheduledAlarmCount")).toBe(0);

    expect(context.deletedAuthUids).toEqual([ANONYMOUS_UID]);
    expect((await userRef(context.deps.firestore, ANONYMOUS_UID).get()).exists).toBe(false);
    expect(await deviceIds(ANONYMOUS_UID)).toEqual([]);
    const anonymousTokens = await userRef(context.deps.firestore, ANONYMOUS_UID).collection(collections.apiTokens).get();
    expect(anonymousTokens.size).toBe(0);
  });

  it("匿名アカウントを消せたら統合の記録を残さない", async () => {
    await seedAnonymousAccount();

    await merge().expect(200);

    expect((await context.deps.firestore.collection(collections.accountMerges).doc(ANONYMOUS_UID).get()).exists).toBe(false);
  });

  it("匿名アカウントの削除に失敗したら、定期実行が削除を完了できるよう統合の記録を残す", async () => {
    await seedAnonymousAccount();
    const failingApi = await startTestServer(
      createAppApi({
        ...context.deps,
        deleteUserAccount: async () => {
          throw new Error("auth unavailable");
        },
      }),
    );
    try {
      await request(failingApi)
        .post("/v1/account/merge")
        .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
        .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
        .send({ anonymous_id_token: ANONYMOUS_ID_TOKEN })
        .expect(500);
    } finally {
      await stopTestServer(failingApi);
    }

    const record = await context.deps.firestore.collection(collections.accountMerges).doc(ANONYMOUS_UID).get();
    expect(record.get(accountMergeFields.targetUid)).toBe(context.uid);
    expect(await deviceIds(context.uid)).toEqual(["device-anonymous"]);
  });

  it("Apple 側にドキュメントが無くても、端末を移してユーザードキュメントを作る", async () => {
    await seedAnonymousAccount();

    await merge().expect(200);

    expect(await deviceIds(context.uid)).toEqual(["device-anonymous"]);
    expect((await userRef(context.deps.firestore, context.uid).get()).get("plan")).toBe("free");
  });

  it("再送しても成功し、移した端末は変わらない (冪等)", async () => {
    await seedAnonymousAccount();
    await merge().expect(200);

    const response = await merge().expect(200);

    expect(response.body.moved_devices).toBe(0);
    expect(await deviceIds(context.uid)).toEqual(["device-anonymous"]);
  });

  it("同じ端末を Apple 側で登録し直した値の方が新しければ上書きしない", async () => {
    await seedAnonymousAccount("device-1", new Date("2026-09-01T00:00:00Z"));
    await registerDevice("device-1", "fcm-token-rotated");

    const response = await merge().expect(200);

    expect(response.body.moved_devices).toBe(0);
    const device = await userRef(context.deps.firestore, context.uid).collection(collections.devices).doc("device-1").get();
    expect(device.get("fcmToken")).toBe("fcm-token-rotated");
  });

  it("Apple 側の端末が上限に達していれば移さずに匿名アカウントを消す", async () => {
    for (let index = 0; index < MAX_DEVICES_PER_USER; index += 1) {
      await registerDevice(`device-${index}`, `fcm-token-${index}`);
    }
    await seedAnonymousAccount();

    const response = await merge().expect(200);

    expect(response.body.moved_devices).toBe(0);
    expect(await deviceIds(context.uid)).toHaveLength(MAX_DEVICES_PER_USER);
    expect(context.deletedAuthUids).toEqual([ANONYMOUS_UID]);
  });

  it("統合先が匿名アカウントなら 403 で何も変えない", async () => {
    context.setSignInProvider("anonymous");
    await seedAnonymousAccount();

    const response = await merge().expect(403);

    expect(response.body.error.code).toBe("merge_target_anonymous");
    expect(await deviceIds(ANONYMOUS_UID)).toEqual(["device-anonymous"]);
    expect(context.deletedAuthUids).toEqual([]);
  });

  it("統合元の ID トークンが検証できない・匿名でない・統合先と同じなら 400", async () => {
    await seedAnonymousAccount();

    const invalid = await merge("invalid").expect(400);
    expect(invalid.body.error.code).toBe("invalid_anonymous_id_token");
    // VALID_ID_TOKEN は統合先 (apple.com) 自身のトークン
    const identified = await merge(VALID_ID_TOKEN).expect(400);
    expect(identified.body.error.code).toBe("invalid_anonymous_id_token");
    await request(appApi)
      .post("/v1/account/merge")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .send({})
      .expect(400);

    expect(await deviceIds(ANONYMOUS_UID)).toEqual(["device-anonymous"]);
    expect(context.deletedAuthUids).toEqual([]);
  });

  it("統合元の ID トークンが匿名のままでも、発行後に Apple をリンクしたアカウントなら 400 で何も変えない", async () => {
    await seedAnonymousAccount();
    context.setAnonymousUserProviderIds(["apple.com"]);

    const response = await merge().expect(400);

    expect(response.body.error.code).toBe("invalid_anonymous_id_token");
    expect(await deviceIds(ANONYMOUS_UID)).toEqual(["device-anonymous"]);
    expect(context.deletedAuthUids).toEqual([]);
  });

  it("統合先のアカウントが削除処理中なら 410 で匿名アカウントに触れない", async () => {
    await seedAnonymousAccount();
    await context.deps.firestore.collection(collections.deletedAccounts).doc(context.uid).set({
      [deletedAccountFields.requestedAt]: Timestamp.fromDate(TEST_NOW),
    });

    const response = await merge().expect(410);

    expect(response.body.error.code).toBe("account_deleted");
    expect(await deviceIds(ANONYMOUS_UID)).toEqual(["device-anonymous"]);
    expect(context.deletedAuthUids).toEqual([]);
  });
});

describe("鳴らさない時間帯", () => {
  // 08:00 JST。時間帯の外
  const LOUD_FIRE_AT = new Date("2026-09-02T23:00:00Z");
  const ALARM_ID = "3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e";

  /** アプリ向け API でトークンの時間帯を設定する (null で外す)。応答を確かめられるよう supertest の Test を返す */
  function setQuietHours(tokenID: string, quietHours: typeof OVERNIGHT | null) {
    return request(appApi)
      .patch(`/v1/api-tokens/${tokenID}`)
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .send({ quiet_hours: quietHours });
  }

  it("時間帯に入る要求は 201 で受け付け、端末へは何も配送せず、月間の登録数も消費しない", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await setQuietHours(issued.id, OVERNIGHT).expect(200);

    const response = await postFromService(issued.token, {
      fire_at: toIso8601Seconds(QUIET_FIRE_AT),
      title: "Claude rate limit reset",
    }).expect(201);

    expect(response.body.status).toBe("scheduled");
    expect(response.body.suppressed_by_quiet_hours).toBe(true);
    expect(response.body.delivery).toEqual({ success_count: 0, failure_count: 0 });
    expect(context.sentBatches).toHaveLength(0);
    expect(await monthlyUsage()).toEqual({ month: "2026-09", scheduledAlarmCount: 0 });

    expect(
      (
        await userRef(context.deps.firestore, context.uid)
          .collection(collections.alarms)
          .doc(response.body.id)
          .get()
      ).get("suppressedByQuietHours"),
    ).toBe(true);

    // 同じ内容の再送も配送せず、登録数も増やさない
    await postFromService(issued.token, {
      id: response.body.id,
      fire_at: toIso8601Seconds(QUIET_FIRE_AT),
      title: "Claude rate limit reset",
    }).expect(200);
    expect(context.sentBatches).toHaveLength(0);
    expect(await monthlyUsage()).toEqual({ month: "2026-09", scheduledAlarmCount: 0 });
  });

  it("fire_in で決まる発火時刻も時間帯で判定する", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await setQuietHours(issued.id, OVERNIGHT).expect(200);
    // TEST_NOW (09:00 JST) から 18 時間後 = 03:00 JST
    expect((await postFromService(issued.token, { fire_in: 18 * 60 * 60 }).expect(201)).body.suppressed_by_quiet_hours).toBe(
      true,
    );
    expect(context.sentBatches).toHaveLength(0);
  });

  it("時間帯の外の要求は今までどおり配送して月間の登録数を消費する", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await setQuietHours(issued.id, OVERNIGHT).expect(200);

    expect(
      (await postFromService(issued.token, { fire_at: toIso8601Seconds(LOUD_FIRE_AT) }).expect(201)).body
        .suppressed_by_quiet_hours,
    ).toBe(false);
    expect(context.sentBatches).toHaveLength(1);
    expect(context.sentBatches[0][0].apns?.payload?.alarm).toMatchObject({ action: "schedule" });
    expect(await monthlyUsage()).toEqual({ month: "2026-09", scheduledAlarmCount: 1 });
  });

  it("時間帯を設定していないトークンは夜中でも配送する。同じユーザーの別トークンの設定は効かない", async () => {
    await registerDevice();
    await userRef(context.deps.firestore, context.uid).update({ plan: "pro" });
    const quiet = await issueApiToken("night-quiet");
    const loud = await issueApiToken("always");
    await setQuietHours(quiet.id, OVERNIGHT).expect(200);

    expect(
      (await postFromService(loud.token, { fire_at: toIso8601Seconds(QUIET_FIRE_AT) }).expect(201)).body
        .suppressed_by_quiet_hours,
    ).toBe(false);
    expect(context.sentBatches).toHaveLength(1);
    expect(context.sentBatches[0][0].apns?.payload?.alarm).toMatchObject({ action: "schedule" });
  });

  it("届けていた登録を時間帯の中へ再スケジュールすると、端末へ取り消しを送る", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await setQuietHours(issued.id, OVERNIGHT).expect(200);
    await postFromService(issued.token, { id: ALARM_ID, fire_at: toIso8601Seconds(LOUD_FIRE_AT) }).expect(201);

    expect(
      (await postFromService(issued.token, { id: ALARM_ID, fire_at: toIso8601Seconds(QUIET_FIRE_AT) }).expect(200)).body
        .suppressed_by_quiet_hours,
    ).toBe(true);
    expect(context.sentBatches).toHaveLength(2);
    expect(context.sentBatches[1][0].apns?.payload?.alarm).toEqual({ id: ALARM_ID, action: "cancel", generation: expect.any(String) });
    // 時間帯の中への変更は鳴らさないため消費しない (最初の 1 件だけ)
    expect(await monthlyUsage()).toEqual({ month: "2026-09", scheduledAlarmCount: 1 });
  });

  it("抑止した登録を時間帯の外へ再スケジュールすると、端末へ登録を送る", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await setQuietHours(issued.id, OVERNIGHT).expect(200);
    await postFromService(issued.token, { id: ALARM_ID, fire_at: toIso8601Seconds(QUIET_FIRE_AT) }).expect(201);
    expect(context.sentBatches).toHaveLength(0);

    expect(
      (await postFromService(issued.token, { id: ALARM_ID, fire_at: toIso8601Seconds(LOUD_FIRE_AT) }).expect(200)).body
        .suppressed_by_quiet_hours,
    ).toBe(false);
    expect(context.sentBatches).toHaveLength(1);
    expect(context.sentBatches[0][0].apns?.payload?.alarm).toMatchObject({
      id: ALARM_ID,
      action: "schedule",
      fire_at: toIso8601Seconds(LOUD_FIRE_AT),
    });
    expect(await monthlyUsage()).toEqual({ month: "2026-09", scheduledAlarmCount: 1 });
  });

  it("取り消しの push が届かなかった後の同じ内容の再送で、取り消しを送り直す", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await setQuietHours(issued.id, OVERNIGHT).expect(200);
    await postFromService(issued.token, { id: ALARM_ID, fire_at: toIso8601Seconds(LOUD_FIRE_AT) }).expect(201);
    context.failNextPush();
    expect(
      (await postFromService(issued.token, { id: ALARM_ID, fire_at: toIso8601Seconds(QUIET_FIRE_AT) }).expect(200)).body
        .delivery,
    ).toEqual({ success_count: 0, failure_count: 1 });

    await postFromService(issued.token, { id: ALARM_ID, fire_at: toIso8601Seconds(QUIET_FIRE_AT) }).expect(200);

    expect(context.sentBatches).toHaveLength(3);
    expect(context.sentBatches[2][0].apns?.payload?.alarm).toEqual({ id: ALARM_ID, action: "cancel", generation: expect.any(String) });
  });

  it("取り消しを送る前に止まった登録 (端末へ送ったことのある抑止) の再送でも、取り消しを送る", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await setQuietHours(issued.id, OVERNIGHT).expect(200);
    await postFromService(issued.token, { id: ALARM_ID, fire_at: toIso8601Seconds(LOUD_FIRE_AT) }).expect(201);
    // トランザクションが抑止を書いた後、push の前に関数が止まった状態
    await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .doc(ALARM_ID)
      .update({
        fireAt: Timestamp.fromDate(QUIET_FIRE_AT),
        suppressedByQuietHours: true,
        deliveredToDevices: true,
      });

    await postFromService(issued.token, { id: ALARM_ID, fire_at: toIso8601Seconds(QUIET_FIRE_AT) }).expect(200);

    expect(context.sentBatches).toHaveLength(2);
    expect(context.sentBatches[1][0].apns?.payload?.alarm).toEqual({ id: ALARM_ID, action: "cancel", generation: expect.any(String) });
  });

  it("端末へ送ったことの無い抑止を別の時刻で時間帯の中へ移しても、push しない", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await setQuietHours(issued.id, OVERNIGHT).expect(200);
    await postFromService(issued.token, { id: ALARM_ID, fire_at: toIso8601Seconds(QUIET_FIRE_AT) }).expect(201);
    // 04:00 JST。同じく時間帯の中
    await postFromService(issued.token, { id: ALARM_ID, fire_at: "2026-09-02T19:00:00Z" }).expect(200);
    // 同じ内容の再送も push しない
    await postFromService(issued.token, { id: ALARM_ID, fire_at: "2026-09-02T19:00:00Z" }).expect(200);
    expect(context.sentBatches).toHaveLength(0);
  });

  it("端末へ届けた後に取り消した登録を同じ id で時間帯の中へ登録し直すと、取り消しを送り直す", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await setQuietHours(issued.id, OVERNIGHT).expect(200);
    await postFromService(issued.token, { id: ALARM_ID, fire_at: toIso8601Seconds(LOUD_FIRE_AT) }).expect(201);
    // 取り消しの push が届かなかった (端末に登録が残り得る)
    context.failNextPush();
    await request(externalApi)
      .delete(`/v1/alarms/${ALARM_ID}`)
      .set("authorization", `Bearer ${issued.token}`)
      .expect(200);

    await postFromService(issued.token, { id: ALARM_ID, fire_at: toIso8601Seconds(QUIET_FIRE_AT) }).expect(200);

    expect(context.sentBatches).toHaveLength(3);
    expect(context.sentBatches[2][0].apns?.payload?.alarm).toEqual({ id: ALARM_ID, action: "cancel", generation: expect.any(String) });
  });

  it("端末へ送ったことの無い抑止を取り消した後、同じ id で時間帯の中へ登録し直しても push しない", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await setQuietHours(issued.id, OVERNIGHT).expect(200);
    await postFromService(issued.token, { id: ALARM_ID, fire_at: toIso8601Seconds(QUIET_FIRE_AT) }).expect(201);
    await request(externalApi)
      .delete(`/v1/alarms/${ALARM_ID}`)
      .set("authorization", `Bearer ${issued.token}`)
      .expect(200);
    // DELETE は今までどおり取り消しを送る
    expect(context.sentBatches).toHaveLength(1);

    await postFromService(issued.token, { id: ALARM_ID, fire_at: "2026-09-02T19:00:00Z" }).expect(200);

    expect(context.sentBatches).toHaveLength(1);
  });

  it("配送の間に別の要求が時間帯の中へ移した時は、読み直した状態で取り消しを送り直す", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await setQuietHours(issued.id, OVERNIGHT).expect(200);
    const originalSendPush = context.deps.sendPush;
    // 1 回目の push の間に、同じ id を時間帯の中へ移す要求が先に書き込んだ状態を作る
    context.deps.sendPush = async (messages) => {
      context.deps.sendPush = originalSendPush;
      await userRef(context.deps.firestore, context.uid)
        .collection(collections.alarms)
        .doc(ALARM_ID)
        .update({ fireAt: Timestamp.fromDate(QUIET_FIRE_AT), suppressedByQuietHours: true, deliveredToDevices: true });
      return originalSendPush(messages);
    };

    expect(
      (await postFromService(issued.token, { id: ALARM_ID, fire_at: toIso8601Seconds(LOUD_FIRE_AT) }).expect(201)).body
        .suppressed_by_quiet_hours,
    ).toBe(true);

    expect(context.sentBatches).toHaveLength(2);
    expect(context.sentBatches[0][0].apns?.payload?.alarm).toMatchObject({ action: "schedule" });
    expect(context.sentBatches[1][0].apns?.payload?.alarm).toEqual({ id: ALARM_ID, action: "cancel", generation: expect.any(String) });
  });

  it("登録の書き込みの後に別の要求が端末へ送った記録を書いた時は、読み直した記録で取り消しを送る", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await setQuietHours(issued.id, OVERNIGHT).expect(200);
    const firestore = context.deps.firestore;
    const originalRunTransaction = firestore.runTransaction.bind(firestore);
    // この要求のトランザクション (送ったことの無い抑止として書く) の直後に、別の要求が
    // 時間帯の外へ移して届け、また時間帯の中へ戻した状態 (送ったことのある抑止) を作る
    firestore.runTransaction = async (...args) => {
      const result = await originalRunTransaction(...args);
      firestore.runTransaction = originalRunTransaction;
      await userRef(firestore, context.uid)
        .collection(collections.alarms)
        .doc(ALARM_ID)
        .update({ suppressedByQuietHours: true, deliveredToDevices: true });
      return result;
    };

    await postFromService(issued.token, { id: ALARM_ID, fire_at: toIso8601Seconds(QUIET_FIRE_AT) }).expect(201);

    expect(context.sentBatches).toHaveLength(1);
    expect(context.sentBatches[0][0].apns?.payload?.alarm).toEqual({ id: ALARM_ID, action: "cancel", generation: expect.any(String) });
  });

  it("時間帯を外すと、同じ内容の再送が配送される", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await setQuietHours(issued.id, OVERNIGHT).expect(200);
    const body = { id: ALARM_ID, fire_at: toIso8601Seconds(QUIET_FIRE_AT) };
    await postFromService(issued.token, body).expect(201);
    await setQuietHours(issued.id, null).expect(200);

    expect((await postFromService(issued.token, body).expect(200)).body.suppressed_by_quiet_hours).toBe(false);
    expect(context.sentBatches).toHaveLength(1);
    expect(context.sentBatches[0][0].apns?.payload?.alarm).toMatchObject({ action: "schedule" });
    // 鳴らさなかった登録は数えず、鳴らすように変わった時に 1 件として数える
    expect(await monthlyUsage()).toEqual({ month: "2026-09", scheduledAlarmCount: 1 });
  });

  it("月間の上限に達していても時間帯に入る要求は受け付け (鳴らさないため数えない)、時間帯の外の要求は 403 で断る", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await setQuietHours(issued.id, OVERNIGHT).expect(200);
    await userRef(context.deps.firestore, context.uid).update({
      monthlyUsage: { month: "2026-09", scheduledAlarmCount: 50 },
    });
    await postFromService(issued.token, { fire_at: toIso8601Seconds(QUIET_FIRE_AT) }).expect(201);
    expect(await monthlyUsage()).toEqual({ month: "2026-09", scheduledAlarmCount: 50 });
    expect(
      (await postFromService(issued.token, { fire_at: toIso8601Seconds(LOUD_FIRE_AT) }).expect(403)).body.error.code,
    ).toBe("plan_limit_exceeded");
  });

  it("月間の上限に達した後に、鳴らさなかった登録を時間帯の外へ移すと 403 で断り、端末へは送らない", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await setQuietHours(issued.id, OVERNIGHT).expect(200);
    await postFromService(issued.token, { id: ALARM_ID, fire_at: toIso8601Seconds(QUIET_FIRE_AT) }).expect(201);
    await userRef(context.deps.firestore, context.uid).update({
      monthlyUsage: { month: "2026-09", scheduledAlarmCount: 50 },
    });

    expect(
      (await postFromService(issued.token, { id: ALARM_ID, fire_at: toIso8601Seconds(LOUD_FIRE_AT) }).expect(403)).body.error
        .code,
    ).toBe("plan_limit_exceeded");

    // 端末へ送るのは月の上限のお知らせだけで、アラームの指示は送らない
    expect(context.sentBatches).toHaveLength(1);
    expect(context.sentBatches[0][0].apns?.payload?.alarm).toBeUndefined();
    expect(await monthlyUsage()).toEqual({ month: "2026-09", scheduledAlarmCount: 50 });
    expect(
      (
        await userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(ALARM_ID).get()
      ).get("suppressedByQuietHours"),
    ).toBe(true);
  });

  it("GET /v1/api-tokens と PATCH の応答に時間帯が出て、null で外せる", async () => {
    const issued = await issueApiToken();
    const listed = async () =>
      (
        await request(appApi)
          .get("/v1/api-tokens")
          .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
          .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
          .expect(200)
      ).body.api_tokens[0].quiet_hours;
    expect(await listed()).toBeNull();

    const patched = await setQuietHours(issued.id, OVERNIGHT).expect(200);
    expect(patched.body.id).toBe(issued.id);
    expect(patched.body.quiet_hours).toEqual(OVERNIGHT);
    expect(patched.body).not.toHaveProperty("token");
    expect(patched.body).not.toHaveProperty("hash");
    expect(await listed()).toEqual(OVERNIGHT);

    await setQuietHours(issued.id, null).expect(200);
    expect(await listed()).toBeNull();
  });

  it("PATCH の不正な値は 400、失効済み・存在しないトークンは 404", async () => {
    const issued = await issueApiToken();
    await setQuietHours(issued.id, { ...OVERNIGHT, end_minute: OVERNIGHT.start_minute }).expect(400);
    await setQuietHours(issued.id, { ...OVERNIGHT, start_minute: 24 * 60 }).expect(400);
    await setQuietHours(issued.id, { ...OVERNIGHT, time_zone: "Mars/Olympus" }).expect(400);
    await request(appApi)
      .patch(`/v1/api-tokens/${issued.id}`)
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .send({})
      .expect(400);
    await setQuietHours("missing-token", OVERNIGHT).expect(404);

    await request(appApi)
      .delete(`/v1/api-tokens/${issued.id}`)
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(204);
    await setQuietHours(issued.id, OVERNIGHT).expect(404);
  });

  it("アラーム履歴に時間帯で鳴らさなかったかが出る", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await setQuietHours(issued.id, OVERNIGHT).expect(200);
    const quiet = await postFromService(issued.token, { fire_at: toIso8601Seconds(QUIET_FIRE_AT) }).expect(201);
    const loud = await postFromService(issued.token, { fire_at: toIso8601Seconds(LOUD_FIRE_AT) }).expect(201);

    const history = await request(appApi)
      .get("/v1/alarms")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    const suppressedOf = (id: string) =>
      history.body.alarms.find((alarm: { id: string }) => alarm.id === id).suppressed_by_quiet_hours;
    expect(suppressedOf(quiet.body.id)).toBe(true);
    expect(suppressedOf(loud.body.id)).toBe(false);
    const deliveredOf = (id: string) =>
      history.body.alarms.find((alarm: { id: string }) => alarm.id === id).delivered_to_devices;
    expect(deliveredOf(quiet.body.id)).toBe(false);
    expect(deliveredOf(loud.body.id)).toBe(true);
  });
});

describe("トークンの失効とアラームの取り消し", () => {
  const LATER_FIRE_AT = new Date("2026-09-04T07:00:00Z");

  /** 外部サービス向け API でアラームを登録し、そのアラームの id を返す (201 でなければテストを落とす) */
  async function postAlarm(token: string, fireAt: Date): Promise<string> {
    return (
      await request(externalApi)
        .post("/v1/alarms")
        .set("authorization", `Bearer ${token}`)
        .send({ fire_at: toIso8601Seconds(fireAt), title: "Deploy finished" })
        .expect(201)
    ).body.id;
  }

  /** トークンの鳴る前のアラームの数を返すアプリ向け API を呼ぶ。応答を確かめられるよう supertest の Test を返す */
  function pendingCount(tokenID: string) {
    return request(appApi)
      .get(`/v1/api-tokens/${tokenID}/pending-alarm-count`)
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN);
  }

  /** トークンを失効させる。cancelAlarms が null なら cancel_alarms を付けない。supertest の Test を返す */
  function revoke(tokenID: string, cancelAlarms: boolean | null) {
    return request(appApi)
      .delete(`/v1/api-tokens/${tokenID}${cancelAlarms === null ? "" : `?cancel_alarms=${cancelAlarms}`}`)
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN);
  }

  /** テストのユーザーのアラーム alarmID の保存済みの status */
  async function alarmStatus(alarmID: string): Promise<string> {
    return (await userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(alarmID).get()).get(
      "status",
    );
  }

  /** 連番 index のアラームの id。index の順に並ぶ */
  function numberedAlarmID(index: number): string {
    return `00000000-0000-4000-8000-${`${index}`.padStart(12, "0")}`;
  }

  /** 直接保存するアラームの文書。既定は token-1 が登録し、FIRE_AT に鳴る取り消し前のアラーム。overrides のフィールドで上書きする */
  function alarmDocument(overrides: Record<string, unknown>): Record<string, unknown> {
    return {
      title: null,
      fireAt: Timestamp.fromDate(FIRE_AT),
      status: "scheduled",
      tokenId: "token-1",
      createdAt: Timestamp.fromDate(TEST_NOW),
      updatedAt: Timestamp.fromDate(TEST_NOW),
      expiresAt: Timestamp.fromDate(LATER_FIRE_AT),
      delivery: { sentAt: null, successCount: 0, failureCount: 0, errors: [] },
      deviceReports: {},
      suppressedByQuietHours: false,
      deliveredToDevices: true,
      ...overrides,
    };
  }

  /**
   * 1 回の要求で扱う件数の上限より 1 件多いアラームを、overridesOf が index ごとに返すフィールドで上書きして直接保存する。
   * API で登録すると月の上限に当たるため、登録済みの状態を書く。id は numberedAlarmID
   */
  async function saveAlarmsOverPageSize(overridesOf: (index: number) => Record<string, unknown>): Promise<void> {
    const batch = context.deps.firestore.batch();
    for (let index = 0; index <= PENDING_ALARM_PAGE_SIZE; index += 1) {
      batch.set(
        userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(numberedAlarmID(index)),
        alarmDocument(overridesOf(index)),
      );
    }
    await batch.commit();
  }

  /** pro にして 2 つのトークンを発行する (無料プランはトークンが 1 つまでのため) */
  async function issueTwoTokens() {
    const first = await issueApiToken("first");
    await userRef(context.deps.firestore, context.uid).update({ plan: "pro", proExpiresAt: null });
    return { first, second: await issueApiToken("second") };
  }

  it("鳴る前の取り消し前のアラームだけを数え、取り消し済み・時刻を過ぎたもの・別のトークンのものは数えない", async () => {
    await registerDevice();
    const { first, second } = await issueTwoTokens();
    await postAlarm(first.token, FIRE_AT);
    const canceledID = await postAlarm(first.token, LATER_FIRE_AT);
    await request(externalApi)
      .delete(`/v1/alarms/${canceledID}`)
      .set("authorization", `Bearer ${first.token}`)
      .expect(200);
    await postAlarm(first.token, new Date(TEST_NOW.getTime() + 2 * 60 * 1000));
    await postAlarm(second.token, FIRE_AT);
    // 2 分後のアラームは時刻を過ぎたものとして数えない
    context.setNow(new Date(TEST_NOW.getTime() + 3 * 60 * 1000));

    expect((await pendingCount(first.id).expect(200)).body).toEqual({ pending_alarm_count: 1, scheduled_alarm_count: 1 });
  });

  it("取り消し前のアラームと取り消しの未達がある時は合計と取り消し前だけの数を返し、届かない取り消しが確定すると取り消し前の数だけが減る", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    await postAlarm(issued.token, LATER_FIRE_AT);
    await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .doc(numberedAlarmID(1))
      .set(alarmDocument({ status: "canceled", tokenId: issued.id, cancelPushPendingDeviceIDs: ["device-a"] }));
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 3, scheduled_alarm_count: 2 });

    context.failNextPush();
    await cancelFromService(issued.token, alarmID).expect(200);

    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 3, scheduled_alarm_count: 1 });
  });

  it("別のユーザーのトークンや存在しないトークンの件数は 404", async () => {
    expect((await pendingCount("missing-token").expect(404)).body.error.code).toBe("not_found");
  });

  it("cancel_alarms=true で失効すると、そのトークンの鳴る前のアラームを取り消して push を送り、別のトークンのアラームは残す", async () => {
    await registerDevice();
    const { first, second } = await issueTwoTokens();
    const firstAlarm = await postAlarm(first.token, FIRE_AT);
    const secondAlarm = await postAlarm(first.token, LATER_FIRE_AT);
    const otherAlarm = await postAlarm(second.token, FIRE_AT);
    const sentBeforeRevoke = context.sentBatches.length;

    await revoke(first.id, true).expect(204);

    expect(await alarmStatus(firstAlarm)).toBe("canceled");
    expect(await alarmStatus(secondAlarm)).toBe("canceled");
    expect(await alarmStatus(otherAlarm)).toBe("scheduled");
    const cancelPushes = context.sentBatches
      .slice(sentBeforeRevoke)
      .map((messages) => messages[0].apns?.payload?.alarm as { id: string; action: string });
    expect(cancelPushes.map((alarm) => alarm.action)).toEqual(["cancel", "cancel"]);
    expect(cancelPushes.map((alarm) => alarm.id).sort()).toEqual([firstAlarm, secondAlarm].sort());
    // 失効したトークンでは登録できない
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${first.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(401);
  });

  it("どの端末にも取り消しの push が届かなかったアラームは残りに数え、再送の cancel_alarms=true で取り消しを送り直す", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.failNextPush();

    await revoke(issued.id, true).expect(204);
    expect(await alarmStatus(alarmID)).toBe("canceled");
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 1, scheduled_alarm_count: 0 });

    const sentBeforeRetry = context.sentBatches.length;
    await revoke(issued.id, true).expect(204);
    expect(context.sentBatches.slice(sentBeforeRetry).map((messages) => messages[0].apns?.payload?.alarm)).toMatchObject([
      { id: alarmID, action: "cancel" },
    ]);
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 0, scheduled_alarm_count: 0 });
  });

  /** テストのユーザーの端末のうち、push を送れる端末の id (登録順) */
  async function deliverableDeviceIDs(): Promise<string[]> {
    return (await listDevices(context.deps.firestore, context.uid)).map((device) => device.deviceId);
  }

  it("登録済みの端末がすべて FCM に登録されていないと返されても、1 回の失効で残りが 0 になり、届かない端末は送り先から外す", async () => {
    await registerDevice("device-a", "fcm-token-a");
    await registerDevice("device-b", "fcm-token-b");
    const { first } = await issueTwoTokens();
    const alarmID = await postAlarm(first.token, FIRE_AT);
    context.unregisterFCMToken("fcm-token-a");
    context.unregisterFCMToken("fcm-token-b");

    await revoke(first.id, true).expect(204);

    expect(await alarmStatus(alarmID)).toBe("canceled");
    const stored = await userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(alarmID).get();
    // 端末が登録し直された時に送り直せるよう、未達の記録は残す
    expect(stored.get("cancelPushPendingDeviceIDs")).toEqual(["device-a", "device-b"]);
    expect(stored.get("delivery")).toMatchObject({ successCount: 0, failureCount: 2 });
    expect((await pendingCount(first.id).expect(200)).body).toEqual({ pending_alarm_count: 0, scheduled_alarm_count: 0 });
    expect(await deliverableDeviceIDs()).toEqual([]);
  });

  /** sentBatches の from 番目以降に送った push の、送り先の FCM トークンと指示 */
  function sentSince(from: number): unknown[] {
    return context.sentBatches
      .slice(from)
      .flat()
      .map((message) => [(message as TokenMessage).token, message.apns?.payload?.alarm]);
  }

  it("失効の後に、届かなかった端末が新しいトークンで登録し直したら、その登録で新しいトークンへ取り消しを送る", async () => {
    await registerDevice("device-a", "fcm-token-old");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.unregisterFCMToken("fcm-token-old");
    await revoke(issued.id, true).expect(204);
    // 送れる端末が無い間の送り直しで、未達の記録を消さない
    await revoke(issued.id, true).expect(204);
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 0, scheduled_alarm_count: 0 });
    const sentBefore = context.sentBatches.length;

    await registerDevice("device-a", "fcm-token-new");

    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-new", { id: alarmID, action: "cancel" }]]);
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 0, scheduled_alarm_count: 0 });
    // 届いた後の登録では送らない
    await registerDevice("device-a", "fcm-token-new");
    expect(context.sentBatches).toHaveLength(sentBefore + 1);
  });

  it("登録し直した時の取り消しの送り直しが失敗しても、登録は成功して残りに数え、失効の送り直しで取り消しを送る", async () => {
    await registerDevice("device-a", "fcm-token-old");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.unregisterFCMToken("fcm-token-old");
    await revoke(issued.id, true).expect(204);
    context.failNextPush();
    await registerDevice("device-a", "fcm-token-new");
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 1, scheduled_alarm_count: 0 });
    const sentBefore = context.sentBatches.length;

    await revoke(issued.id, true).expect(204);

    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-new", { id: alarmID, action: "cancel" }]]);
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 0, scheduled_alarm_count: 0 });
  });

  it("登録し直した時の取り消しの送り直しが例外になっても、登録は成功する", async () => {
    await registerDevice("device-a", "fcm-token-old");
    const issued = await issueApiToken();
    await postAlarm(issued.token, FIRE_AT);
    await clearFCMTokens(context.uid, ["fcm-token-old"]);
    await revoke(issued.id, true).expect(204);
    // 登録のトランザクションの後に送り直しが呼ぶ、cancelAlarm の中の文書の読み取りを失敗させる
    const documentReadSpy = vi.spyOn(DocumentReference.prototype, "get").mockRejectedValue(new Error("read failed"));
    try {
      await registerDevice("device-a", "fcm-token-new");
    } finally {
      documentReadSpy.mockRestore();
    }

    expect(await deliverableDeviceIDs()).toEqual(["device-a"]);
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 1, scheduled_alarm_count: 0 });
  });

  it("取り消しの後に初めて登録した端末には、次の起動の登録でも届かなかった取り消しを送らず、アラームが残っている端末が登録し直したら送る", async () => {
    await registerDevice("device-a", "fcm-token-old");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    await clearFCMTokens(context.uid, ["fcm-token-old"]);
    await revoke(issued.id, true).expect(204);
    const sentBefore = context.sentBatches.length;

    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    await registerDevice("device-b", "fcm-token-b");
    await registerDevice("device-b", "fcm-token-b");
    expect(sentSince(sentBefore)).toEqual([]);

    await registerDevice("device-a", "fcm-token-new");
    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-new", { id: alarmID, action: "cancel" }]]);
  });

  it("取り消しの後に初めて登録した端末しか送れない間は、残りに数えず、失効や取り消しの再送でも送らず、アラームが残っている端末が登録し直したら送る", async () => {
    await registerDevice("device-a", "fcm-token-old");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.unregisterFCMToken("fcm-token-old");
    await cancelFromService(issued.token, alarmID).expect(200);
    const sentBefore = context.sentBatches.length;
    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    await registerDevice("device-b", "fcm-token-b");

    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 0, scheduled_alarm_count: 0 });
    await cancelFromService(issued.token, alarmID).expect(200);
    await revoke(issued.id, true).expect(204);
    expect(sentSince(sentBefore)).toEqual([]);

    await registerDevice("device-a", "fcm-token-new");
    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-new", { id: alarmID, action: "cancel" }]]);
  });

  it("送り直せる端末が無い未達が PENDING_ALARM_PAGE_SIZE 件あっても、その後に鳴る、送り直せる未達を 1 回の失効で送る", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, LATER_FIRE_AT);
    const alarms = userRef(context.deps.firestore, context.uid).collection(collections.alarms);
    context.failNextPush();
    await revoke(issued.id, true).expect(204);
    const pending = (await alarms.doc(alarmID).get()).data();
    const batch = context.deps.firestore.batch();
    for (let index = 0; index < PENDING_ALARM_PAGE_SIZE; index += 1) {
      batch.set(alarms.doc(numberedAlarmID(index)), {
        ...pending,
        fireAt: Timestamp.fromDate(FIRE_AT),
        // 登録されていない端末にだけ届いていない取り消し
        cancelPushPendingDeviceIDs: ["device-gone"],
      });
    }
    await batch.commit();
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 1, scheduled_alarm_count: 0 });
    const sentBefore = context.sentBatches.length;

    await revoke(issued.id, true).expect(204);

    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-a", { id: alarmID, action: "cancel" }]]);
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 0, scheduled_alarm_count: 0 });
  });

  it("登録し直した時に送り直す取り消しは、鳴る時刻の早い順に PENDING_ALARM_PAGE_SIZE 件までで、残りは次の登録で送る", async () => {
    await registerDevice();
    const alarms = userRef(context.deps.firestore, context.uid).collection(collections.alarms);
    // id の順と鳴る時刻の順を逆にし、id が最も小さいアラームを最後に鳴らす
    await saveAlarmsOverPageSize((index) => ({
      fireAt: Timestamp.fromDate(new Date(FIRE_AT.getTime() + (PENDING_ALARM_PAGE_SIZE - index) * 60 * 1000)),
      status: "canceled",
      cancelPushPendingDeviceIDs: ["device-1"],
    }));
    /** 取り消しの未達が残っているアラームの id (id の昇順) */
    const pendingIDs = async () =>
      (await alarms.where("cancelPushPendingDeviceIDs", "array-contains", "device-1").get()).docs.map((doc) => doc.id);

    await registerDevice();
    expect(await pendingIDs()).toEqual([numberedAlarmID(0)]);

    await registerDevice();
    expect(await pendingIDs()).toEqual([]);
  });

  it("鳴る時刻を過ぎたアラームの取り消しは、端末が登録し直しても送らない", async () => {
    await registerDevice("device-a", "fcm-token-old");
    const issued = await issueApiToken();
    await postAlarm(issued.token, FIRE_AT);
    await clearFCMTokens(context.uid, ["fcm-token-old"]);
    await revoke(issued.id, true).expect(204);
    const sentBefore = context.sentBatches.length;
    context.setNow(FIRE_AT);

    await registerDevice("device-a", "fcm-token-new");

    expect(sentSince(sentBefore)).toEqual([]);
  });

  /** 次に始まるトランザクションの直前に operation を割り込ませる。割り込みをやめて元へ戻す関数を返す */
  function interruptNextTransaction(operation: () => Promise<unknown>): () => void {
    const firestore = context.deps.firestore;
    const originalRunTransaction = firestore.runTransaction.bind(firestore);
    const restore = () => {
      firestore.runTransaction = originalRunTransaction;
    };
    firestore.runTransaction = async (...args) => {
      restore();
      await operation();
      return originalRunTransaction(...args);
    };
    return restore;
  }

  /** 次に始まるトランザクションの直前に operation を割り込ませて、run を実行する */
  async function withInterruptionBeforeTransaction<T>(operation: () => Promise<unknown>, run: () => Promise<T>): Promise<T> {
    const restore = interruptNextTransaction(operation);
    try {
      return await run();
    } finally {
      restore();
    }
  }

  it("取り消しを送り直す直前に同じ id で登録し直されたアラームは、取り消さない", async () => {
    await registerDevice("device-a", "fcm-token-old");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    await clearFCMTokens(context.uid, ["fcm-token-old"]);
    await cancelFromService(issued.token, alarmID).expect(200);

    // 端末登録の API は送り直しまで行うため、送り直す前の状態を直接書く
    await userRef(context.deps.firestore, context.uid)
      .collection(collections.devices)
      .doc("device-a")
      .update({ fcmToken: "fcm-token-new" });

    await withInterruptionBeforeTransaction(
      () =>
        request(externalApi)
          .post("/v1/alarms")
          .set("authorization", `Bearer ${issued.token}`)
          .send({ id: alarmID, fire_at: toIso8601Seconds(FIRE_AT) })
          .expect(200),
      () => resendPendingCancels(context.deps, context.uid),
    );

    expect(await alarmStatus(alarmID)).toBe("scheduled");
  });

  it("数え始めた後に端末が登録し直されて取り消しが未達になっても、0 件と数えない (端末と件数を同じ時点で読む)", async () => {
    await registerDevice("device-a", "fcm-token-old");
    const issued = await issueApiToken();
    await postAlarm(issued.token, FIRE_AT);
    await clearFCMTokens(context.uid, ["fcm-token-old"]);

    expect(
      await withInterruptionBeforeTransaction(
        async () => {
          await registerDevice("device-a", "fcm-token-new");
          context.failNextPush();
          await revoke(issued.id, true).expect(204);
        },
        () => countPendingAlarms(context.deps, context.uid, issued.id),
      ),
    ).toEqual({ pending_alarm_count: 1, scheduled_alarm_count: 0 });
  });

  it("使える端末のアプリで取り消した時に、もう 1 台が FCM に登録されていないと返されても、残りに数えない", async () => {
    await registerDevice("device-a", "fcm-token-a");
    await registerDevice("device-b", "fcm-token-b");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.unregisterFCMToken("fcm-token-a");

    await cancelFromApp(alarmID, { device_id: "device-b" }).expect(200);

    expect(await deliverableDeviceIDs()).toEqual(["device-b"]);
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 0, scheduled_alarm_count: 0 });
  });

  it("端末のアプリで取り消した時に、送っている間に登録し直したもう 1 台へ新しいトークンでも届いていなければ、残りに数える", async () => {
    await registerDevice("device-a", "fcm-token-old");
    await registerDevice("device-b", "fcm-token-b");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.unregisterFCMToken("fcm-token-old");
    const sendPush = context.deps.sendPush;
    context.deps.sendPush = async (messages) => {
      context.deps.sendPush = sendPush;
      // 登録し直した時の取り消しの送り直しは、一時的な失敗で届かない
      context.failNextPush();
      await registerDevice("device-a", "fcm-token-new");
      return sendPush(messages);
    };

    await cancelFromApp(alarmID, { device_id: "device-b" }).expect(200);

    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 1, scheduled_alarm_count: 0 });
  });

  it("届いた取り消しをもう一度取り消した時に送れる端末が無くても、端末が登録し直した後に残りに数えない", async () => {
    await registerDevice("device-a", "fcm-token-old");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    await cancelFromService(issued.token, alarmID).expect(200);
    context.unregisterFCMToken("fcm-token-old");
    // 1 回目は送った端末が登録されていないと返り、2 回目は送れる端末が無い
    await cancelFromService(issued.token, alarmID).expect(200);
    await cancelFromService(issued.token, alarmID).expect(200);
    const sentBefore = context.sentBatches.length;

    await registerDevice("device-a", "fcm-token-new");

    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 0, scheduled_alarm_count: 0 });
    expect(sentSince(sentBefore)).toEqual([]);
  });

  it("送り先から外れた端末のアプリで取り消したら、その端末が登録し直した後に残りに数えない", async () => {
    await registerDevice("device-a", "fcm-token-old");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    await clearFCMTokens(context.uid, ["fcm-token-old"]);
    await cancelFromApp(alarmID, { device_id: "device-a" }).expect(200);

    await registerDevice("device-a", "fcm-token-new");

    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 0, scheduled_alarm_count: 0 });
  });

  it("鳴る前のアラームが複数あり、届かない端末しか無くても、1 回の失効で残りが 0 になる (並列の取り消しが同じ端末を同時に送り先から外しても、端末が残らない)", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmIDs = [
      await postAlarm(issued.token, FIRE_AT),
      await postAlarm(issued.token, FIRE_AT),
      await postAlarm(issued.token, FIRE_AT),
    ];
    context.unregisterFCMToken("fcm-token-a");

    await revoke(issued.id, true).expect(204);

    expect(await Promise.all(alarmIDs.map(alarmStatus))).toEqual(["canceled", "canceled", "canceled"]);
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 0, scheduled_alarm_count: 0 });
    expect(await deliverableDeviceIDs()).toEqual([]);
  });

  it("登録されていない端末のほかに一時的な失敗で届かなかった端末が残る時は、残りに数え、その端末は送り先に残す", async () => {
    await registerDevice("device-a", "fcm-token-a");
    await registerDevice("device-b", "fcm-token-b");
    const { first } = await issueTwoTokens();
    const alarmID = await postAlarm(first.token, FIRE_AT);
    context.unregisterFCMToken("fcm-token-a");
    context.failNextPushForToken("fcm-token-b");

    await revoke(first.id, true).expect(204);

    expect(await alarmStatus(alarmID)).toBe("canceled");
    expect((await pendingCount(first.id).expect(200)).body).toEqual({ pending_alarm_count: 1, scheduled_alarm_count: 0 });
    expect(await deliverableDeviceIDs()).toEqual(["device-b"]);
  });

  it("取り消しの push を送っている間に同じ端末が新しいトークンで登録し直したら、その登録で新しいトークンへ取り消しを送り、古いトークンが登録されていないと返されても残りに数えない", async () => {
    await registerDevice("device-a", "fcm-token-old");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.unregisterFCMToken("fcm-token-old");
    const originalSendPush = context.deps.sendPush;
    const sendSpy = vi.spyOn(context.deps, "sendPush").mockImplementationOnce(async (messages) => {
      await registerDevice("device-a", "fcm-token-new");
      return originalSendPush(messages);
    });
    try {
      await revoke(issued.id, true).expect(204);
    } finally {
      sendSpy.mockRestore();
    }

    expect(await alarmStatus(alarmID)).toBe("canceled");
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 0, scheduled_alarm_count: 0 });
    expect(sentSince(context.sentBatches.length - 2)[0]).toMatchObject(["fcm-token-new", { id: alarmID, action: "cancel" }]);
    expect(await deliverableDeviceIDs()).toEqual(["device-a"]);
  });

  /** operation の中で最初に送った push の直後の文書の読み取り (届かない端末を送り先から外す前の読み取り) だけを失敗させる */
  async function withDeviceReadFailureAfterPush(operation: () => Promise<void>): Promise<void> {
    const originalSendPush = context.deps.sendPush;
    const deviceReadSpy = vi.spyOn(DocumentReference.prototype, "get");
    const sendSpy = vi
      .spyOn(context.deps, "sendPush")
      .mockImplementationOnce((messages) =>
        originalSendPush(messages).finally(() => deviceReadSpy.mockRejectedValueOnce(new Error("read failed"))),
      );
    try {
      await operation();
    } finally {
      sendSpy.mockRestore();
      deviceReadSpy.mockRestore();
    }
  }

  it("届かない端末を送り先から外すのに失敗しても登録は配送の結果とともに 201 で返り、端末は次の配送で外れる", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    context.unregisterFCMToken("fcm-token-a");
    await withDeviceReadFailureAfterPush(async () => {
      expect(
        (
          await request(externalApi)
            .post("/v1/alarms")
            .set("authorization", `Bearer ${issued.token}`)
            .send({ fire_at: toIso8601Seconds(FIRE_AT) })
            .expect(201)
        ).body.delivery,
      ).toEqual({ success_count: 0, failure_count: 1 });
    });
    expect(await deliverableDeviceIDs()).toEqual(["device-a"]);

    await postAlarm(issued.token, FIRE_AT);

    expect(await deliverableDeviceIDs()).toEqual([]);
  });

  it("取り消しの push の後に端末を送り先から外すのに失敗したら、取り消しの未達として残りに数える", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    await postAlarm(issued.token, FIRE_AT);
    context.unregisterFCMToken("fcm-token-a");
    await withDeviceReadFailureAfterPush(async () => {
      await revoke(issued.id, true).expect(204);
    });

    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 1, scheduled_alarm_count: 0 });
    expect(await deliverableDeviceIDs()).toEqual(["device-a"]);
  });

  it("一時的な失敗 (登録されていないと返されない失敗) では端末を送り先から外さない", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await postAlarm(issued.token, FIRE_AT);
    context.failNextPush();

    await revoke(issued.id, true).expect(204);

    expect(await deliverableDeviceIDs()).toEqual(["device-1"]);
  });

  it("数えている間に取り消しが確定しても、取り消しが届くまでのアラームを 0 件と数えない (2 つの問い合わせを同じ時点で読む)", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    // 取り消しの未達の問い合わせを読んだ後、取り消し前の問い合わせを読む前に、取り消しが確定した状態を作る
    // (問い合わせを別々に読むと、どちらにも出ない時点の組み合わせになる)。割り込ませるのは
    // トランザクションの読み取り (Transaction.get) のうち、端末の問い合わせを除く 2 つ
    // firebase-admin/firestore の ESM の入口は Transaction のクラスを値として出さないため、実体から取る
    const transactionPrototype: { get(target: unknown): Promise<unknown> } = await context.deps.firestore.runTransaction(
      async (transaction) => Object.getPrototypeOf(transaction),
      { readOnly: true },
    );
    const originalTransactionGet = transactionPrototype.get;
    const devicesQuery = userRef(context.deps.firestore, context.uid)
      .collection(collections.devices)
      .orderBy("createdAt", "asc")
      .limit(MAX_DEVICES_PER_USER);
    let countReads = 0;
    let cancelCommitted!: () => void;
    const afterCancel = new Promise<void>((resolve) => {
      cancelCommitted = resolve;
    });
    /**
     * 件数の読み取り read を、呼ばれた順で割り込ませて実行し、その結果を返す。1 回目は取り消しが確定するまで待ってから読み、
     * 2 回目は読んだ後にアラームの取り消し (status=canceled と端末の未達) を書き込んでから 1 回目を進める
     */
    async function interleave(read: () => Promise<unknown>): Promise<unknown> {
      countReads += 1;
      if (countReads === 1) {
        await afterCancel;
        return read();
      }
      const result = await read();
      await userRef(context.deps.firestore, context.uid)
        .collection(collections.alarms)
        .doc(alarmID)
        .update({
          status: "canceled",
          cancelPushPendingDeviceIDs: ["device-1"],
          updatedAt: Timestamp.fromDate(TEST_NOW),
        });
      cancelCommitted();
      return result;
    }
    const transactionGetSpy = vi.spyOn(transactionPrototype, "get").mockImplementation(function (
      this: unknown,
      target: unknown,
    ) {
      const read = () => originalTransactionGet.call(this, target);
      return devicesQuery.isEqual(target as Query) ? read() : interleave(read);
    });
    try {
      expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 1, scheduled_alarm_count: 1 });
    } finally {
      transactionGetSpy.mockRestore();
    }
    // 割り込みが 2 つの件数の読み取りの間に入った (取り消しを確定させた) ことを確かめる
    expect(countReads).toBe(2);
    expect(await alarmStatus(alarmID)).toBe("canceled");
  });

  it("一部の端末にだけ取り消しが届かなかった時は残りに数え、失効の送り直しで届かなかった端末にだけ送る", async () => {
    await registerDevice("device-a", "fcm-token-a");
    await registerDevice("device-b", "fcm-token-b");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.failNextPushForToken("fcm-token-b");

    await revoke(issued.id, true).expect(204);
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 1, scheduled_alarm_count: 0 });
    const sentBefore = context.sentBatches.length;
    await revoke(issued.id, true).expect(204);

    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-b", { id: alarmID, action: "cancel" }]]);
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 0, scheduled_alarm_count: 0 });
  });

  it("2 台に届かなかった取り消しは、1 台ずつ登録し直すたびに、登録し直した端末にだけ送る", async () => {
    await registerDevice("device-a", "fcm-token-a");
    await registerDevice("device-b", "fcm-token-b");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    await clearFCMTokens(context.uid, ["fcm-token-a", "fcm-token-b"]);
    await revoke(issued.id, true).expect(204);
    const sentBefore = context.sentBatches.length;

    await registerDevice("device-a", "fcm-token-a-new");
    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-a-new", { id: alarmID, action: "cancel" }]]);

    await registerDevice("device-b", "fcm-token-b-new");
    expect(sentSince(sentBefore + 1)).toMatchObject([["fcm-token-b-new", { id: alarmID, action: "cancel" }]]);
  });

  it("取り消しが届かなかった端末を削除して同じ device_id で登録し直したら、その登録で取り消しを送る", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.failNextPush();
    await revoke(issued.id, true).expect(204);
    await request(appApi)
      .delete("/v1/devices/device-a")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(204);
    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    const sentBefore = context.sentBatches.length;

    await registerDevice("device-a", "fcm-token-a");

    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-a", { id: alarmID, action: "cancel" }]]);
  });

  it("取り消しが届かなかった端末の文書が端末数の上限で消されても、同じ device_id で登録し直したら取り消しを送る", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    // 送れない端末にしておき、ほかの端末の登録で device-a へ送り直されないようにする
    context.unregisterFCMToken("fcm-token-a");
    await revoke(issued.id, true).expect(204);
    for (let index = 1; index <= MAX_DEVICES_PER_USER; index += 1) {
      context.setNow(new Date(TEST_NOW.getTime() + index * 1000));
      await registerDevice(`device-${index}`, `fcm-token-${index}`);
    }
    expect(
      (await userRef(context.deps.firestore, context.uid).collection(collections.devices).doc("device-a").get()).exists,
    ).toBe(false);
    // device-a が登録し直せるよう、場所を譲る端末を作る
    await clearFCMTokens(context.uid, ["fcm-token-1"]);
    const sentBefore = context.sentBatches.length;

    await registerDevice("device-a", "fcm-token-a-new");

    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-a-new", { id: alarmID, action: "cancel" }]]);
  });

  it("全端末に届いた取り消しをもう一度送る時は、取り消しの後に初めて登録した端末へは送らない", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    await cancelFromService(issued.token, alarmID).expect(200);
    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    await registerDevice("device-b", "fcm-token-b");
    const sentBefore = context.sentBatches.length;

    await cancelFromService(issued.token, alarmID).expect(200);

    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-a", { id: alarmID, action: "cancel" }]]);
  });

  it("送れない端末にだけ届いていない取り消しをもう一度送る時は、送れる端末へ送る", async () => {
    await registerDevice("device-a", "fcm-token-a");
    await registerDevice("device-b", "fcm-token-b");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.unregisterFCMToken("fcm-token-b");
    await cancelFromService(issued.token, alarmID).expect(200);
    const sentBefore = context.sentBatches.length;

    await cancelFromService(issued.token, alarmID).expect(200);

    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-a", { id: alarmID, action: "cancel" }]]);
  });

  it("端末の記録を持たない古い取り消し済みのアラームをもう一度取り消す時は、登録済みの全端末へ送る", async () => {
    await registerDevice("device-a", "fcm-token-a");
    await registerDevice("device-b", "fcm-token-b");
    const issued = await issueApiToken();
    await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .doc(numberedAlarmID(1))
      .set(alarmDocument({ status: "canceled", tokenId: issued.id }));

    await cancelFromService(issued.token, numberedAlarmID(1)).expect(200);

    expect(sentSince(context.sentBatches.length - 1)).toMatchObject([
      ["fcm-token-a", { id: numberedAlarmID(1), action: "cancel" }],
      ["fcm-token-b", { id: numberedAlarmID(1), action: "cancel" }],
    ]);
  });

  it("取り消したアラームを同じ id で登録し直したら、前の取り消しの端末の記録を空にする", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    const alarmRef = userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(alarmID);
    await cancelFromService(issued.token, alarmID).expect(200);
    expect((await alarmRef.get()).get("cancelTargetDeviceIDs")).toEqual(["device-a"]);

    await postFromService(issued.token, { id: alarmID, fire_at: toIso8601Seconds(LATER_FIRE_AT) }).expect(200);

    expect((await alarmRef.get()).get("cancelTargetDeviceIDs")).toEqual([]);
  });

  it("端末の登録による送り直しは、問い合わせの後に並行した送り直しが先に届けていたら、もう送らない", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    await cancelFromService(issued.token, alarmID).expect(200);
    const sentBefore = context.sentBatches.length;

    // 並行した送り直しが届けた後の状態 (未達の端末が無い) で、送り直しだけを求める
    expect(await cancelAlarm(context.deps, context.uid, alarmID, null, null, true)).toBeNull();

    expect(sentSince(sentBefore)).toEqual([]);
  });

  it("取り消しが届かなかった端末のアプリで取り消したら、その端末を未達から外し、取り消しを送らない", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.failNextPush();
    await cancelFromService(issued.token, alarmID).expect(200);
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 1, scheduled_alarm_count: 0 });
    const sentBefore = context.sentBatches.length;

    await cancelFromApp(alarmID, { device_id: "device-a" }).expect(200);

    expect(sentSince(sentBefore)).toEqual([]);
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 0, scheduled_alarm_count: 0 });
  });

  it("別のトークンで登録したアラームの取り消しの未達は、残りに数えない", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const { first, second } = await issueTwoTokens();
    await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .doc(numberedAlarmID(1))
      .set(alarmDocument({ status: "canceled", tokenId: second.id, cancelPushPendingDeviceIDs: ["device-a"] }));

    expect((await pendingCount(first.id).expect(200)).body).toEqual({ pending_alarm_count: 0, scheduled_alarm_count: 0 });
    expect((await pendingCount(second.id).expect(200)).body).toEqual({ pending_alarm_count: 1, scheduled_alarm_count: 0 });
  });

  it("取り消しを確定する直前に新しい端末が登録され、同じ id で登録し直されたアラームも、その端末へ取り消しを送る", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);

    await withInterruptionBeforeTransaction(
      async () => {
        context.setNow(new Date(TEST_NOW.getTime() + 1000));
        await registerDevice("device-b", "fcm-token-b");
        await postFromService(issued.token, { id: alarmID, fire_at: toIso8601Seconds(LATER_FIRE_AT) }).expect(200);
      },
      () => cancelAlarm(context.deps, context.uid, alarmID),
    );

    expect(await alarmStatus(alarmID)).toBe("canceled");
    expect(sentSince(context.sentBatches.length - 1)).toMatchObject([
      ["fcm-token-a", { id: alarmID, action: "cancel" }],
      ["fcm-token-b", { id: alarmID, action: "cancel" }],
    ]);
  });

  it("取り消しが届かなかった後に同じ id で登録し直したアラームは、送り直しの対象から外れる", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.failNextPush();
    await cancelFromService(issued.token, alarmID).expect(200);
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ id: alarmID, fire_at: toIso8601Seconds(LATER_FIRE_AT) })
      .expect(200);

    expect(
      (await userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(alarmID).get()).get(
        "cancelPushPendingDeviceIDs",
      ),
    ).toEqual([]);
    // 登録し直したアラームは取り消し前のものとして 1 件だけ数える (送り直しの対象と二重に数えない)
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 1, scheduled_alarm_count: 1 });
  });

  it("取り消しの push を送っている間に登録し直されたら、古い取り消しの配送結果で新しい世代の記録を上書きしない", async () => {
    await registerDevice();
    const alarmID = await postAlarm((await issueApiToken()).token, FIRE_AT);
    const alarmRef = userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(alarmID);
    let interleaved = false;

    await cancelAlarm(
      {
        ...context.deps,
        // 取り消しの push を送る間に、同じ id の登録し直しとその取り消し (どの端末にも届かなかった) が済んだ状態を作る
        sendPush: async (messages) => {
          if (!interleaved) {
            interleaved = true;
            await alarmRef.update({
              status: "canceled",
              generation: Timestamp.fromDate(new Date(TEST_NOW.getTime() + 60 * 1000)),
              cancelPushPendingDeviceIDs: ["device-1"],
            });
          } else {
            // 新しい世代の取り消しの送り直しも届かなかった形にする
            context.failNextPush();
          }
          return context.deps.sendPush(messages);
        },
      },
      context.uid,
      alarmID,
    );

    expect((await alarmRef.get()).get("cancelPushPendingDeviceIDs")).toEqual(["device-1"]);
  });

  it("取り消しを確定した時点で登録済みの端末を未達として持ち、取り消しが届いたら外す (送る前に処理が止まっても送り直しの対象に残す)", async () => {
    await registerDevice();
    const alarmID = await postAlarm((await issueApiToken()).token, FIRE_AT);
    const alarmRef = userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(alarmID);
    let pendingDeviceIDsWhileSending: unknown;

    await cancelAlarm(
      {
        ...context.deps,
        sendPush: async (messages) => {
          pendingDeviceIDsWhileSending = (await alarmRef.get()).get("cancelPushPendingDeviceIDs");
          return context.deps.sendPush(messages);
        },
      },
      context.uid,
      alarmID,
    );

    expect(pendingDeviceIDsWhileSending).toEqual(["device-1"]);
    expect((await alarmRef.get()).get("cancelPushPendingDeviceIDs")).toEqual([]);
  });

  it("トークンの失効からの取り消しは、別のトークンが同じ id で登録し直したアラームを取り消さない", async () => {
    await registerDevice();
    const { first, second } = await issueTwoTokens();
    const alarmID = await postAlarm(first.token, FIRE_AT);
    // first の取り消しの対象を読んだ後に、second が同じ id で登録し直した時の確定を再現する
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${second.token}`)
      .send({ id: alarmID, fire_at: toIso8601Seconds(LATER_FIRE_AT) })
      .expect(200);
    const sentBeforeCancel = context.sentBatches.length;

    expect(await cancelAlarm(context.deps, context.uid, alarmID, null, first.id)).toBeNull();
    expect(await alarmStatus(alarmID)).toBe("scheduled");
    expect(context.sentBatches.length).toBe(sentBeforeCancel);
    // 登録しているトークンと一致すれば取り消す
    expect((await cancelAlarm(context.deps, context.uid, alarmID, null, second.id))?.state.status).toBe("canceled");
  });

  /** OVERNIGHT を鳴らさない時間帯にしたトークンを発行する */
  async function issueQuietToken() {
    const issued = await issueApiToken();
    await request(appApi)
      .patch(`/v1/api-tokens/${issued.id}`)
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .send({ quiet_hours: OVERNIGHT })
      .expect(200);
    return issued;
  }

  /** 登録済みのアラーム alarmID を、題を変えずに fireAt へ登録し直す (200 でなければテストを落とす) */
  async function reschedule(token: string, alarmID: string, fireAt: Date): Promise<void> {
    await postFromService(token, { id: alarmID, fire_at: toIso8601Seconds(fireAt), title: "Deploy finished" }).expect(200);
  }

  /** テストのユーザーのアラーム alarmID の、取り消しが未達の端末の id */
  async function pendingDeviceIDs(alarmID: string): Promise<string[]> {
    return (await userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(alarmID).get()).get(
      "cancelPushPendingDeviceIDs",
    );
  }

  /**
   * 無料プランで device-a に登録が届いた後に device-b を登録し、fireAt へ登録し直した時の device-a への取り消しだけが届かなかった状態を作る。
   * アラームの id を返す
   */
  async function rescheduleWithUndeliveredCancel(token: string, fireAt: Date): Promise<string> {
    await registerDevice("device-a", "fcm-token-a");
    const alarmID = await postAlarm(token, FIRE_AT);
    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    await registerDevice("device-b", "fcm-token-b");
    context.failNextPushForToken("fcm-token-a");
    await reschedule(token, alarmID, fireAt);
    return alarmID;
  }

  it("鳴らさない時間帯へ登録し直した時の取り消しが届かなかった端末が登録し直したら、取り消しを送り、届いた後は送らない", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueQuietToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.failNextPush();
    await reschedule(issued.token, alarmID, QUIET_FIRE_AT);
    const sentBefore = context.sentBatches.length;

    // 1 回目の送り直しも届かなければ、次の登録でまた送る
    context.failNextPush();
    await registerDevice("device-a", "fcm-token-a");
    await registerDevice("device-a", "fcm-token-a");
    await registerDevice("device-a", "fcm-token-a");

    expect(sentSince(sentBefore)).toEqual([
      ["fcm-token-a", { id: alarmID, action: "cancel", title: "Deploy finished", generation: expect.any(String) }],
      ["fcm-token-a", { id: alarmID, action: "cancel", title: "Deploy finished", generation: expect.any(String) }],
    ]);
    expect(await alarmStatus(alarmID)).toBe("scheduled");
  });

  it("取り消しが届かなかったアラームを鳴らさない時間帯へ登録し直し、その取り消しも届かなければ、端末の登録し直しで送る", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueQuietToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.failNextPush();
    await cancelFromService(issued.token, alarmID).expect(200);
    context.failNextPush();
    await reschedule(issued.token, alarmID, QUIET_FIRE_AT);
    const sentBefore = context.sentBatches.length;

    await registerDevice("device-a", "fcm-token-a");

    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-a", { id: alarmID, action: "cancel" }]]);
  });

  it("鳴らさない時間帯へ登録し直した時に push を送れなかった端末も、登録し直したら取り消しを送る", async () => {
    await registerDevice("device-a", "fcm-token-old");
    const issued = await issueQuietToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    await registerDevice("device-b", "fcm-token-b");
    await clearFCMTokens(context.uid, ["fcm-token-old"]);
    await reschedule(issued.token, alarmID, QUIET_FIRE_AT);
    expect(await pendingDeviceIDs(alarmID)).toEqual(["device-a"]);
    const sentBefore = context.sentBatches.length;

    await registerDevice("device-a", "fcm-token-new");

    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-new", { id: alarmID, action: "cancel" }]]);
  });

  it("前の登録より早い時刻へ登録し直した時の取り消しは、新しい時刻を過ぎても、前の登録が鳴る時刻までは送り直す", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueQuietToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.failNextPush();
    await reschedule(issued.token, alarmID, QUIET_FIRE_AT);
    // もう一度時間帯の中で動かしても、端末に残っている最初の登録の時刻を忘れない
    context.failNextPush();
    await reschedule(issued.token, alarmID, new Date(QUIET_FIRE_AT.getTime() + 60 * 60 * 1000));
    const sentBefore = context.sentBatches.length;

    context.setNow(new Date(FIRE_AT.getTime() - 1000));
    context.failNextPush();
    await registerDevice("device-a", "fcm-token-a");
    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-a", { id: alarmID, action: "cancel" }]]);

    context.setNow(FIRE_AT);
    await registerDevice("device-a", "fcm-token-a");
    expect(context.sentBatches).toHaveLength(sentBefore + 1);
  });

  it("端末へ送ったことの無い抑止を取り消して時間帯の中へ登録し直したアラームは、取り消しの未達を持たない", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueQuietToken();
    const alarmID = await postAlarm(issued.token, QUIET_FIRE_AT);
    context.failNextPush();
    await cancelFromService(issued.token, alarmID).expect(200);
    expect(await pendingDeviceIDs(alarmID)).toEqual(["device-a"]);

    await reschedule(issued.token, alarmID, QUIET_FIRE_AT);

    expect(await pendingDeviceIDs(alarmID)).toEqual([]);
  });

  it("無料プランの登録し直しで配送先から外れた端末への取り消しが届かなければ、端末の登録し直しでその端末にだけ取り消しを送る", async () => {
    const alarmID = await rescheduleWithUndeliveredCancel((await issueApiToken()).token, LATER_FIRE_AT);
    expect(await pendingDeviceIDs(alarmID)).toEqual(["device-a"]);
    const alarmRef = userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(alarmID);
    const deliveryBefore = (await alarmRef.get()).get("delivery");
    const sentBefore = context.sentBatches.length;

    await registerDevice("device-a", "fcm-token-a");

    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-a", { id: alarmID, action: "cancel" }]]);
    expect(await pendingDeviceIDs(alarmID)).toEqual([]);
    expect(await alarmStatus(alarmID)).toBe("scheduled");
    // 配送先への登録の結果を、送り直した取り消しの結果で上書きしない
    expect((await alarmRef.get()).get("delivery")).toEqual(deliveryBefore);
  });

  it("同じ内容の再送で配送先から外れた端末への取り消しが届かなくても、端末の登録し直しで送る", async () => {
    const alarmID = await rescheduleWithUndeliveredCancel((await issueApiToken()).token, FIRE_AT);
    const sentBefore = context.sentBatches.length;

    await registerDevice("device-a", "fcm-token-a");

    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-a", { id: alarmID, action: "cancel" }]]);
  });

  it("取り消しが届かなかった端末が配送先に戻って登録を受け取ったら未達から外し、登録し直しても取り消しを送らない", async () => {
    const issued = await issueApiToken();
    const alarmID = await rescheduleWithUndeliveredCancel(issued.token, LATER_FIRE_AT);
    await userRef(context.deps.firestore, context.uid).update({ plan: "pro", proExpiresAt: null });
    await reschedule(issued.token, alarmID, LATER_FIRE_AT);
    const sentBefore = context.sentBatches.length;

    await registerDevice("device-a", "fcm-token-a");

    expect(sentSince(sentBefore)).toEqual([]);
  });

  it("登録し直した時の取り消しが未達のアラームは、取り消し前のものとして 1 件だけ数え、失効で 1 回だけ取り消す", async () => {
    const issued = await issueApiToken();
    const alarmID = await rescheduleWithUndeliveredCancel(issued.token, LATER_FIRE_AT);
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 1, scheduled_alarm_count: 1 });
    const sentBefore = context.sentBatches.length;

    await revoke(issued.id, true).expect(204);

    expect(sentSince(sentBefore)).toMatchObject([
      ["fcm-token-a", { id: alarmID, action: "cancel" }],
      ["fcm-token-b", { id: alarmID, action: "cancel" }],
    ]);
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 0, scheduled_alarm_count: 0 });
  });

  it("登録し直した時の取り消しが未達の端末が登録から消えた後にアラームを取り消しても、その端末が登録し直したら取り消しを送る", async () => {
    const issued = await issueApiToken();
    const alarmID = await rescheduleWithUndeliveredCancel(issued.token, LATER_FIRE_AT);
    await userRef(context.deps.firestore, context.uid).collection(collections.devices).doc("device-a").delete();
    await cancelFromService(issued.token, alarmID).expect(200);
    expect(await pendingDeviceIDs(alarmID)).toEqual(["device-a"]);
    const sentBefore = context.sentBatches.length;

    await registerDevice("device-a", "fcm-token-a");

    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-a", { id: alarmID, action: "cancel" }]]);
  });

  /** 次の 1 回の push の送信の直前に operation を割り込ませる */
  function interruptNextPush(operation: () => Promise<unknown>): void {
    const sendPush = context.deps.sendPush;
    context.deps.sendPush = async (messages) => {
      context.deps.sendPush = sendPush;
      await operation();
      return sendPush(messages);
    };
  }

  /** テストのユーザーのアラーム alarmID の文書 */
  function alarmSnapshot(alarmID: string) {
    return userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(alarmID).get();
  }

  it.each([
    { name: "新しい時刻への登録", fireAt: new Date(LATER_FIRE_AT.getTime() + 60 * 1000) },
    { name: "同じ内容の再送", fireAt: LATER_FIRE_AT },
  ])("配送結果を書く直前に、端末の登録し直しの送り直しが世代を進めても、配送結果を記録する: $name", async ({ fireAt }) => {
    const issued = await issueApiToken();
    const alarmID = await rescheduleWithUndeliveredCancel(issued.token, LATER_FIRE_AT);
    context.setNow(new Date(TEST_NOW.getTime() + 2000));
    // 送った後の読み直しより後に割り込ませるため、push を送る時に、次のトランザクション (配送結果の記録) への割り込みを仕掛ける
    interruptNextPush(async () => {
      interruptNextTransaction(() => resendPendingCancels(context.deps, context.uid));
    });

    await reschedule(issued.token, alarmID, fireAt);

    const snapshot = await alarmSnapshot(alarmID);
    expect((snapshot.get("generation") as Timestamp).toMillis()).toBe(TEST_NOW.getTime() + 2001);
    // 世代は時計より先へ進んでも、更新日時は書き換えた時刻のままにする
    expect((snapshot.get("updatedAt") as Timestamp).toMillis()).toBe(TEST_NOW.getTime() + 2000);
    expect(snapshot.get("delivery")).toMatchObject({ successCount: 2, failureCount: 0 });
    expect((snapshot.get("delivery").sentAt as Timestamp).toMillis()).toBe(TEST_NOW.getTime() + 2000);
  });

  it.each([
    { name: "内容が変わった", changes: { title: "別の要求のタイトル" } },
    {
      name: "同じ内容で同じ時刻の配送結果が書かれた",
      changes: { "delivery.sentAt": Timestamp.fromMillis(TEST_NOW.getTime() + 2000), "delivery.successCount": 1 },
    },
    {
      name: "同じ内容で、時計より先の世代の配送結果が書かれた",
      changes: {
        "delivery.sentAt": Timestamp.fromMillis(TEST_NOW.getTime() + 1999),
        "delivery.generation": Timestamp.fromMillis(TEST_NOW.getTime() + 2001),
        "delivery.successCount": 1,
      },
    },
  ])("配送結果を書く直前に、別の要求が世代を進めていたら、配送結果を上書きしない: $name", async ({ changes }) => {
    const issued = await issueApiToken();
    const alarmID = await rescheduleWithUndeliveredCancel(issued.token, LATER_FIRE_AT);
    context.setNow(new Date(TEST_NOW.getTime() + 2000));
    let deliveryOfOtherRequest: unknown;
    // 送った後の読み直しより後に割り込ませるため、push を送る時に、次のトランザクション (配送結果の記録) への割り込みを仕掛ける
    interruptNextPush(async () => {
      interruptNextTransaction(async () => {
        await (await alarmSnapshot(alarmID)).ref.update({ generation: Timestamp.fromMillis(TEST_NOW.getTime() + 2001), ...changes });
        deliveryOfOtherRequest = (await alarmSnapshot(alarmID)).get("delivery");
      });
    });

    await reschedule(issued.token, alarmID, new Date(LATER_FIRE_AT.getTime() + 60 * 1000));

    expect(deliveryOfOtherRequest).toBeDefined();
    expect((await alarmSnapshot(alarmID)).get("delivery")).toEqual(deliveryOfOtherRequest);
  });

  it.each([
    {
      name: "登録し直された",
      interrupt: (token: string, alarmID: string) => reschedule(token, alarmID, new Date(LATER_FIRE_AT.getTime() + 60 * 1000)),
    },
    {
      name: "取り消された",
      interrupt: (token: string, alarmID: string) => cancelFromService(token, alarmID).expect(200),
    },
  ])("取り消しの送り直しのためにアラームを読んだ後に別の要求が割り込んだ時は、世代を進めず、最後にその要求の世代の取り消しを送る: $name", async ({ interrupt }) => {
    const issued = await issueApiToken();
    const alarmID = await rescheduleWithUndeliveredCancel(issued.token, LATER_FIRE_AT);
    const interruptedAt = new Date(TEST_NOW.getTime() + 2000);
    context.setNow(interruptedAt);

    await withInterruptionBeforeTransaction(
      () => interrupt(issued.token, alarmID),
      () => resendPendingCancels(context.deps, context.uid),
    );

    expect(((await alarmSnapshot(alarmID)).get("generation") as Timestamp).toMillis()).toBe(interruptedAt.getTime());
    expect(sentSince(0).at(-1)).toMatchObject([
      "fcm-token-a",
      { id: alarmID, action: "cancel", generation: interruptedAt.toISOString() },
    ]);
  });

  it("取り消しの送り直しのためにアラームを読んだ後に文書が消えた時は、文書を作り直さない", async () => {
    const alarmID = await rescheduleWithUndeliveredCancel((await issueApiToken()).token, LATER_FIRE_AT);

    await withInterruptionBeforeTransaction(
      async () => (await alarmSnapshot(alarmID)).ref.delete(),
      () => resendPendingCancels(context.deps, context.uid),
    );

    expect((await alarmSnapshot(alarmID)).exists).toBe(false);
  });

  it("取り消しを送り直している間に、その端末へ届く登録へ変わったら、最後に新しい登録を送る", async () => {
    const issued = await issueApiToken();
    const alarmID = await rescheduleWithUndeliveredCancel(issued.token, LATER_FIRE_AT);
    const newFireAt = new Date(LATER_FIRE_AT.getTime() + 60 * 1000);
    context.setNow(new Date(TEST_NOW.getTime() + 2000));
    interruptNextPush(async () => {
      await userRef(context.deps.firestore, context.uid).update({ plan: "pro", proExpiresAt: null });
      await reschedule(issued.token, alarmID, newFireAt);
    });
    const sentBefore = context.sentBatches.length;

    await resendPendingCancels(context.deps, context.uid);

    expect(sentSince(sentBefore)).toMatchObject([
      ["fcm-token-a", { action: "schedule" }],
      ["fcm-token-b", { action: "schedule" }],
      ["fcm-token-a", { action: "cancel" }],
      ["fcm-token-a", { id: alarmID, action: "schedule", fire_at: toIso8601Seconds(newFireAt) }],
    ]);
  });

  it("取り消しを送り直している間に、同じ内容の再送でその端末が配送先に戻ったら、最後に登録を送る", async () => {
    const issued = await issueApiToken();
    const alarmID = await rescheduleWithUndeliveredCancel(issued.token, LATER_FIRE_AT);
    context.setNow(new Date(TEST_NOW.getTime() + 2000));
    interruptNextPush(async () => {
      await userRef(context.deps.firestore, context.uid).update({ plan: "pro", proExpiresAt: null });
      await reschedule(issued.token, alarmID, LATER_FIRE_AT);
    });
    const sentBefore = context.sentBatches.length;

    await resendPendingCancels(context.deps, context.uid);

    expect(sentSince(sentBefore)).toMatchObject([
      ["fcm-token-a", { action: "schedule" }],
      ["fcm-token-b", { action: "schedule" }],
      ["fcm-token-a", { action: "cancel" }],
      ["fcm-token-a", { id: alarmID, action: "schedule", fire_at: toIso8601Seconds(LATER_FIRE_AT) }],
    ]);
  });

  it("取り消しを送り直している間に、ほかの端末の削除でその端末が配送先に戻ったら、最後に登録を送る", async () => {
    const issued = await issueApiToken();
    const alarmID = await rescheduleWithUndeliveredCancel(issued.token, LATER_FIRE_AT);
    context.setNow(new Date(TEST_NOW.getTime() + 2000));
    interruptNextPush(async () => {
      await userRef(context.deps.firestore, context.uid).collection(collections.devices).doc("device-b").delete();
      await reschedule(issued.token, alarmID, LATER_FIRE_AT);
    });
    const sentBefore = context.sentBatches.length;

    await resendPendingCancels(context.deps, context.uid);

    expect(sentSince(sentBefore)).toMatchObject([
      ["fcm-token-a", { action: "schedule" }],
      ["fcm-token-a", { action: "cancel" }],
      ["fcm-token-a", { id: alarmID, action: "schedule", fire_at: toIso8601Seconds(LATER_FIRE_AT) }],
    ]);
  });

  it("登録の結果を記録する前に、同じ内容の再送で配送先から外れた端末への取り消しが届かなければ、先の登録の結果で未達を消さない", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    interruptNextPush(async () => {
      context.setNow(new Date(TEST_NOW.getTime() + 1000));
      await registerDevice("device-b", "fcm-token-b");
      context.failNextPushForToken("fcm-token-a");
      await reschedule(issued.token, alarmID, FIRE_AT);
      // 送り直しの取り消しも届かなかった形にする
      interruptNextPush(async () => context.failNextPushForToken("fcm-token-a"));
    });

    await reschedule(issued.token, alarmID, FIRE_AT);

    expect(await pendingDeviceIDs(alarmID)).toEqual(["device-a"]);
  });

  it("前の登録より早い時刻へ登録し直した時の未達は、前の登録が鳴る時刻から保持期間が過ぎるまで残す", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueQuietToken();
    const previousFireAt = new Date(FIRE_AT.getTime() + 90 * 24 * 60 * 60 * 1000);
    const alarmID = await postAlarm(issued.token, previousFireAt);
    context.failNextPush();
    await reschedule(issued.token, alarmID, QUIET_FIRE_AT);

    expect(
      (await userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(alarmID).get()).get("expiresAt"),
    ).toEqual(expiresAfter(previousFireAt));
  });

  it("登録し直しの確定の直前に登録された端末を配送先にし、外れた端末への取り消しの未達を残す", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    const sentBefore = context.sentBatches.length;

    await withInterruptionBeforeTransaction(
      async () => {
        await registerDevice("device-b", "fcm-token-b");
        context.failNextPushForToken("fcm-token-a");
      },
      () => reschedule(issued.token, alarmID, LATER_FIRE_AT),
    );

    expect(sentSince(sentBefore)).toMatchObject([
      ["fcm-token-a", { id: alarmID, action: "cancel" }],
      ["fcm-token-b", { id: alarmID, action: "schedule" }],
    ]);
    expect(await pendingDeviceIDs(alarmID)).toEqual(["device-a"]);
  });

  it("登録し直しの push を送っている間に、ほかの端末の削除と同じ内容の再送で配送先に戻った端末へ、最後に登録を送る", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    await registerDevice("device-b", "fcm-token-b");
    interruptNextPush(async () => {
      context.setNow(new Date(TEST_NOW.getTime() + 2000));
      await userRef(context.deps.firestore, context.uid).collection(collections.devices).doc("device-b").delete();
      await reschedule(issued.token, alarmID, LATER_FIRE_AT);
    });
    const sentBefore = context.sentBatches.length;

    await reschedule(issued.token, alarmID, LATER_FIRE_AT);

    expect(sentSince(sentBefore)).toMatchObject([
      ["fcm-token-a", { action: "schedule" }],
      ["fcm-token-a", { action: "cancel" }],
      ["fcm-token-b", { action: "schedule" }],
      ["fcm-token-a", { id: alarmID, action: "schedule", fire_at: toIso8601Seconds(LATER_FIRE_AT) }],
    ]);
  });

  it("登録し直しの push を送っている間に pro になって新しい時刻が全端末へ届いたら、最後の指示で取り消さない", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    await registerDevice("device-b", "fcm-token-b");
    interruptNextPush(async () => {
      context.setNow(new Date(TEST_NOW.getTime() + 2000));
      await userRef(context.deps.firestore, context.uid).update({ plan: "pro", proExpiresAt: null });
      await reschedule(issued.token, alarmID, new Date(LATER_FIRE_AT.getTime() + 60 * 1000));
    });

    await reschedule(issued.token, alarmID, LATER_FIRE_AT);

    expect(sentSince(context.sentBatches.length - 1)).toMatchObject([
      ["fcm-token-a", { id: alarmID, action: "schedule" }],
      ["fcm-token-b", { id: alarmID, action: "schedule" }],
    ]);
  });

  it("早い時刻へ登録し直した時の取り消しが届いた後は、前の登録の時刻を残さず、鳴る時刻を過ぎた取り消しを送り直さない", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, LATER_FIRE_AT);
    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    await registerDevice("device-b", "fcm-token-b");
    await reschedule(issued.token, alarmID, FIRE_AT);
    context.failNextPushForToken("fcm-token-b");
    await cancelFromService(issued.token, alarmID).expect(200);
    expect(await pendingDeviceIDs(alarmID)).toEqual(["device-b"]);
    context.setNow(FIRE_AT);
    const sentBefore = context.sentBatches.length;

    await registerDevice("device-b", "fcm-token-b");

    expect(sentSince(sentBefore)).toEqual([]);
  });

  /** テストのユーザーのアラーム alarmID の、取り消しが未達の端末に残り得る前の登録の鳴る時刻 */
  async function pendingFireAt(alarmID: string): Promise<Timestamp | null> {
    return (await userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(alarmID).get()).get(
      "cancelPushPendingFireAt",
    );
  }

  it("端末ごとに残り得る登録の時刻が違う時は、最も遅い時刻を未達の時刻にする", async () => {
    const issued = await issueQuietToken();
    const alarmID = await rescheduleWithUndeliveredCancel(issued.token, LATER_FIRE_AT);
    context.failNextPush();
    await reschedule(issued.token, alarmID, QUIET_FIRE_AT);

    expect(await pendingDeviceIDs(alarmID)).toEqual(["device-a", "device-b"]);
    expect(await pendingFireAt(alarmID)).toEqual(Timestamp.fromDate(LATER_FIRE_AT));
  });

  it("取り消しも届かなかったアラームを登録し直したら、取り消した登録と前の登録のうち遅い時刻を未達の時刻にする", async () => {
    const issued = await issueQuietToken();
    const alarmID = await rescheduleWithUndeliveredCancel(issued.token, LATER_FIRE_AT);
    context.failNextPush();
    await cancelFromService(issued.token, alarmID).expect(200);
    context.failNextPush();
    await reschedule(issued.token, alarmID, QUIET_FIRE_AT);

    expect(await pendingFireAt(alarmID)).toEqual(Timestamp.fromDate(LATER_FIRE_AT));
  });

  it("前から未達の端末に今の登録も届いていたら、登録し直しの取り消しが届かなくても、今の登録の時刻まで送り直す", async () => {
    const issued = await issueApiToken();
    const alarmID = await rescheduleWithUndeliveredCancel(issued.token, LATER_FIRE_AT);
    await userRef(context.deps.firestore, context.uid).collection(collections.devices).doc("device-b").delete();
    // 配送先になった device-a へ今の登録が届いた後、未達から外す前に、別の端末の登録と登録し直しが確定した形にする
    interruptNextPush(async () => {
      context.setNow(new Date(TEST_NOW.getTime() + 2000));
      // 登録の時の送り直しと、登録し直しの取り消しの両方を失敗させる
      context.failNextPushForToken("fcm-token-a");
      await registerDevice("device-c", "fcm-token-c");
      context.failNextPushForToken("fcm-token-a");
      await reschedule(issued.token, alarmID, new Date(LATER_FIRE_AT.getTime() + 60 * 1000));
      interruptNextPush(async () => context.failNextPushForToken("fcm-token-a"));
    });
    await resendPendingCancels(context.deps, context.uid);

    expect(await pendingDeviceIDs(alarmID)).toEqual(["device-a"]);
    expect(await pendingFireAt(alarmID)).toEqual(Timestamp.fromDate(LATER_FIRE_AT));
  });

  it("鳴らさない時間帯の中で遅い時刻へ動かした時は、端末に届いていないその時刻を未達の時刻にしない", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueQuietToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    await registerDevice("device-b", "fcm-token-b");
    const laterQuietFireAt = new Date(QUIET_FIRE_AT.getTime() + 24 * 60 * 60 * 1000);
    context.failNextPushForToken("fcm-token-a");
    await reschedule(issued.token, alarmID, laterQuietFireAt);
    context.failNextPushForToken("fcm-token-a");
    await reschedule(issued.token, alarmID, laterQuietFireAt);

    expect(await pendingDeviceIDs(alarmID)).toEqual(["device-a"]);
    expect(await pendingFireAt(alarmID)).toEqual(Timestamp.fromDate(FIRE_AT));
  });

  it("未達の端末のアプリで取り消したら、取り消しの確定と同時に、前の登録の時刻も消す", async () => {
    const alarmID = await rescheduleWithUndeliveredCancel((await issueApiToken()).token, LATER_FIRE_AT);
    await userRef(context.deps.firestore, context.uid).collection(collections.devices).doc("device-b").delete();
    const originalRunTransaction = context.deps.firestore.runTransaction.bind(context.deps.firestore);
    const transactionSpy = vi
      .spyOn(context.deps.firestore, "runTransaction")
      .mockImplementationOnce(originalRunTransaction)
      // 確定の後、配送結果を書く前に処理が止まった形にする
      .mockRejectedValueOnce(new Error("stopped"));
    try {
      await expect(cancelAlarm(context.deps, context.uid, alarmID, "device-a")).rejects.toThrow("stopped");
    } finally {
      transactionSpy.mockRestore();
    }

    expect(await pendingDeviceIDs(alarmID)).toEqual([]);
    expect(await pendingFireAt(alarmID)).toBeNull();
  });

  it("登録し直しの確定の直後に、pro になって別の登録し直しが全端末へ届いたら、その登録を取り消さない", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    await registerDevice("device-b", "fcm-token-b");
    const newFireAt = new Date(LATER_FIRE_AT.getTime() + 60 * 1000);
    const originalRunTransaction = context.deps.firestore.runTransaction.bind(context.deps.firestore);
    const transactionSpy = vi.spyOn(context.deps.firestore, "runTransaction").mockImplementationOnce(async (...args) => {
      const result = await originalRunTransaction(...args);
      context.setNow(new Date(TEST_NOW.getTime() + 2000));
      await userRef(context.deps.firestore, context.uid).update({ plan: "pro", proExpiresAt: null });
      await reschedule(issued.token, alarmID, newFireAt);
      return result;
    });
    const sentBefore = context.sentBatches.length;
    try {
      await reschedule(issued.token, alarmID, LATER_FIRE_AT);
    } finally {
      transactionSpy.mockRestore();
    }

    expect(sentSince(sentBefore)).toMatchObject([
      ["fcm-token-a", { action: "schedule", fire_at: toIso8601Seconds(newFireAt) }],
      ["fcm-token-b", { action: "schedule", fire_at: toIso8601Seconds(newFireAt) }],
      ["fcm-token-a", { action: "schedule", fire_at: toIso8601Seconds(newFireAt) }],
      ["fcm-token-b", { action: "schedule", fire_at: toIso8601Seconds(newFireAt) }],
    ]);
  });

  it("送り直しが端末を読んだ直後に、新しい端末の登録と登録し直しで配送先から外れた端末へは、登録ではなく取り消しを送る", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    const originalGet = Query.prototype.get;
    const queryReadSpy = vi.spyOn(Query.prototype, "get").mockImplementationOnce(async function (this: Query) {
      const snapshot = await originalGet.call(this);
      context.setNow(new Date(TEST_NOW.getTime() + 1000));
      await registerDevice("device-b", "fcm-token-b");
      context.failNextPushForToken("fcm-token-a");
      await reschedule(issued.token, alarmID, LATER_FIRE_AT);
      return snapshot;
    });
    try {
      await resendPendingCancels(context.deps, context.uid);
    } finally {
      queryReadSpy.mockRestore();
    }

    expect(sentSince(context.sentBatches.length - 1)).toMatchObject([["fcm-token-a", { id: alarmID, action: "cancel" }]]);
    expect(await pendingDeviceIDs(alarmID)).toEqual([]);
  });

  it("取り消しを送り直している間にアラームの文書が消えたら、送り直さず、文書も作り直さない", async () => {
    const alarmID = await rescheduleWithUndeliveredCancel((await issueApiToken()).token, LATER_FIRE_AT);
    const alarmRef = userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(alarmID);
    interruptNextPush(() => alarmRef.delete());
    const sentBefore = context.sentBatches.length;

    await resendPendingCancels(context.deps, context.uid);

    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-a", { id: alarmID, action: "cancel" }]]);
    expect((await alarmRef.get()).exists).toBe(false);
  });

  it("取り消しが未達の端末が pro への変更で配送先になった後に登録し直したら、取り消しではなく今の登録を送る", async () => {
    const alarmID = await rescheduleWithUndeliveredCancel((await issueApiToken()).token, LATER_FIRE_AT);
    await userRef(context.deps.firestore, context.uid).update({ plan: "pro", proExpiresAt: null });
    const sentBefore = context.sentBatches.length;
    // 登録し直した時に、この端末へ送った取り消しの世代
    const canceledGeneration = (await alarmSnapshot(alarmID)).get("generation") as Timestamp;

    await registerDevice("device-a", "fcm-token-a");

    expect(sentSince(sentBefore)).toMatchObject([
      [
        "fcm-token-a",
        {
          id: alarmID,
          action: "schedule",
          fire_at: toIso8601Seconds(LATER_FIRE_AT),
          // 前の取り消しが遅れて届いても端末が捨てられるよう、取り消しより新しい世代で送る
          generation: new Date(canceledGeneration.toMillis() + 1).toISOString(),
        },
      ],
    ]);
    expect(await pendingDeviceIDs(alarmID)).toEqual([]);
  });

  it("配送先になった端末でも、今の登録の鳴る時刻を過ぎていれば、残っている前の登録を取り消す", async () => {
    // このトークンに鳴らさない時間帯は無く、FIRE_AT より早い時刻として使う
    const alarmID = await rescheduleWithUndeliveredCancel((await issueApiToken()).token, QUIET_FIRE_AT);
    await userRef(context.deps.firestore, context.uid).update({ plan: "pro", proExpiresAt: null });
    context.setNow(QUIET_FIRE_AT);
    const sentBefore = context.sentBatches.length;

    await registerDevice("device-a", "fcm-token-a");

    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-a", { id: alarmID, action: "cancel" }]]);
  });

  it("遅い時刻へ登録し直した時の取り消しが未達でも、前の登録が鳴る時刻を過ぎたら送り直さない", async () => {
    await rescheduleWithUndeliveredCancel((await issueApiToken()).token, LATER_FIRE_AT);
    context.setNow(FIRE_AT);
    const sentBefore = context.sentBatches.length;

    await registerDevice("device-a", "fcm-token-a");

    expect(sentSince(sentBefore)).toEqual([]);
  });

  it("未達の端末が自分でアラームを取り消して未達が無くなったら、前の登録の時刻も消す", async () => {
    const alarmID = await rescheduleWithUndeliveredCancel((await issueApiToken()).token, LATER_FIRE_AT);
    await userRef(context.deps.firestore, context.uid).collection(collections.devices).doc("device-b").delete();

    await cancelFromApp(alarmID, { device_id: "device-a" }).expect(200);

    expect(
      (await userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(alarmID).get()).data(),
    ).toMatchObject({ cancelPushPendingDeviceIDs: [], cancelPushPendingFireAt: null });
  });

  it("時間帯の外へ登録し直した時に push を送れない端末は、未達に入れない", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    await registerDevice("device-b", "fcm-token-b");
    await clearFCMTokens(context.uid, ["fcm-token-a"]);

    await reschedule(issued.token, alarmID, LATER_FIRE_AT);

    expect(await pendingDeviceIDs(alarmID)).toEqual([]);
  });

  it("鳴る時刻を過ぎたアラームに残る前の登録の取り消しは、前の登録の早い順に PENDING_ALARM_PAGE_SIZE 件までで、残りは次の登録で送る", async () => {
    await registerDevice();
    // id の順と前の登録の時刻の順を逆にし、id が最も小さいアラームの前の登録を最後に鳴らす
    await saveAlarmsOverPageSize((index) => ({
      fireAt: Timestamp.fromDate(TEST_NOW),
      status: "scheduled",
      cancelPushPendingDeviceIDs: ["device-1"],
      cancelPushPendingFireAt: Timestamp.fromDate(
        new Date(FIRE_AT.getTime() + (PENDING_ALARM_PAGE_SIZE - index) * 60 * 1000),
      ),
    }));

    await registerDevice();
    expect(await pendingDeviceIDs(numberedAlarmID(0))).toEqual(["device-1"]);
    expect(await pendingDeviceIDs(numberedAlarmID(1))).toEqual([]);

    await registerDevice();
    expect(await pendingDeviceIDs(numberedAlarmID(0))).toEqual([]);
  });

  it("登録し直しの push を送っている間に別の要求が書き換えたら、後の世代の未達を消さない", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueQuietToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    interruptNextPush(() =>
      userRef(context.deps.firestore, context.uid)
        .collection(collections.alarms)
        .doc(alarmID)
        .update({ generation: Timestamp.fromDate(new Date(TEST_NOW.getTime() + 1000)) }),
    );
    await reschedule(issued.token, alarmID, QUIET_FIRE_AT);
    expect(await pendingDeviceIDs(alarmID)).toEqual([]);

    // 送り直した後、結果を書く直前に、さらに後の世代が取り消しの未達を残した形
    await withInterruptionBeforeTransaction(
      async () => {
        context.setNow(new Date(TEST_NOW.getTime() + 2000));
        context.failNextPush();
        await reschedule(issued.token, alarmID, QUIET_FIRE_AT);
      },
      () =>
        recordDelivery(context.deps, context.uid, alarmID, {
          state: {
            status: "scheduled",
            fireAt: QUIET_FIRE_AT,
            title: "Deploy finished",
            silent: false,
            sound: null,
            tokenID: issued.id,
            suppressedByQuietHours: true,
            deliveredToDevices: true,
            generation: Timestamp.fromDate(new Date(TEST_NOW.getTime() + 1000)),
          },
          delivery: { successCount: 1, failureCount: 0, errors: [], deliveredFCMTokens: ["fcm-token-a"], unregisteredFCMTokens: [] },
          pushes: [
            {
              device: { deviceId: "device-a", fcmToken: "fcm-token-a", createdAt: Timestamp.fromDate(TEST_NOW) },
              alarm: { id: alarmID, action: "cancel", fireAt: null, title: "Deploy finished", silent: false, sound: null, tokenID: issued.id, generation: new Date(TEST_NOW.getTime() + 1000) },
            },
          ],
          superseded: [],
          reachedAttemptLimit: false,
        }),
    );
    expect(await pendingDeviceIDs(alarmID)).toEqual(["device-a"]);
    // 配送結果も、後の世代のもの (失敗) を先の世代の成功で上書きしない
    expect(
      (await userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(alarmID).get()).get("delivery"),
    ).toMatchObject({ successCount: 0, failureCount: 1 });
  });

  it("別の時刻への登録し直しを挟んで同じ内容に戻した後に、先の登録の配送結果が遅れて届いても、後の登録の結果として記録しない", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    await reschedule(issued.token, alarmID, LATER_FIRE_AT);
    context.setNow(new Date(TEST_NOW.getTime() + 2000));
    let deliveryBeforeOwnResult: unknown;
    interruptNextPush(async () => {
      await recordDelivery(context.deps, context.uid, alarmID, {
        state: {
          status: "scheduled",
          fireAt: FIRE_AT,
          title: "Deploy finished",
          silent: false,
          sound: null,
          tokenID: issued.id,
          suppressedByQuietHours: false,
          deliveredToDevices: true,
          generation: Timestamp.fromDate(TEST_NOW),
        },
        delivery: { successCount: 1, failureCount: 0, errors: [], deliveredFCMTokens: ["fcm-token-a"], unregisteredFCMTokens: [] },
        pushes: [],
        superseded: [],
        reachedAttemptLimit: false,
      });
      deliveryBeforeOwnResult = (await alarmSnapshot(alarmID)).get("delivery");
    });

    await reschedule(issued.token, alarmID, FIRE_AT);

    expect(deliveryBeforeOwnResult).toMatchObject({ sentAt: null, successCount: 0 });
    expect((await alarmSnapshot(alarmID)).get("delivery")).toMatchObject({ successCount: 1, failureCount: 0 });
  });

  it.each([
    { name: "送った世代より前なら書く", sentAt: new Date(TEST_NOW.getTime() + 999), isWritten: true },
    { name: "送った世代と同じなら書かない", sentAt: new Date(TEST_NOW.getTime() + 1000), isWritten: false },
    { name: "送った世代より後なら書かない", sentAt: new Date(TEST_NOW.getTime() + 1001), isWritten: false },
  ])("世代の無い既存の配送結果は、同じ内容のまま文書の世代が進んでいる時、送った日時を世代の代わりに比べる: $name", async ({ sentAt, isWritten }) => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    await (await alarmSnapshot(alarmID)).ref.update({
      generation: Timestamp.fromMillis(TEST_NOW.getTime() + 2000),
      delivery: { sentAt: Timestamp.fromDate(sentAt), successCount: 0, failureCount: 1, errors: [] },
    });

    await recordDelivery(context.deps, context.uid, alarmID, {
      state: {
        status: "scheduled",
        fireAt: FIRE_AT,
        title: "Deploy finished",
        silent: false,
        sound: null,
        tokenID: issued.id,
        suppressedByQuietHours: false,
        deliveredToDevices: true,
        generation: Timestamp.fromMillis(TEST_NOW.getTime() + 1000),
      },
      delivery: { successCount: 1, failureCount: 0, errors: [], deliveredFCMTokens: ["fcm-token-a"], unregisteredFCMTokens: [] },
      pushes: [],
      superseded: [],
      reachedAttemptLimit: false,
    });

    expect((await alarmSnapshot(alarmID)).get("delivery")).toMatchObject(
      isWritten ? { successCount: 1, failureCount: 0 } : { successCount: 0, failureCount: 1 },
    );
  });

  it("送り直した取り消しが届かず、結果を書く直前にさらに別の要求が書き換えても、端末に残り得る登録の時刻を未達に残す", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueQuietToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    const originalRunTransaction = context.deps.firestore.runTransaction.bind(context.deps.firestore);
    const transactionSpy = vi.spyOn(context.deps.firestore, "runTransaction");
    interruptNextPush(async () => {
      context.setNow(new Date(TEST_NOW.getTime() + 1000));
      await reschedule(issued.token, alarmID, QUIET_FIRE_AT);
      interruptNextPush(async () => {
        context.failNextPush();
        transactionSpy.mockImplementationOnce(async (...args) => {
          context.setNow(new Date(TEST_NOW.getTime() + 2000));
          context.failNextPush();
          await reschedule(issued.token, alarmID, QUIET_FIRE_AT);
          return originalRunTransaction(...args);
        });
      });
    });
    try {
      await reschedule(issued.token, alarmID, LATER_FIRE_AT);
    } finally {
      transactionSpy.mockRestore();
    }

    expect(await pendingDeviceIDs(alarmID)).toEqual(["device-a"]);
    expect(await pendingFireAt(alarmID)).toEqual(Timestamp.fromDate(LATER_FIRE_AT));
  });

  it("登録し直しの push が、割り込んだ鳴らさない時間帯への登録の取り消しより後に届き、送り直した取り消しも届かなければ、端末の登録し直しで送る", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueQuietToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    interruptNextPush(async () => {
      context.setNow(new Date(TEST_NOW.getTime() + 1000));
      await reschedule(issued.token, alarmID, QUIET_FIRE_AT);
      interruptNextPush(async () => context.failNextPush());
    });
    await reschedule(issued.token, alarmID, LATER_FIRE_AT);
    expect(await pendingDeviceIDs(alarmID)).toEqual(["device-a"]);
    expect(await pendingFireAt(alarmID)).toEqual(Timestamp.fromDate(LATER_FIRE_AT));
    const sentBefore = context.sentBatches.length;

    await registerDevice("device-a", "fcm-token-a");

    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-a", { id: alarmID, action: "cancel" }]]);
    expect(await pendingDeviceIDs(alarmID)).toEqual([]);
    expect(await pendingFireAt(alarmID)).toBeNull();
  });

  /** MAX_DELIVERY_ATTEMPTS 回の送信のすべてに、時刻を 1 秒ずつ進めながら operation (何回目の割り込みか) を割り込ませる */
  function interruptEveryAttempt(operation: (attempt: number) => Promise<unknown>, attempt = 1): void {
    interruptNextPush(async () => {
      context.setNow(new Date(TEST_NOW.getTime() + (attempt + 10) * 1000));
      await operation(attempt);
      if (attempt < MAX_DELIVERY_ATTEMPTS) {
        interruptEveryAttempt(operation, attempt + 1);
      }
    });
  }

  it("登録し直しの送り直しが上限に達し、最後の登録の送信中に取り消されていたら、端末の登録し直しで取り消しを送る", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    interruptEveryAttempt((attempt) =>
      attempt < MAX_DELIVERY_ATTEMPTS
        ? reschedule(issued.token, alarmID, new Date(LATER_FIRE_AT.getTime() + attempt * 60 * 1000))
        : cancelFromService(issued.token, alarmID).expect(200),
    );
    await reschedule(issued.token, alarmID, LATER_FIRE_AT);
    expect(sentSince(context.sentBatches.length - 1)).toMatchObject([["fcm-token-a", { action: "schedule" }]]);
    expect(await pendingDeviceIDs(alarmID)).toEqual(["device-a"]);
    const sentBefore = context.sentBatches.length;

    await registerDevice("device-a", "fcm-token-a");

    expect(sentSince(sentBefore)).toMatchObject([["fcm-token-a", { id: alarmID, action: "cancel" }]]);
    expect(await pendingDeviceIDs(alarmID)).toEqual([]);
  });

  it("取り消しの送り直しが上限に達し、最後の取り消しの送信中に登録し直されていたら、端末の登録し直しで今の登録を送る", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    interruptEveryAttempt((attempt) =>
      attempt === MAX_DELIVERY_ATTEMPTS - 1
        ? cancelFromService(issued.token, alarmID).expect(200)
        : reschedule(issued.token, alarmID, new Date(LATER_FIRE_AT.getTime() + attempt * 60 * 1000)),
    );
    await cancelFromService(issued.token, alarmID).expect(200);
    expect(sentSince(context.sentBatches.length - 1)).toMatchObject([["fcm-token-a", { action: "cancel" }]]);
    expect(await pendingDeviceIDs(alarmID)).toEqual(["device-a"]);
    const sentBefore = context.sentBatches.length;

    await registerDevice("device-a", "fcm-token-a");

    expect(sentSince(sentBefore)).toMatchObject([
      [
        "fcm-token-a",
        {
          action: "schedule",
          fire_at: toIso8601Seconds(new Date(LATER_FIRE_AT.getTime() + MAX_DELIVERY_ATTEMPTS * 60 * 1000)),
        },
      ],
    ]);
    expect(await pendingDeviceIDs(alarmID)).toEqual([]);
  });

  it("端末の登録し直しでの送り直しが上限に達したら、その端末を未達に残す", async () => {
    const issued = await issueApiToken();
    const alarmID = await rescheduleWithUndeliveredCancel(issued.token, LATER_FIRE_AT);
    interruptEveryAttempt((attempt) =>
      attempt < MAX_DELIVERY_ATTEMPTS
        ? reschedule(issued.token, alarmID, new Date(LATER_FIRE_AT.getTime() + attempt * 60 * 1000))
        : cancelFromService(issued.token, alarmID).expect(200),
    );

    await resendPendingCancels(context.deps, context.uid);

    expect(await pendingDeviceIDs(alarmID)).toEqual(["device-a"]);
  });

  it("登録し直しの push を送り直している間に取り消されたら、最後に取り消しを送る", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    interruptNextPush(async () => {
      context.setNow(new Date(TEST_NOW.getTime() + 1000));
      await reschedule(issued.token, alarmID, new Date(LATER_FIRE_AT.getTime() + 60 * 1000));
      interruptNextPush(async () => {
        context.setNow(new Date(TEST_NOW.getTime() + 2000));
        await cancelFromService(issued.token, alarmID).expect(200);
      });
    });

    await reschedule(issued.token, alarmID, LATER_FIRE_AT);

    expect(sentSince(context.sentBatches.length - 2)).toMatchObject([
      ["fcm-token-a", { action: "schedule" }],
      ["fcm-token-a", { action: "cancel" }],
    ]);
    expect(await pendingDeviceIDs(alarmID)).toEqual([]);
  });

  it("取り消しを送り直している間に配送先へ戻り、その登録を送っている間に取り消されたら、最後に取り消しを送る", async () => {
    const issued = await issueApiToken();
    const alarmID = await rescheduleWithUndeliveredCancel(issued.token, LATER_FIRE_AT);
    interruptNextPush(async () => {
      context.setNow(new Date(TEST_NOW.getTime() + 2000));
      await userRef(context.deps.firestore, context.uid).update({ plan: "pro", proExpiresAt: null });
      await reschedule(issued.token, alarmID, new Date(LATER_FIRE_AT.getTime() + 60 * 1000));
      interruptNextPush(async () => {
        context.setNow(new Date(TEST_NOW.getTime() + 3000));
        await cancelFromService(issued.token, alarmID).expect(200);
      });
    });

    await resendPendingCancels(context.deps, context.uid);

    expect(sentSince(context.sentBatches.length - 2)).toMatchObject([
      ["fcm-token-a", { action: "schedule" }],
      ["fcm-token-a", { action: "cancel" }],
    ]);
  });

  it("アプリで取り消している間に登録し直され、その登録を送っている間にまた取り消されたら、取り消した端末へも取り消しを送る", async () => {
    await registerDevice("device-a", "fcm-token-a");
    await registerDevice("device-b", "fcm-token-b");
    await userRef(context.deps.firestore, context.uid).update({ plan: "pro", proExpiresAt: null });
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    interruptNextPush(async () => {
      context.setNow(new Date(TEST_NOW.getTime() + 1000));
      await reschedule(issued.token, alarmID, LATER_FIRE_AT);
      interruptNextPush(async () => {
        context.setNow(new Date(TEST_NOW.getTime() + 2000));
        await cancelFromService(issued.token, alarmID).expect(200);
      });
    });

    await cancelAlarm(context.deps, context.uid, alarmID, "device-a");

    expect(sentSince(context.sentBatches.length - 1)).toMatchObject([
      ["fcm-token-a", { action: "cancel" }],
      ["fcm-token-b", { action: "cancel" }],
    ]);
  });

  it("初めての登録の確定の直後に、新しい端末の登録と登録し直しで外れた端末への取り消しが届かなければ、最後に取り消しを送る", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    const alarmID = "7f1f0f52-3f0e-4a39-9d0a-0d5a4c1f2b11";
    const originalRunTransaction = context.deps.firestore.runTransaction.bind(context.deps.firestore);
    const transactionSpy = vi.spyOn(context.deps.firestore, "runTransaction").mockImplementationOnce(async (...args) => {
      const result = await originalRunTransaction(...args);
      context.setNow(new Date(TEST_NOW.getTime() + 1000));
      await registerDevice("device-b", "fcm-token-b");
      context.failNextPushForToken("fcm-token-a");
      await reschedule(issued.token, alarmID, LATER_FIRE_AT);
      return result;
    });
    try {
      await postFromService(issued.token, {
        id: alarmID,
        fire_at: toIso8601Seconds(FIRE_AT),
        title: "Deploy finished",
      }).expect(201);
    } finally {
      transactionSpy.mockRestore();
    }

    expect(sentSince(context.sentBatches.length - 1)).toMatchObject([
      ["fcm-token-a", { id: alarmID, action: "cancel" }],
      ["fcm-token-b", { id: alarmID, action: "schedule" }],
    ]);
    expect(await pendingDeviceIDs(alarmID)).toEqual([]);
  });

  it("早い時刻への登録し直しの取り消しが届かないまま続けて登録し直しても、最初の登録の遅い時刻を未達の時刻に残す", async () => {
    const issued = await issueApiToken();
    const alarmID = await rescheduleWithUndeliveredCancel(issued.token, QUIET_FIRE_AT);
    context.failNextPushForToken("fcm-token-a");
    await reschedule(issued.token, alarmID, LATER_FIRE_AT);

    expect(await pendingFireAt(alarmID)).toEqual(Timestamp.fromDate(FIRE_AT));
  });

  it("早い時刻へ登録し直した後に取り消したアラームは、今の登録の時刻を過ぎても、前の登録が鳴る時刻までは送り直す", async () => {
    const issued = await issueApiToken();
    const alarmID = await rescheduleWithUndeliveredCancel(issued.token, QUIET_FIRE_AT);
    context.failNextPush();
    await cancelFromService(issued.token, alarmID).expect(200);
    context.setNow(QUIET_FIRE_AT);
    const sentBefore = context.sentBatches.length;

    await registerDevice("device-a", "fcm-token-a");

    expect(sentSince(sentBefore)).toMatchObject([
      ["fcm-token-a", { id: alarmID, action: "cancel" }],
      ["fcm-token-b", { id: alarmID, action: "cancel" }],
    ]);
  });

  it("cancel_alarms を付けない失効はアラームを残す", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    const sentBeforeRevoke = context.sentBatches.length;

    await revoke(issued.id, null).expect(204);
    await revoke(issued.id, false).expect(204);

    expect(await alarmStatus(alarmID)).toBe("scheduled");
    expect(context.sentBatches.length).toBe(sentBeforeRevoke);
  });

  it("失効済みのトークンに残ったアラームも、再送の cancel_alarms=true で取り消す", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const alarmID = await postAlarm(issued.token, FIRE_AT);
    await revoke(issued.id, false).expect(204);
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 1, scheduled_alarm_count: 1 });

    await revoke(issued.id, true).expect(204);
    await revoke(issued.id, true).expect(204);

    expect(await alarmStatus(alarmID)).toBe("canceled");
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 0, scheduled_alarm_count: 0 });
  });

  it("1 回の失効で取り消すのは PENDING_ALARM_PAGE_SIZE 件までで、送り直すと残りを取り消す", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await saveAlarmsOverPageSize((index) => ({
      fireAt: Timestamp.fromDate(new Date(FIRE_AT.getTime() + index * 60 * 1000)),
      tokenId: issued.id,
    }));

    await revoke(issued.id, true).expect(204);
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 1, scheduled_alarm_count: 1 });
    // 鳴る時刻の早い順に取り消すため、残るのは最後の 1 件
    expect(await alarmStatus(numberedAlarmID(PENDING_ALARM_PAGE_SIZE))).toBe("scheduled");

    await revoke(issued.id, true).expect(204);
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 0, scheduled_alarm_count: 0 });
  });

  it("1 回の失効で扱う件数の上限は、取り消し前のアラームと取り消しの未達を合わせて数える", async () => {
    await registerDevice("device-a", "fcm-token-a");
    const issued = await issueApiToken();
    // 最初の 1 件だけが取り消し前で、残りの PENDING_ALARM_PAGE_SIZE 件は取り消しの未達
    await saveAlarmsOverPageSize((index) => ({
      fireAt: Timestamp.fromDate(new Date(FIRE_AT.getTime() + index * 60 * 1000)),
      tokenId: issued.id,
      ...(index === 0 ? {} : { status: "canceled", cancelPushPendingDeviceIDs: ["device-a"] }),
    }));

    await revoke(issued.id, true).expect(204);
    expect(await alarmStatus(numberedAlarmID(0))).toBe("canceled");
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 1, scheduled_alarm_count: 0 });

    await revoke(issued.id, true).expect(204);
    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 0, scheduled_alarm_count: 0 });
  });

  it("push を送れる端末が無い時の送り直しは、何も送らずに終わる", async () => {
    await saveAlarmsOverPageSize(() => ({ status: "canceled", cancelPushPendingDeviceIDs: ["device-a"] }));

    await resendPendingCancels(context.deps, context.uid);

    expect(context.sentBatches).toEqual([]);
  });

  it("鳴らさない時間帯で端末へ届けていない登録も鳴る前のアラームに数え、cancel_alarms=true で取り消す", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    // 時間帯が明けると鳴る登録。status は scheduled のまま、端末へは届けていない
    await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .doc(numberedAlarmID(1))
      .set(alarmDocument({ tokenId: issued.id, suppressedByQuietHours: true, deliveredToDevices: false }));

    expect((await pendingCount(issued.id).expect(200)).body).toEqual({ pending_alarm_count: 1, scheduled_alarm_count: 1 });
    await revoke(issued.id, true).expect(204);
    expect(await alarmStatus(numberedAlarmID(1))).toBe("canceled");
  });

  it("cancel_alarms が true / false 以外なら 400", async () => {
    const issued = await issueApiToken();
    await request(appApi)
      .delete(`/v1/api-tokens/${issued.id}?cancel_alarms=yes`)
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(400);
  });
});

describe("アプリからのアラームの取り消し", () => {
  /** device-1・device-2 の順に 2 台を登録し、全台へ配送する pro にする */
  async function registerTwoDevicesAsPro(): Promise<void> {
    await registerDevice("device-1", "fcm-token-1");
    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    await registerDevice("device-2", "fcm-token-2");
    await userRef(context.deps.firestore, context.uid).update({ plan: "pro", proExpiresAt: null });
  }

  it("取り消しを記録して取り消した端末以外へ push を送り、履歴では取り消し済みで、取り消した端末は反映済みになる", async () => {
    await registerTwoDevicesAsPro();
    const issued = await issueApiToken();
    const created = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT), title: "Deploy finished" })
      .expect(201);

    for (let attempt = 0; attempt < 2; attempt += 1) {
      const response = await cancelFromApp(created.body.id, { device_id: "device-1" }).expect(200);
      expect(response.body.status).toBe("canceled");
      expect(response.body.delivery).toEqual({ success_count: 1, failure_count: 0 });
      // push を送らない取り消した端末にも、push と同じ世代を応答で返す
      expect(response.body.generation).toBe(new Date(TEST_NOW.getTime() + 1001).toISOString());
    }
    for (const messages of context.sentBatches.slice(1)) {
      expect(messages.map((message) => (message as TokenMessage).token)).toEqual(["fcm-token-2"]);
      expect(messages[0].apns?.payload?.alarm).toEqual({
        id: created.body.id,
        action: "cancel",
        title: "Deploy finished",
        generation: new Date(TEST_NOW.getTime() + 1001).toISOString(),
      });
    }

    const history = await request(appApi)
      .get("/v1/alarms")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(history.body.alarms[0].status).toBe("canceled");
    // device_reports は device_id の昇順の配列で、取り消した端末の分だけがある
    expect(history.body.alarms[0].device_reports).toMatchObject([
      { device_id: "device-1", action: "cancel", result: "applied" },
    ]);
    expect(history.body.alarms[0].device_reports).toHaveLength(1);
  });

  it("device_id を省くと、全配送先へ取り消しの push を送り、端末の報告は書かない", async () => {
    await registerTwoDevicesAsPro();
    const issued = await issueApiToken();
    const created = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(201);

    await cancelFromApp(created.body.id, {}).expect(200);

    expect(context.sentBatches.at(-1)?.map((message) => (message as TokenMessage).token)).toEqual([
      "fcm-token-1",
      "fcm-token-2",
    ]);
    expect(
      (
        await userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(created.body.id).get()
      ).get("deviceReports") ?? {},
    ).toEqual({});
  });

  it("アラームの id と device_id の形が正しくなければ 400", async () => {
    await cancelFromApp("not-a-uuid", { device_id: "device-1" }).expect(400);
    await cancelFromApp("3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e", { device_id: "" }).expect(400);
  });

  it("取り消した後に同じ id で登録し直すと、取り消しの記録は残らず、新しい登録の報告が履歴に出る", async () => {
    await registerDevice("device-1", "fcm-token-1");
    const issued = await issueApiToken();
    const created = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(201);
    await cancelFromApp(created.body.id, { device_id: "device-1" }).expect(200);

    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ id: created.body.id, fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(200);
    await request(appApi)
      .post(`/v1/alarms/${created.body.id}/device-reports`)
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .send({
        device_id: "device-1",
        action: "schedule",
        result: "applied",
        fire_at: toIso8601Seconds(FIRE_AT),
        occurred_at: toIso8601Seconds(new Date(TEST_NOW.getTime() + 1000)),
      })
      .expect(200);

    const history = await request(appApi)
      .get("/v1/alarms")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .expect(200);
    expect(history.body.alarms[0].status).toBe("scheduled");
    expect(history.body.alarms[0].device_reports).toMatchObject([
      { device_id: "device-1", action: "schedule", result: "applied" },
    ]);
  });

  it("サーバーが知らないアラームは 404 で、未登録の device_id の報告は書かない", async () => {
    expect(
      (await cancelFromApp("3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e", { device_id: "device-1" }).expect(404)).body.error
        .code,
    ).toBe("alarm_not_found");

    await registerDevice();
    const issued = await issueApiToken();
    const created = await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT) })
      .expect(201);
    await cancelFromApp(created.body.id, { device_id: "unknown-device" }).expect(200);
    const stored = await userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(created.body.id).get();
    expect(stored.get("status")).toBe("canceled");
    expect(stored.get("deviceReports") ?? {}).toEqual({});
  });
});

describe("月の上限の通知と今月の利用数", () => {
  /** 外部サービス向け API で FIRE_AT のアラームを登録する。応答を確かめられるよう supertest の Test を返す */
  function postAlarm(token: string) {
    return request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${token}`)
      .send({ fire_at: toIso8601Seconds(FIRE_AT) });
  }

  /** 今月の利用数を返すアプリ向け API を呼ぶ。supertest の Test を返す */
  function usage() {
    return request(appApi)
      .get("/v1/usage")
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN);
  }

  it("上限で断った登録は配送先へ通知を 1 回送り、同じ月の 2 回目以降は送らず、翌月は再び送る", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await userRef(context.deps.firestore, context.uid).update({
      monthlyUsage: { month: "2026-09", scheduledAlarmCount: 50 },
    });

    expect((await postAlarm(issued.token).expect(403)).body.error.code).toBe("plan_limit_exceeded");
    expect(context.sentBatches).toHaveLength(1);
    const notice = context.sentBatches[0][0];
    expect((notice as TokenMessage).token).toBe("fcm-token-1");
    expect(notice.apns?.payload?.aps.alert).toEqual({
      title: "Signalarm",
      locKey: "An alarm wasn't registered because this month's alarm limit was reached",
    });
    // alarm キーを持たない (Extension が AlarmKit に触れずに表示する)
    expect(notice.apns?.payload?.alarm).toBeUndefined();

    await postAlarm(issued.token).expect(403);
    expect(context.sentBatches).toHaveLength(1);

    // 翌月の上限超え (翌月にも 50 件使った状態) では、改めて 1 回知らせる
    context.setNow(new Date("2026-10-02T00:00:00Z"));
    await userRef(context.deps.firestore, context.uid).update({
      monthlyUsage: { month: "2026-10", scheduledAlarmCount: 50 },
    });
    await request(externalApi)
      .post("/v1/alarms")
      .set("authorization", `Bearer ${issued.token}`)
      .send({ fire_at: toIso8601Seconds(new Date("2026-10-03T07:00:00Z")) })
      .expect(403);
    expect(context.sentBatches).toHaveLength(2);
  });

  it("通知の送信が失敗しても 403 を返し、同じ月に送り直さない", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await userRef(context.deps.firestore, context.uid).update({
      monthlyUsage: { month: "2026-09", scheduledAlarmCount: 50 },
    });
    context.throwNextPush();

    await postAlarm(issued.token).expect(403);
    await postAlarm(issued.token).expect(403);
    expect(context.sentBatches).toHaveLength(1);
  });

  it("ユーザーの文書がまだ無ければ、無料プランで 0 件として返す", async () => {
    await userRef(context.deps.firestore, context.uid).delete();

    expect((await usage().expect(200)).body).toEqual({
      plan: "free",
      month: "2026-09",
      scheduled_alarm_count: 0,
      alarms_per_month: 50,
    });
  });

  it("今月の登録数とプランの上限を返し、別の月の記録は 0 と数える", async () => {
    await registerDevice();
    await postAlarm((await issueApiToken()).token).expect(201);

    expect((await usage().expect(200)).body).toEqual({
      plan: "free",
      month: "2026-09",
      scheduled_alarm_count: 1,
      alarms_per_month: 50,
    });

    context.setNow(new Date("2026-10-01T00:00:00Z"));
    await userRef(context.deps.firestore, context.uid).update({ plan: "pro", proExpiresAt: null });
    expect((await usage().expect(200)).body).toEqual({
      plan: "pro",
      month: "2026-10",
      scheduled_alarm_count: 0,
      alarms_per_month: 1000,
    });
  });
});

describe("音を鳴らさないアラーム (silent)", () => {
  const ALARM_ID = "3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e";
  const body = { id: ALARM_ID, fire_at: toIso8601Seconds(FIRE_AT), title: "Quiet" };

  /** 最後に送った push の、端末への指示 (alarm キー) */
  function lastAlarmPayload() {
    return context.sentBatches.at(-1)?.[0].apns?.payload?.alarm;
  }

  it("端末へ音なしの登録を指示し、応答と記録に残す", async () => {
    await registerDevice();
    expect(
      (await postFromService((await issueApiToken()).token, { ...body, silent: true }).expect(201)).body,
    ).toMatchObject({
      status: "scheduled",
      silent: true,
    });
    expect(lastAlarmPayload()).toMatchObject({ action: "schedule", silent: true });
    expect(
      (await userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(ALARM_ID).get()).get("silent"),
    ).toBe(true);
  });

  it("省略と false は音を鳴らす登録で、指示に silent を載せない", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    for (const extra of [{}, { silent: false }]) {
      expect((await postFromService(issued.token, { ...body, id: undefined, ...extra }).expect(201)).body.silent).toBe(false);
      expect(lastAlarmPayload()).not.toHaveProperty("silent");
    }
  });

  it("同じ内容の再送は数えず、音の有無だけを変えた再送は新しい登録として 1 回数えて送り直す", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await postFromService(issued.token, { ...body, silent: true }).expect(201);
    await postFromService(issued.token, { ...body, silent: true }).expect(200);
    expect(await monthlyUsage()).toEqual({ month: "2026-09", scheduledAlarmCount: 1 });
    expect(lastAlarmPayload()).toMatchObject({ silent: true });
    expect((await postFromService(issued.token, body).expect(200)).body.silent).toBe(false);
    expect(await monthlyUsage()).toEqual({ month: "2026-09", scheduledAlarmCount: 2 });
    expect(lastAlarmPayload()).not.toHaveProperty("silent");
  });

  it.each([true, false])("送っている間に同じ id の音の有無だけが %s から反対に変わったら、変わった後の指示を送り直す", async (silent) => {
    await registerDevice();
    const issued = await issueApiToken();
    const originalSendPush = context.deps.sendPush;
    context.deps.sendPush = async (messages) => {
      context.deps.sendPush = originalSendPush;
      await userRef(context.deps.firestore, context.uid)
        .collection(collections.alarms)
        .doc(ALARM_ID)
        .update({ silent: !silent });
      return originalSendPush(messages);
    };

    expect((await postFromService(issued.token, { ...body, silent }).expect(201)).body.silent).toBe(!silent);
    expect(context.sentBatches.map(([message]) => (message.apns?.payload?.alarm as { silent?: boolean }).silent ?? false)).toEqual([
      silent,
      !silent,
    ]);
  });

  it.each([
    { silent: true, sound: undefined },
    { silent: false, sound: "default" },
  ])("silent が $silent の登録を取り消した通知の音は $sound になる", async ({ silent, sound }) => {
    await registerDevice();
    const issued = await issueApiToken();
    await postFromService(issued.token, { ...body, silent }).expect(201);
    expect((await cancelFromService(issued.token, ALARM_ID).expect(200)).body).toMatchObject({ status: "canceled", silent });
    expect(lastAlarmPayload()).toMatchObject({ action: "cancel" });
    expect(context.sentBatches.at(-1)?.[0].apns?.payload?.aps.sound).toBe(sound);
  });

  it("silent の無い既存の文書への同じ内容の再送は、音を鳴らす登録の再送として扱う", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await postFromService(issued.token, body).expect(201);
    await userRef(context.deps.firestore, context.uid)
      .collection(collections.alarms)
      .doc(ALARM_ID)
      .update({ silent: FieldValue.delete() });
    expect((await postFromService(issued.token, body).expect(200)).body.silent).toBe(false);
    expect(await monthlyUsage()).toEqual({ month: "2026-09", scheduledAlarmCount: 1 });
  });

  it("真偽値でない値と、notification_only との同時の指定は 400 で断る", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await postFromService(issued.token, { ...body, silent: "true" }).expect(400);
    for (const silent of [true, false]) {
      await postFromService(issued.token, { title: "Notice", notification_only: true, silent }).expect(400);
    }
    expect(context.sentBatches).toHaveLength(0);
  });
});

describe("アプリに登録した音の指定 (sound)", () => {
  const ALARM_ID = "3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e";
  const body = { id: ALARM_ID, fire_at: toIso8601Seconds(FIRE_AT), title: "Voice" };

  /** 最後に送った push の、端末への指示 (alarm キー) */
  function lastAlarmPayload() {
    return context.sentBatches.at(-1)?.[0].apns?.payload?.alarm;
  }

  it("指定した名前とトークンの id を端末への指示に載せ、応答と記録に残す", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    expect((await postFromService(issued.token, { ...body, sound: "my_voice" }).expect(201)).body.sound).toBe("my_voice");
    expect(lastAlarmPayload()).toMatchObject({ action: "schedule", sound: "my_voice", token_id: issued.id });
    expect(
      (await userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(ALARM_ID).get()).get("sound"),
    ).toBe("my_voice");
  });

  it("省略した要求では、指示に sound を載せない", async () => {
    await registerDevice();
    expect((await postFromService((await issueApiToken()).token, body).expect(201)).body.sound).toBeNull();
    expect(lastAlarmPayload()).not.toHaveProperty("sound");
  });

  it("同じ内容の再送は数えず、音の名前だけを変えた再送は新しい登録として 1 回数えて送り直す", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await postFromService(issued.token, { ...body, sound: "my_voice" }).expect(201);
    await postFromService(issued.token, { ...body, sound: "my_voice" }).expect(200);
    expect(await monthlyUsage()).toEqual({ month: "2026-09", scheduledAlarmCount: 1 });
    await postFromService(issued.token, { ...body, sound: "other" }).expect(200);
    expect(await monthlyUsage()).toEqual({ month: "2026-09", scheduledAlarmCount: 2 });
    expect(lastAlarmPayload()).toMatchObject({ sound: "other" });
  });

  it("sound の無い既存の文書への同じ内容の再送は、指定なしの再送として扱う", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await postFromService(issued.token, body).expect(201);
    await userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(ALARM_ID).update({ sound: FieldValue.delete() });
    expect((await postFromService(issued.token, body).expect(200)).body.sound).toBeNull();
    expect(await monthlyUsage()).toEqual({ month: "2026-09", scheduledAlarmCount: 1 });
  });

  it("送っている間に同じ id の音の名前だけが変わったら、変わった後の指示を送り直す", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const originalSendPush = context.deps.sendPush;
    context.deps.sendPush = async (messages) => {
      context.deps.sendPush = originalSendPush;
      await userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(ALARM_ID).update({ sound: "other" });
      return originalSendPush(messages);
    };
    expect((await postFromService(issued.token, { ...body, sound: "my_voice" }).expect(201)).body.sound).toBe("other");
    expect(lastAlarmPayload()).toMatchObject({ sound: "other" });
  });

  it("送っている間に同じ id のトークンだけが変わったら、変わった後のトークンの id を載せて送り直す", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const originalSendPush = context.deps.sendPush;
    context.deps.sendPush = async (messages) => {
      context.deps.sendPush = originalSendPush;
      await userRef(context.deps.firestore, context.uid).collection(collections.alarms).doc(ALARM_ID).update({ tokenId: "other-token" });
      return originalSendPush(messages);
    };
    await postFromService(issued.token, body).expect(201);
    expect(lastAlarmPayload()).toMatchObject({ token_id: "other-token" });
  });

  it("64 文字までの名前を受け付け、使えない名前と notification_only との同時の指定は 400 で断る", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    for (const sound of ["", "a".repeat(65), "../secret", "a/b", "my voice", "voice.caf", "声", "voice\n", 1, null]) {
      await postFromService(issued.token, { ...body, sound }).expect(400);
    }
    await postFromService(issued.token, { title: "Notice", notification_only: true, sound: "my_voice" }).expect(400);
    expect(context.sentBatches).toHaveLength(0);
    await postFromService(issued.token, { ...body, sound: "a".repeat(64) }).expect(201);
  });
});

describe("通知だけの要求 (notification_only)", () => {
  const NOTIFICATION_ID = "3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e";

  /** テストのユーザーの alarms の文書 */
  async function alarmDocs() {
    return (await userRef(context.deps.firestore, context.uid).collection(collections.alarms).get()).docs;
  }

  it("題を載せた通知を音無しで送り、アラームの登録を指示せず、アラームとして記録しない", async () => {
    await registerDevice();

    expect(
      (
        await postFromService((await issueApiToken()).token, {
          id: NOTIFICATION_ID,
          title: "Claude usage is over 90%",
          notification_only: true,
        }).expect(201)
      ).body,
    ).toEqual({
      id: NOTIFICATION_ID,
      status: "notified",
      fire_at: null,
      title: "Claude usage is over 90%",
      suppressed_by_quiet_hours: false,
      delivery: { success_count: 1, failure_count: 0 },
    });
    // payload の全体を比べる。alarm キー (アラームの登録の指示)・sound・mutable-content・content-available のどれも無いこと
    expect(context.sentBatches).toEqual([
      [
        {
          token: "fcm-token-1",
          apns: {
            headers: { "apns-push-type": "alert", "apns-priority": "10", "apns-collapse-id": NOTIFICATION_ID },
            payload: { aps: { alert: { title: "Signalarm", body: "Claude usage is over 90%" } } },
          },
        },
      ],
    ]);
    expect(await alarmDocs()).toHaveLength(0);
  });

  it("月の回数を 1 回分使い、同じ id の再送も数える", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    const body = { id: NOTIFICATION_ID, title: "Deploy finished", notification_only: true };
    await postFromService(issued.token, body).expect(201);
    expect(await monthlyUsage()).toEqual({ month: "2026-09", scheduledAlarmCount: 1 });
    await postFromService(issued.token, body).expect(201);
    expect(await monthlyUsage()).toEqual({ month: "2026-09", scheduledAlarmCount: 2 });
    expect(context.sentBatches).toHaveLength(2);
  });

  it("月の上限の最後の 1 回は送り、次は 403 で断って題の通知を送らない", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await userRef(context.deps.firestore, context.uid).update({
      monthlyUsage: { month: "2026-09", scheduledAlarmCount: 49 },
    });
    await postFromService(issued.token, { title: "50th", notification_only: true }).expect(201);
    expect(
      (await postFromService(issued.token, { title: "51st", notification_only: true }).expect(403)).body.error.code,
    ).toBe("plan_limit_exceeded");
    // 2 回目の送信は、上限に達したことを知らせる通知
    expect(context.sentBatches).toHaveLength(2);
    expect(context.sentBatches[1][0].apns?.payload?.aps.alert).toHaveProperty("locKey");
    expect(await monthlyUsage()).toEqual({ month: "2026-09", scheduledAlarmCount: 50 });
  });

  it("同じ id のアラームがあっても変えない", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await postFromService(issued.token, { id: NOTIFICATION_ID, fire_at: toIso8601Seconds(FIRE_AT), title: "Alarm" }).expect(201);
    const before = (await alarmDocs()).map((doc) => doc.data());
    await postFromService(issued.token, { id: NOTIFICATION_ID, title: "Notice", notification_only: true }).expect(201);
    expect((await alarmDocs()).map((doc) => doc.data())).toEqual(before);
  });

  it("鳴らさない時間帯の中でも送る", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    // TEST_NOW を含む 1 日のほぼ全体を時間帯にする
    const minute = TEST_NOW.getUTCHours() * 60 + TEST_NOW.getUTCMinutes();
    await request(appApi)
      .patch(`/v1/api-tokens/${issued.id}`)
      .set("authorization", `Bearer ${VALID_ID_TOKEN}`)
      .set(APP_CHECK_HEADER, VALID_APP_CHECK_TOKEN)
      .send({ quiet_hours: { start_minute: minute, end_minute: (minute + 1439) % 1440, time_zone: "UTC" } })
      .expect(200);
    expect(
      (await postFromService(issued.token, { fire_in: 60, title: "Alarm" }).expect(201)).body.suppressed_by_quiet_hours,
    ).toBe(true);
    expect(context.sentBatches).toHaveLength(0);
    await postFromService(issued.token, { title: "Notice", notification_only: true }).expect(201);
    expect(context.sentBatches).toHaveLength(1);
  });

  it("無料プランでは最後に登録した端末だけへ送る", async () => {
    await registerDevice("device-1", "fcm-token-1");
    context.setNow(new Date(TEST_NOW.getTime() + 1000));
    await registerDevice("device-2", "fcm-token-2");
    await postFromService((await issueApiToken()).token, { title: "Notice", notification_only: true }).expect(201);
    expect(context.sentBatches[0].map((message) => (message as TokenMessage).token)).toEqual(["fcm-token-2"]);
  });

  it("時刻の指定・題の省略・真偽値でない値は 400 で、何も送らず月の回数も使わない", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    for (const body of [
      { title: "a", notification_only: true, fire_in: 0 },
      { title: "a", notification_only: true, fire_at: toIso8601Seconds(FIRE_AT) },
      { notification_only: true },
      { title: "a", notification_only: "true" },
    ]) {
      expect((await postFromService(issued.token, body).expect(400)).body.error.code).toBe("invalid_argument");
    }
    expect(context.sentBatches).toHaveLength(0);
    expect(await monthlyUsage()).toEqual({ month: "2026-09", scheduledAlarmCount: 0 });
  });

  it("notification_only が false なら、時刻が要る通常のアラームとして扱う", async () => {
    await registerDevice();
    const issued = await issueApiToken();
    await postFromService(issued.token, { title: "a", notification_only: false }).expect(400);
    expect(
      (
        await postFromService(issued.token, {
          title: "a",
          notification_only: false,
          fire_at: toIso8601Seconds(FIRE_AT),
        }).expect(201)
      ).body.status,
    ).toBe("scheduled");
    expect(context.sentBatches[0][0].apns?.payload?.alarm).toBeDefined();
  });

  it.each(["failNextPush", "throwNextPush"] as const)("配送に失敗したら (%s) 201 で失敗の件数を返す", async (fail) => {
    await registerDevice();
    const issued = await issueApiToken();
    context[fail]();
    expect(
      (await postFromService(issued.token, { title: "Notice", notification_only: true }).expect(201)).body.delivery,
    ).toEqual({ success_count: 0, failure_count: 1 });
  });

  it("端末が未登録なら 409", async () => {
    expect(
      (await postFromService((await issueApiToken()).token, { title: "a", notification_only: true }).expect(409)).body.error.code,
    ).toBe("no_device_registered");
  });
});
