import { describe, expect, it } from "vitest";
import { crashAlarmTitle } from "../src/lib/crashAlarm.js";
import { createOwnerAlarmRinger, ownerAlarmTitle, ringOwnerAlarmSafely } from "../src/lib/ownerAlarm.js";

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
    )("予算を超えました");

    expect(requests).toHaveLength(1);
    expect(requests[0].url).toBe("https://api.signalarm.app/v1/alarms");
    expect(requests[0].init.method).toBe("POST");
    expect((requests[0].init.headers as Record<string, string>).authorization).toBe("Bearer alm_test");
    expect(JSON.parse(String(requests[0].init.body))).toEqual({ fire_in: 0, title: "予算を超えました" });
  });

  it("2xx 以外の応答は失敗にし、失敗の文にトークンを含めない", async () => {
    await expect(
      createOwnerAlarmRinger(() => "alm_secret", fakeFetch(401, { error: { code: "unauthorized" } }, []))("題"),
    ).rejects.toThrow(/^Signalarm のアラームを登録できませんでした: HTTP 401$/);
  });

  it("受け付けられても端末に渡せなかった時は失敗にする", async () => {
    await expect(
      createOwnerAlarmRinger(
        () => "alm_test",
        fakeFetch(201, { delivery: { success_count: 0, failure_count: 1 } }, []),
      )("題"),
    ).rejects.toThrow("端末に渡せませんでした");
  });

  it("題は API が受け付ける 200 文字に切り詰める", () => {
    expect(ownerAlarmTitle("あ".repeat(201))).toBe("あ".repeat(200));
    expect(ownerAlarmTitle("短い題")).toBe("短い題");
  });

  it("鳴らせた時は true、鳴らせなかった時は例外にせず false を返す", async () => {
    expect(await ringOwnerAlarmSafely(async () => undefined, "題", {})).toBe(true);
    expect(
      await ringOwnerAlarmSafely(
        async () => {
          throw new Error("unavailable");
        },
        "題",
        {},
      ),
    ).toBe(false);
  });

  it("クラッシュのアラームの題に issue の題を含める", () => {
    expect(crashAlarmTitle("AlarmKitScheduler.apply")).toBe("Signalarm: 新しい致命的なクラッシュ AlarmKitScheduler.apply");
  });
});
