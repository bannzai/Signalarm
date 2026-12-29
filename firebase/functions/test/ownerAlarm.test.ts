import type { Issue } from "firebase-functions/v2/alerts/crashlytics";
import { describe, expect, it } from "vitest";
import { crashAlarmTitle, ringCrashAlarm } from "../src/lib/crashAlarm.js";
import { createOwnerAlarmRinger, ownerAlarmID, ownerAlarmTitle, ringOwnerAlarmSafely } from "../src/lib/ownerAlarm.js";
import { createAlarmRequestSchema } from "../src/schema/request.js";

/** status と本文 body を返し、受けたリクエストを requests に貯める偽の fetch */
function fakeFetch(status: number, body: unknown, requests: { url: string; init: RequestInit }[]): typeof fetch {
  return (async (url: string | URL | Request, init?: RequestInit) => {
    requests.push({ url: String(url), init: init ?? {} });
    return new Response(JSON.stringify(body), { status });
  }) as typeof fetch;
}

describe("運営者のアラーム", () => {
  it("API の公開ホストへ、トークンと fire_in 0 と題を送る", async () => {
    const requests: { url: string; init: RequestInit }[] = [];
    await createOwnerAlarmRinger(
      () => "alm_test",
      fakeFetch(201, { delivery: { success_count: 1, failure_count: 0 } }, requests),
    )("budget/b/2026-09-01/1", "予算を超えました");

    expect(requests).toHaveLength(1);
    expect(requests[0].url).toBe("https://api.signalarm.app/v1/alarms");
    expect(requests[0].init.method).toBe("POST");
    expect((requests[0].init.headers as Record<string, string>).authorization).toBe("Bearer alm_test");
    expect(JSON.parse(String(requests[0].init.body))).toEqual({
      id: ownerAlarmID("budget/b/2026-09-01/1"),
      fire_in: 0,
      title: "予算を超えました",
    });
  });

  it("2xx 以外の応答は失敗にし、失敗の文にトークンを含めない", async () => {
    await expect(
      createOwnerAlarmRinger(() => "alm_secret", fakeFetch(401, { error: { code: "unauthorized" } }, []))("key", "題"),
    ).rejects.toThrow(/^Signalarm のアラームを登録できませんでした: HTTP 401$/);
  });

  it("受け付けられても端末に渡せなかった時は失敗にする", async () => {
    await expect(
      createOwnerAlarmRinger(
        () => "alm_test",
        fakeFetch(201, { delivery: { success_count: 0, failure_count: 1 } }, []),
      )("key", "題"),
    ).rejects.toThrow("端末に渡せませんでした");
  });

  it("題は API が受け付ける 200 文字に切り詰める", () => {
    expect(ownerAlarmTitle("あ".repeat(201))).toBe("あ".repeat(200));
    expect(ownerAlarmTitle("短い題")).toBe("短い題");
  });

  it("鳴らせた時は true、鳴らせなかった時は例外にせず false を返す", async () => {
    expect(await ringOwnerAlarmSafely(async () => undefined, "key", "題", {})).toBe(true);
    expect(
      await ringOwnerAlarmSafely(
        async () => {
          throw new Error("unavailable");
        },
        "key",
        "題",
        {},
      ),
    ).toBe(false);
  });

  it("クラッシュのアラームの題に issue の題を含める", () => {
    expect(crashAlarmTitle("AlarmKitScheduler.apply")).toBe("Signalarm: 新しい致命的なクラッシュ AlarmKitScheduler.apply");
  });

  it("時刻を渡した時は fire_in の代わりに、秒までの精度の fire_at を送る", async () => {
    const requests: { url: string; init: RequestInit }[] = [];
    await createOwnerAlarmRinger(
      () => "alm_test",
      fakeFetch(201, { delivery: { success_count: 1, failure_count: 0 } }, requests),
    )("crash/app/issue-1", "題", new Date("2026-12-28T03:02:00.123Z"));

    expect(JSON.parse(String(requests[0].init.body))).toEqual({
      id: ownerAlarmID("crash/app/issue-1"),
      fire_at: "2026-12-28T03:02:00Z",
      title: "題",
    });
    expect(
      createAlarmRequestSchema.safeParse({ ...JSON.parse(String(requests[0].init.body)) }).success,
    ).toBe(true);
  });

  it("応答を待つ時間に上限を付ける (打ち切りの signal を渡す)", async () => {
    const requests: { url: string; init: RequestInit }[] = [];
    await createOwnerAlarmRinger(
      () => "alm_test",
      fakeFetch(201, { delivery: { success_count: 1, failure_count: 0 } }, requests),
    )("key", "題");
    expect(requests[0].init.signal).toBeInstanceOf(AbortSignal);
  });

  it("端末に渡せたかを返さない 2xx の応答 (delivery が無い) は成功として扱う", async () => {
    await expect(
      createOwnerAlarmRinger(() => "alm_test", fakeFetch(200, { id: "x", status: "scheduled" }, []))("key", "題"),
    ).resolves.toBeUndefined();
  });

  it("アラームの id は同じ出来事の鍵から同じ値になり、API が受け付ける UUID の形をしている", () => {
    expect(ownerAlarmID("crash/app/issue-1")).toBe(ownerAlarmID("crash/app/issue-1"));
    expect(ownerAlarmID("crash/app/issue-1")).not.toBe(ownerAlarmID("crash/app/issue-2"));
    expect(
      createAlarmRequestSchema.safeParse({ id: ownerAlarmID("crash/app/issue-1"), fire_in: 0, title: "題" }).success,
    ).toBe(true);
  });
});

/** ringCrashAlarm に渡すイベント。issue が null の時は、SDK の型では必須の data を持たないイベントを返す */
function crashEvent(
  issue: Pick<Issue, "id" | "title"> | null,
  time = "2026-12-28T03:00:00.123Z",
): Parameters<typeof ringCrashAlarm>[1] {
  if (!issue) {
    return { appId: "1:123:ios:abc", time } as Parameters<typeof ringCrashAlarm>[1];
  }
  return {
    appId: "1:123:ios:abc",
    time,
    data: {
      createTime: time,
      endTime: time,
      payload: {
        "@type": "type.googleapis.com/google.events.firebase.firebasealerts.v1.CrashlyticsNewFatalIssuePayload",
        issue: { ...issue, subtitle: "", appVersion: "1.1.0" },
      },
    },
  };
}

describe("クラッシュのアラーム", () => {
  it("新しい fatal issue のイベントで、アプリと issue から決まる鍵・issue の題・イベントの 120 秒後の時刻で 1 回鳴らす", async () => {
    const rung: { eventKey: string; title: string; fireAt: string | undefined }[] = [];
    expect(
      await ringCrashAlarm(
        async (eventKey, title, fireAt) => {
          rung.push({ eventKey, title, fireAt: fireAt?.toISOString() });
        },
        crashEvent({ id: "issue-1", title: "AlarmKitScheduler.apply" }),
      ),
    ).toBe(true);
    expect(rung).toEqual([
      {
        eventKey: "crash/1:123:ios:abc/issue-1",
        title: "Signalarm: 新しい致命的なクラッシュ AlarmKitScheduler.apply",
        fireAt: "2026-12-28T03:02:00.123Z",
      },
    ]);
  });

  it("issue を持たないイベントでは鳴らさない", async () => {
    let called = false;
    expect(
      await ringCrashAlarm(async () => {
        called = true;
      }, crashEvent(null)),
    ).toBe(false);
    expect(called).toBe(false);
  });

  it("時刻を読めないイベントでは鳴らさない", async () => {
    let called = false;
    expect(
      await ringCrashAlarm(async () => {
        called = true;
      }, crashEvent({ id: "issue-1", title: "題" }, "not a time")),
    ).toBe(false);
    expect(called).toBe(false);
  });

  it("鳴らせなくても例外にせず false を返す", async () => {
    expect(
      await ringCrashAlarm(
        async () => {
          throw new Error("unavailable");
        },
        crashEvent({ id: "issue-1", title: "題" }),
      ),
    ).toBe(false);
  });
});
