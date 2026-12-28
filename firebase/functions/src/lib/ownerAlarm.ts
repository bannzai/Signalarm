import { createHash } from "node:crypto";
import { defineSecret } from "firebase-functions/params";
import { logger } from "firebase-functions";
import { MAX_ALARM_TITLE_LENGTH } from "../schema/request.js";

/**
 * 運営者 (bannzai) の iPhone のアラームを鳴らすための、Signalarm の API トークン (運営者自身のアカウントで発行したもの)。
 * 本番の障害・予算の超過を、Slack への投稿に加えてアラームでも知らせるために使う。
 * 登録手順は documents/owner-alarm.md。未登録だと deploy が止まる (defineSecret の仕様)
 */
export const signalarmOwnerAPIToken = defineSecret("SIGNALARM_OWNER_API_TOKEN");

/** 外部サービス向け API の公開ホスト (ADR 0006)。運営者も利用者と同じ入口から鳴らす */
const ALARMS_ENDPOINT = "https://api.signalarm.app/v1/alarms";

/** API の応答は通常 1 秒以内のため、停滞の検知には 10 秒あれば足りる (Slack への投稿と同じ基準) */
const REQUEST_TIMEOUT_MS = 10_000;

/**
 * 運営者の iPhone で、題 title のアラームを鳴らす。鳴らせなかった時は例外にする。
 * eventKey は知らせる出来事を 1 つに決める文字列 (予算なら予算・集計期間・閾値、クラッシュなら issue)。
 * 同じ eventKey で続けて呼んでも、アラームは 1 件のまま置き換わる。
 * fireAt を渡すとその時刻に鳴らし、省くと API が受け付ける最短の時刻 (受け付けの約 30 秒後) に鳴らす
 */
export type RingOwnerAlarm = (eventKey: string, title: string, fireAt?: Date) => Promise<void>;

/**
 * eventKey から、API に送るアラームの id (UUID の形) を決める。同じ eventKey からは必ず同じ id になる。
 * API は同じ id の要求を、新しいアラームを足さずに置き換えとして扱う (docs/api.md の Retries)。
 * イベントの重複配信・同時実行で同じ出来事を 2 回送っても、鳴るのは 1 回になる
 */
export function ownerAlarmID(eventKey: string): string {
  const hex = createHash("sha256").update(eventKey).digest("hex");
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20, 32)}`;
}

/** title を API が受け付ける長さに切り詰める */
export function ownerAlarmTitle(title: string): string {
  return title.slice(0, MAX_ALARM_TITLE_LENGTH);
}

/**
 * Signalarm の API (POST /v1/alarms) で運営者のアラームを鳴らす関数を返す。
 * fireAt を省いた時は fire_in に 0 を送り、API が受け付ける最短の時刻 (受け付けの約 30 秒後。docs/api.md の Lead time) に鳴らす。
 * fireAt を渡した時は fire_at にその時刻を送る。API は、受け付けから 30 秒以内・過去の fire_at を 400 で断る (同じ Lead time の節)。
 * 出来事の時刻から決めた fireAt を渡せば、鳴り終わった後に同じ出来事でもう一度呼ばれても断られて鳴らない。
 * id に ownerAlarmID(eventKey) を送るため、同じ出来事で短い間に 2 回呼んでも鳴るのは 1 回 (2 回目は時刻を約 30 秒後に置き換える)。
 * fireAt を省いた呼び出しは冪等ではない: 鳴り終わった後に同じ eventKey でもう一度呼ぶと、もう一度鳴る。その呼び出し元は、鳴らした後に呼び直さないことを自分の記録で保つ。
 * token は Secret Manager から起動時に読むため関数で受け取る
 */
export function createOwnerAlarmRinger(token: () => string, fetchImpl: typeof fetch = fetch): RingOwnerAlarm {
  return async (eventKey, title, fireAt) => {
    const response = await fetchImpl(ALARMS_ENDPOINT, {
      method: "POST",
      headers: {
        authorization: `Bearer ${token()}`,
        "content-type": "application/json; charset=utf-8",
      },
      body: JSON.stringify({
        id: ownerAlarmID(eventKey),
        // API の fire_at は秒までの精度 (docs/api.md) のため、ミリ秒を落とす
        ...(fireAt ? { fire_at: fireAt.toISOString().replace(/\.\d{3}Z$/, "Z") } : { fire_in: 0 }),
        title: ownerAlarmTitle(title),
      }),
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
  eventKey: string,
  title: string,
  context: Record<string, unknown>,
  fireAt?: Date,
): Promise<boolean> {
  try {
    await ring(eventKey, title, fireAt);
    return true;
  } catch (error) {
    logger.error("owner alarm failed", { ...context, error: String(error) });
    return false;
  }
}
