import { Timestamp } from "firebase-admin/firestore";
import { collections, type AlarmStatus, type Plan } from "../schema/index.js";
import type { Deps } from "./deps.js";
import { planLimits } from "./plan.js";
import { alarmActionOf, buildAlarmMessage, type PushResult } from "./push.js";
import { currentPlan, expiresAfter, listDevices, userRef, type RegisteredDevice } from "./store.js";

/**
 * そのプランで配送先にする端末。
 * listDevices は登録順 (createdAt の昇順) で返すため、末尾から数えて、無料プランでは最後に登録された 1 台だけが残る。
 * 機種変更で新しい iPhone を登録した時に、古い iPhone へ配送し続けないよう、新しい順で決める
 * (owner の決定: https://github.com/bannzai/Signalarm/issues/255 )。配送先を選ぶ設定は設けない。
 * createdAt は再登録 (FCM トークンの更新) では変わらないため、起動するたびに配送先が入れ替わることは無い
 */
export function deliveryTargets(devices: RegisteredDevice[], plan: Plan): RegisteredDevice[] {
  const limit = planLimits[plan].deliveryDevices;
  return Number.isFinite(limit) ? devices.slice(-limit) : devices;
}

/**
 * 登録済みの端末へ push を送る。
 * 配送の失敗で登録そのものを失敗させると、呼び出し側が id を受け取れないまま再試行して二重登録になるため、
 * 例外は結果として持ち帰る
 */
export async function deliver(
  deps: Deps,
  devices: RegisteredDevice[],
  alarm: { id: string; action: "schedule" | "cancel"; fireAt: Date | null; title: string | null },
): Promise<PushResult> {
  const mode = deps.pushDeliveryMode();
  const messages = devices.map((device) =>
    buildAlarmMessage({
      fcmToken: device.fcmToken,
      id: alarm.id,
      action: alarm.action,
      fireAt: alarm.fireAt,
      title: alarm.title,
      mode,
    }),
  );
  try {
    return await deps.sendPush(messages);
  } catch (error) {
    console.error("push delivery failed", error);
    return {
      successCount: 0,
      failureCount: devices.length,
      errors: [error instanceof Error ? error.message : "unknown"],
    };
  }
}

/** 端末へ送る指示を決めるのに要る、アラームの状態 */
export interface AlarmState {
  status: AlarmStatus;
  fireAt: Date;
  title: string | null;
  /** 鳴らさない時間帯のため端末へ届けない登録か (alarms の suppressedByQuietHours) */
  suppressedByQuietHours: boolean;
  /** この id の登録を端末へ送ったことがあるか (alarms の deliveredToDevices)。抑止した登録に取り消しを送るかを決める */
  deliveredToDevices: boolean;
}

/**
 * 配送直前の状態を読み直す。
 * 登録と配送の間に取り消しが確定していた場合に、取り消し済みのアラームへ schedule の push を送らないようにする
 */
export async function currentAlarmState(
  deps: Deps,
  uid: string,
  alarmId: string,
  fallback: AlarmState,
): Promise<AlarmState> {
  const snapshot = await userRef(deps.firestore, uid)
    .collection(collections.alarms)
    .doc(alarmId)
    .get();
  if (!snapshot.exists) {
    return fallback;
  }
  return {
    status: (snapshot.get("status") as AlarmStatus | undefined) ?? fallback.status,
    fireAt: (snapshot.get("fireAt") as Timestamp).toDate(),
    title: (snapshot.get("title") as string | null) ?? null,
    suppressedByQuietHours: snapshot.get("suppressedByQuietHours") === true,
    deliveredToDevices: snapshot.get("deliveredToDevices") === true,
  };
}

/** 状態に対応する push の内容。取り消しの指示には発火時刻を載せない */
export function alarmPushOf(alarmID: string, state: AlarmState) {
  const action = alarmActionOf(state.status, state.suppressedByQuietHours);
  return {
    id: alarmID,
    action,
    fireAt: action === "cancel" ? null : state.fireAt,
    title: state.title,
  };
}

/**
 * 最新の状態で push を送り、送っている間に状態が変わっていたら、変わった後の状態でもう一度送る。
 * 登録と取り消しが同時に走った時に、端末へ古い方の指示だけが残るのを防ぐ
 */
export async function deliverCurrentState(
  deps: Deps,
  uid: string,
  alarmId: string,
  devices: RegisteredDevice[],
  state: AlarmState,
): Promise<{ state: AlarmState; delivery: PushResult }> {
  const delivery = await deliver(deps, devices, alarmPushOf(alarmId, state));
  const latest = await currentAlarmState(deps, uid, alarmId, state);
  if (
    latest.status === state.status &&
    latest.fireAt.getTime() === state.fireAt.getTime() &&
    latest.title === state.title &&
    latest.suppressedByQuietHours === state.suppressedByQuietHours
  ) {
    return { state, delivery };
  }
  return { state: latest, delivery: await deliver(deps, devices, alarmPushOf(alarmId, latest)) };
}

export function alarmResponse(id: string, state: AlarmState, delivery: PushResult): Record<string, unknown> {
  return {
    id,
    status: state.status,
    fire_at: state.fireAt.toISOString(),
    title: state.title,
    suppressed_by_quiet_hours: state.suppressedByQuietHours,
    delivery: { success_count: delivery.successCount, failure_count: delivery.failureCount },
  };
}

export async function recordDelivery(
  deps: Deps,
  uid: string,
  alarmId: string,
  delivery: PushResult,
): Promise<void> {
  await userRef(deps.firestore, uid)
    .collection(collections.alarms)
    .doc(alarmId)
    .update({
      delivery: {
        sentAt: Timestamp.fromDate(deps.now()),
        successCount: delivery.successCount,
        failureCount: delivery.failureCount,
        errors: delivery.errors,
      },
    });
}

/** 取り消しを確定させて配送した結果 (`cancelAlarm` の戻り値) */
export interface CanceledAlarm {
  state: AlarmState;
  delivery: PushResult;
}

/**
 * 登録済みのアラームを取り消し、取り消し時点の配送先へ取り消しの push を送って配送結果を記録する。
 * 取り消し済みでも push を送り直す (前の取り消しの push が届いていない場合があるため)。何度呼んでも状態は取り消し済みに収束する。
 * excludedDeviceID の端末には送らない (その端末で取り消した操作を、同じ端末へ送り返さないため)。
 * アラームが無ければ null を返す
 */
export async function cancelAlarm(
  deps: Deps,
  uid: string,
  alarmID: string,
  excludedDeviceID: string | null = null,
): Promise<CanceledAlarm | null> {
  const alarmRef = userRef(deps.firestore, uid).collection(collections.alarms).doc(alarmID);
  const snapshot = await alarmRef.get();
  if (!snapshot.exists) {
    return null;
  }
  const now = deps.now();
  if (snapshot.get("status") !== "canceled") {
    await alarmRef.update({
      status: "canceled",
      updatedAt: Timestamp.fromDate(now),
      // 取り消したアラームを発火予定まで残す理由はないため、保持期間を取り消し時点から数え直す
      expiresAt: expiresAfter(now),
    });
  }
  const state = await currentAlarmState(deps, uid, alarmID, {
    status: "canceled",
    fireAt: (snapshot.get("fireAt") as Timestamp).toDate(),
    title: (snapshot.get("title") as string | null) ?? null,
    suppressedByQuietHours: snapshot.get("suppressedByQuietHours") === true,
    deliveredToDevices: snapshot.get("deliveredToDevices") === true,
  });
  // 取り消しは取り消し時点の配送先へ届ける。登録時の配送先は記録しておらず、
  // 登録から取り消しまでの間にプランが変わっていれば、変わった後のプランで決まる
  const delivered = await deliverCurrentState(
    deps,
    uid,
    alarmID,
    deliveryTargets(
      await listDevices(deps.firestore, uid),
      await currentPlan(deps.firestore, uid, now),
    ).filter((device) => device.deviceId !== excludedDeviceID),
    state,
  );
  await recordDelivery(deps, uid, alarmID, delivered.delivery);
  return delivered;
}

/**
 * 1 回の問い合わせで読む、トークンの鳴る前のアラームの件数。
 * 取り消しは 1 件ずつ push を送るため、1 回の読み取りを小さくして、途中で止まっても次の呼び出しで続きから消せるようにする
 */
const PENDING_ALARM_PAGE_SIZE = 100;

/**
 * トークン tokenID で登録して、まだ鳴る時刻を過ぎていない取り消し前のアラームの問い合わせ。
 * 複合インデックス (tokenId, status, fireAt) を firestore.indexes.json に置く
 */
function pendingAlarmsQuery(deps: Deps, uid: string, tokenID: string, now: Date) {
  return userRef(deps.firestore, uid)
    .collection(collections.alarms)
    .where("tokenId", "==", tokenID)
    .where("status", "==", "scheduled")
    .where("fireAt", ">", Timestamp.fromDate(now));
}

/** トークン tokenID で登録して、まだ鳴っていない取り消し前のアラームの数 */
export async function countPendingAlarms(deps: Deps, uid: string, tokenID: string): Promise<number> {
  return (await pendingAlarmsQuery(deps, uid, tokenID, deps.now()).count().get()).data().count;
}

/**
 * トークン tokenID で登録して、まだ鳴っていない取り消し前のアラームをすべて取り消し、端末へ取り消しの push を送る。
 * 取り消した件数を返す。取り消したアラームは問い合わせに出なくなるため、何度呼んでも残りだけを取り消す (冪等)
 */
export async function cancelPendingAlarms(deps: Deps, uid: string, tokenID: string): Promise<number> {
  let canceledCount = 0;
  for (;;) {
    const snapshot = await pendingAlarmsQuery(deps, uid, tokenID, deps.now())
      .orderBy("fireAt", "asc")
      .limit(PENDING_ALARM_PAGE_SIZE)
      .get();
    if (snapshot.empty) {
      return canceledCount;
    }
    for (const doc of snapshot.docs) {
      await cancelAlarm(deps, uid, doc.id);
      canceledCount += 1;
    }
  }
}
