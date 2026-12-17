import { Timestamp } from "firebase-admin/firestore";
import { FieldPath } from "firebase-admin/firestore";
import { collections, type AlarmStatus, type DeviceReport, type Plan } from "../schema/index.js";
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

/** 1 台の端末へ送るアラームの指示 */
export interface DevicePush {
  /** 送り先の端末 */
  device: RegisteredDevice;
  /** 送る指示。取り消しには発火時刻を載せない (fireAt が null) */
  alarm: AlarmPush;
}

/**
 * 登録済みの端末それぞれへ送る指示を決める。純粋関数。
 * 登録の指示は、そのプランの配送先 (deliveryTargets) にだけ送り、配送先から外れた端末には同じ id の取り消しを送る。
 * 取り消しの指示は、すべての端末へ送る。
 * 登録した時の配送先は記録していないため、登録の後に新しい端末を登録して配送先が入れ替わっても、
 * 前の配送先の端末に古い登録が鳴らずに残るよう、外れた端末へも取り消しを届ける。持っていない id の取り消しは端末で何もしない
 */
export function devicePushesOf(devices: RegisteredDevice[], plan: Plan, push: AlarmPush): DevicePush[] {
  if (push.action === "cancel") {
    return devices.map((device) => ({ device, alarm: push }));
  }
  const targets = new Set(deliveryTargets(devices, plan));
  return devices.map((device) => ({
    device,
    alarm: targets.has(device) ? push : { ...push, action: "cancel", fireAt: null },
  }));
}

/**
 * 端末へ push を送る。
 * 配送の失敗で登録そのものを失敗させると、呼び出し側が id を受け取れないまま再試行して二重登録になるため、
 * 例外は結果として持ち帰る
 */
export async function deliver(deps: Deps, pushes: DevicePush[]): Promise<PushResult> {
  const mode = deps.pushDeliveryMode();
  const messages = pushes.map(({ device, alarm }) =>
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
      failureCount: pushes.length,
      errors: [error instanceof Error ? error.message : "unknown"],
    };
  }
}

/** 端末へ送る指示を決めるのに要る、アラームの状態 */
export interface AlarmState {
  /** 登録済みか取り消し済みか (alarms の status) */
  status: AlarmStatus;
  /** 鳴らす時刻 (alarms の fireAt) */
  fireAt: Date;
  /** 外部サービスが送ったタイトル。送られていなければ null (alarms の title) */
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
  alarmID: string,
  fallback: AlarmState,
): Promise<AlarmState> {
  const snapshot = await userRef(deps.firestore, uid)
    .collection(collections.alarms)
    .doc(alarmID)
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

/** 端末へ送るアラームの指示の内容 */
export interface AlarmPush {
  /** アラームの id */
  id: string;
  /** 端末に登録させるか取り消させるか */
  action: "schedule" | "cancel";
  /** 鳴らす時刻。取り消しでは null */
  fireAt: Date | null;
  /** タイトル。送られていなければ null */
  title: string | null;
}

/** 状態に対応する push の内容。取り消しの指示には発火時刻を載せない */
export function alarmPushOf(alarmID: string, state: AlarmState): AlarmPush {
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
  alarmID: string,
  devices: RegisteredDevice[],
  plan: Plan,
  state: AlarmState,
): Promise<{ state: AlarmState; delivery: PushResult }> {
  const delivery = await deliver(deps, devicePushesOf(devices, plan, alarmPushOf(alarmID, state)));
  const latest = await currentAlarmState(deps, uid, alarmID, state);
  if (
    latest.status === state.status &&
    latest.fireAt.getTime() === state.fireAt.getTime() &&
    latest.title === state.title &&
    latest.suppressedByQuietHours === state.suppressedByQuietHours
  ) {
    return { state, delivery };
  }
  return { state: latest, delivery: await deliver(deps, devicePushesOf(devices, plan, alarmPushOf(alarmID, latest))) };
}

/** アラームの登録・取り消しの API が返す本文 (docs/api.md の Alarm オブジェクト) */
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

/** 最後に送った push の配送結果を、アラームの delivery に上書きで記録する (冪等) */
export async function recordDelivery(
  deps: Deps,
  uid: string,
  alarmID: string,
  delivery: PushResult,
): Promise<void> {
  await userRef(deps.firestore, uid)
    .collection(collections.alarms)
    .doc(alarmID)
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
  /** 取り消した後のアラームの状態 */
  state: AlarmState;
  /** 取り消しの push の配送結果 */
  delivery: PushResult;
}

/**
 * 登録済みのアラームを取り消し、取り消し時点で登録されている全端末 (プランの配送先から外れた端末を含む) へ取り消しの push を送って配送結果を記録する。
 * 取り消し済みでも push を送り直す (前の取り消しの push が届いていない場合があるため)。何度呼んでも状態は取り消し済みに収束する。
 * reportingDeviceID は、その端末で取り消した時の端末。既定の null は外部の API とトークンの失効からの取り消しで、
 * 取り消した端末が無いため全端末へ送る。端末を指定した時は、その端末へは push を送らず、登録済みの端末なら
 * 取り消しを反映済みとして deviceReports に記録する。記録は取り消しの確定と同じトランザクションで書き、
 * 取り消しの後に同じ id で登録し直された時に、新しい登録の報告を古い取り消しの記録で上書きしない。
 * アラームが無ければ null を返す
 */
export async function cancelAlarm(
  deps: Deps,
  uid: string,
  alarmID: string,
  reportingDeviceID: string | null = null,
): Promise<CanceledAlarm | null> {
  const alarmRef = userRef(deps.firestore, uid).collection(collections.alarms).doc(alarmID);
  const now = deps.now();
  const snapshot = await deps.firestore.runTransaction(async (transaction) => {
    const alarmSnapshot = await transaction.get(alarmRef);
    if (!alarmSnapshot.exists) {
      return null;
    }
    // 報告の API と同じく、登録済みの端末の分だけを書く (任意の device_id でキーを増やさせない)
    const reportsDevice =
      reportingDeviceID !== null &&
      (await transaction.get(
        userRef(deps.firestore, uid).collection(collections.devices).doc(reportingDeviceID),
      )).exists;
    if (alarmSnapshot.get("status") !== "canceled") {
      transaction.update(alarmRef, {
        status: "canceled",
        updatedAt: Timestamp.fromDate(now),
        // 取り消したアラームを発火予定まで残す理由はないため、保持期間を取り消し時点から数え直す
        expiresAt: expiresAfter(now),
      });
    }
    if (reportsDevice && reportingDeviceID !== null) {
      transaction.update(alarmRef, new FieldPath("deviceReports", reportingDeviceID), {
        action: "cancel",
        result: "applied",
        error: null,
        occurredAt: Timestamp.fromDate(now),
        reportedAt: Timestamp.fromDate(now),
      } satisfies DeviceReport);
    }
    return alarmSnapshot;
  });
  if (!snapshot) {
    return null;
  }
  const state = await currentAlarmState(deps, uid, alarmID, {
    status: "canceled",
    fireAt: (snapshot.get("fireAt") as Timestamp).toDate(),
    title: (snapshot.get("title") as string | null) ?? null,
    suppressedByQuietHours: snapshot.get("suppressedByQuietHours") === true,
    deliveredToDevices: snapshot.get("deliveredToDevices") === true,
  });
  // 取り消しは、取り消しを報告した端末を除くすべての端末へ届ける (devicePushesOf)
  const delivered = await deliverCurrentState(
    deps,
    uid,
    alarmID,
    (await listDevices(deps.firestore, uid)).filter((device) => device.deviceId !== reportingDeviceID),
    await currentPlan(deps.firestore, uid, now),
    state,
  );
  await recordDelivery(deps, uid, alarmID, delivered.delivery);
  return delivered;
}

/**
 * 1 回の失効の要求で取り消す、トークンの鳴る前のアラームの最大の件数。
 * 1 件ごとに Firestore の読み書きと push を待つため、件数で要求の時間が伸びて関数のタイムアウトに届かないよう 1 回の要求の量を区切る。
 * 残りはアプリが件数を確かめて失効の要求を送り直し、続きから取り消す (cancelPendingAlarms は冪等)。
 * 100 は、1 件の取り消しで書く文書が 2 回 (取り消しのトランザクションと配送結果の記録) のため、並列に流した 100 件の書き込み (約 200 回) が
 * Firestore が新しいコレクションの書き込みの目安とする 1 秒あたり 500 回に収まる数として選んだ
 * (500/50/5 の目安: https://firebase.google.com/docs/firestore/best-practices#ramping_up_traffic )
 */
export const PENDING_ALARM_PAGE_SIZE = 100;

/**
 * トークン tokenID で登録して、まだ鳴る時刻を過ぎていない取り消し前のアラームの問い合わせ。
 * 鳴らさない時間帯で端末へ届けていない登録も status は scheduled のため含む (時間帯が明けると鳴るため)。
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
 * トークン tokenID で登録して、まだ鳴っていない取り消し前のアラームを、鳴る時刻の早い順に最大 PENDING_ALARM_PAGE_SIZE 件取り消し、
 * 端末へ取り消しの push を送る。取り消した件数を返す。取り消したアラームは問い合わせに出なくなるため、
 * 何度呼んでも残りだけを取り消す (冪等)
 */
export async function cancelPendingAlarms(deps: Deps, uid: string, tokenID: string): Promise<number> {
  const snapshot = await pendingAlarmsQuery(deps, uid, tokenID, deps.now())
    .orderBy("fireAt", "asc")
    .limit(PENDING_ALARM_PAGE_SIZE)
    .get();
  await Promise.all(snapshot.docs.map((doc) => cancelAlarm(deps, uid, doc.id)));
  return snapshot.size;
}
