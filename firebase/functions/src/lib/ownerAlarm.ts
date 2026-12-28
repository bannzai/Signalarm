import { defineSecret } from "firebase-functions/params";
import { logger } from "firebase-functions";

/**
 * 運営者 (bannzai) の iPhone のアラームを鳴らすための、Signalarm の API トークン (運営者自身のアカウントで発行したもの)。
 * 本番の障害・予算の超過を、Slack への投稿に加えてアラームでも知らせるために使う。
 * 登録手順は documents/owner-alarm.md。未登録だと deploy が止まる (defineSecret の仕様)
 */
export const signalarmOwnerApiToken = defineSecret("SIGNALARM_OWNER_API_TOKEN");

/** 外部サービス向け API の公開ホスト (ADR 0006)。運営者も利用者と同じ入口から鳴らす */
const ALARMS_ENDPOINT = "https://api.signalarm.app/v1/alarms";

/** API が受け付ける title の長さの上限 (schema/request.ts の title の max と同じ値) */
const MAX_TITLE_LENGTH = 200;

/** API の応答は通常 1 秒以内のため、停滞の検知には 10 秒あれば足りる (Slack への投稿と同じ基準) */
const REQUEST_TIMEOUT_MS = 10_000;

/** 運営者の iPhone で、題 title のアラームを 1 回鳴らす。鳴らせなかった時は例外にする */
export type RingOwnerAlarm = (title: string) => Promise<void>;

/** title を API が受け付ける長さに切り詰める */
export function ownerAlarmTitle(title: string): string {
  return title.slice(0, MAX_TITLE_LENGTH);
}

/**
 * Signalarm の API (POST /v1/alarms) で運営者のアラームを鳴らす関数を返す。
 * fire_in に 0 を送り、API が受け付ける最短の時刻 (受け付けの約 30 秒後。docs/api.md の Lead time) に鳴らす。
 * 冪等ではない: id を送らないため、呼ぶたびに別のアラームが鳴る。同じ出来事で 2 回呼ばないことは呼び出し元が保つ。
 * token は Secret Manager から起動時に読むため関数で受け取る
 */
export function createOwnerAlarmRinger(token: () => string, fetchImpl: typeof fetch = fetch): RingOwnerAlarm {
  return async (title) => {
    const response = await fetchImpl(ALARMS_ENDPOINT, {
      method: "POST",
      headers: {
        authorization: `Bearer ${token()}`,
        "content-type": "application/json; charset=utf-8",
      },
      body: JSON.stringify({ fire_in: 0, title: ownerAlarmTitle(title) }),
      // 関数の実行時間の上限 (既定 60 秒) より十分に短くし、API が応答しない時も上限で強制終了されずに失敗として記録できるようにする
      signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
    });
    if (!response.ok) {
      throw new Error(`Signalarm のアラームを登録できませんでした: HTTP ${response.status}`);
    }
    // API は受け付ければ 2xx を返し、端末へ渡せたかは本文の delivery で返す (docs/api.md)
    // failure_count が無い応答は「渡せなかった端末は無い」として扱う (音の無い通知など、delivery を返さない応答の形に備える)
    if ((((await response.json()) as { delivery?: { failure_count?: number } }).delivery?.failure_count ?? 0) > 0) {
      throw new Error("Signalarm のアラームを端末に渡せませんでした");
    }
  };
}

/**
 * アラームを鳴らし、鳴らせなかった時は例外にせずログに残して false を返す。
 * アラームは Slack への投稿に足す知らせで、Signalarm 自身の障害の時は鳴らせない。鳴らせないことで、呼び出し元の本来の処理
 * (Slack への投稿の記録・イベントの完了) を失敗させない
 */
export async function ringOwnerAlarmSafely(
  ring: RingOwnerAlarm,
  title: string,
  context: Record<string, unknown>,
): Promise<boolean> {
  try {
    await ring(title);
    return true;
  } catch (error) {
    logger.error("owner alarm failed", { ...context, error: String(error) });
    return false;
  }
}
