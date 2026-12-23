import type { DocumentSnapshot, QueryDocumentSnapshot } from "firebase-admin/firestore";
import { Timestamp } from "firebase-admin/firestore";
import { FieldPath } from "firebase-admin/firestore";
import type { Message } from "firebase-admin/messaging";
import { collections, type AlarmStatus, type DeviceReport, type Plan } from "../schema/index.js";
import type { Deps } from "./deps.js";
import { planLimits } from "./plan.js";
import { alarmActionOf, buildAlarmMessage, type PushResult } from "./push.js";
import {
  clearUnregisteredFCMTokens,
  currentPlan,
  expiresAfter,
  listDevices,
  userRef,
  type RegisteredDevice,
} from "./store.js";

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
 * 登録の指示は、そのプランの配送先 (deliveryTargets) にだけ送る。
 * alarmExistedBefore が true (同じ id の文書が既にあった登録し直し) の時だけ、配送先から外れた端末へ同じ id の取り消しを送る。
 * 登録した時の配送先は記録していないため、前の登録の後に新しい端末を登録して配送先が入れ替わっても、
 * 前の配送先の端末に古い登録が残って前の時刻に鳴らないようにするため。
 * 初めての登録はどの端末にも届いていないため、外れた端末へは何も送らない
 * (取り消しの push は通知として表示されるため、無料プランで登録のたびに古い端末へ取り消しの通知が出るのを避ける)。
 * 取り消しの指示は、alarmlessDeviceIDs を除くすべての端末へ送る。
 * alarmlessDeviceIDs は、取り消すアラームが残っていない端末 (自分で取り消した端末と、取り消しの後に初めて登録した端末)。
 * 取り消しの指示だけを送らない。配送先は全端末から選ぶ (これらの端末を除いてから選ぶと、取り消しの直後に同じ id が登録し直された時に、
 * 配送先から外れた古い端末へ登録を送ってしまうため)
 */
export function devicePushesOf(
  devices: RegisteredDevice[],
  plan: Plan,
  push: AlarmPush,
  alarmlessDeviceIDs: string[],
  alarmExistedBefore: boolean,
): DevicePush[] {
  const targets = new Set(deliveryTargets(devices, plan));
  return devices
    .flatMap((device): DevicePush[] => {
      if (push.action === "cancel" || targets.has(device)) {
        return [{ device, alarm: push }];
      }
      return alarmExistedBefore ? [{ device, alarm: { ...push, action: "cancel", fireAt: null } }] : [];
    })
    .filter(({ device, alarm }) => !(alarm.action === "cancel" && alarmlessDeviceIDs.includes(device.deviceId)));
}

/** ユーザー uid の端末へアラームの指示 pushes を送る。失敗と届かない端末の扱いは sendToDevices と同じ */
export async function deliver(deps: Deps, uid: string, pushes: DevicePush[]): Promise<PushResult> {
  const mode = deps.pushDeliveryMode();
  return sendToDevices(
    deps,
    uid,
    pushes.map(({ device }) => device),
    pushes.map(({ device, alarm }) =>
      buildAlarmMessage({
        fcmToken: device.fcmToken,
        id: alarm.id,
        action: alarm.action,
        fireAt: alarm.fireAt,
        title: alarm.title,
        mode,
      }),
    ),
  );
}

/**
 * ユーザー uid の端末 devices へ messages (devices の端末宛て) を送り、FCM が登録されていないと返した端末を、アプリが登録し直すまで送り先から外す (clearUnregisteredFCMTokens)。
 * 外さないと、届かない端末へ送り続けるため。
 * 配送の失敗で登録そのものを失敗させると、呼び出し側が id を受け取れないまま再試行して二重登録になるため、
 * 例外は結果として持ち帰る
 */
export async function sendToDevices(
  deps: Deps,
  uid: string,
  devices: RegisteredDevice[],
  messages: Message[],
): Promise<PushResult> {
  const result = await deps.sendPush(messages).catch((error: unknown): PushResult => {
    console.error("push delivery failed", error);
    return {
      successCount: 0,
      failureCount: messages.length,
      errors: [error instanceof Error ? error.message : "unknown"],
      unregisteredFCMTokens: [],
    };
  });
  return {
    ...result,
    // 外せなくても配送の件数は変わらない。外し残した端末は次の配送でまた登録されていないと返り、その時に外す
    unregisteredFCMTokens: await clearUnregisteredFCMTokens(
      deps.firestore,
      uid,
      devices,
      result.unregisteredFCMTokens,
    ).catch((error: unknown): string[] => {
      console.error("failed to clear unregistered FCM tokens", error);
      return [];
    }),
  };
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
 * 登録と取り消しが同時に走った時に、端末へ古い方の指示だけが残るのを防ぐ。
 * devices は登録済みの全端末、alarmlessDeviceIDs は取り消すアラームが残っていない端末、alarmExistedBefore は
 * 最初の送信の前に同じ id の文書が既にあったか (devicePushesOf)。送り直しは、間に別の要求が同じ文書を書き換えた後の送信のため、
 * alarmExistedBefore を true として送る
 */
export async function deliverCurrentState(
  deps: Deps,
  uid: string,
  alarmID: string,
  devices: RegisteredDevice[],
  plan: Plan,
  state: AlarmState,
  alarmlessDeviceIDs: string[],
  alarmExistedBefore: boolean,
): Promise<{ state: AlarmState; delivery: PushResult }> {
  const delivery = await deliver(
    deps,
    uid,
    devicePushesOf(devices, plan, alarmPushOf(alarmID, state), alarmlessDeviceIDs, alarmExistedBefore),
  );
  const latest = await currentAlarmState(deps, uid, alarmID, state);
  if (
    latest.status === state.status &&
    latest.fireAt.getTime() === state.fireAt.getTime() &&
    latest.title === state.title &&
    latest.suppressedByQuietHours === state.suppressedByQuietHours
  ) {
    return { state, delivery };
  }
  return {
    state: latest,
    delivery: await deliver(deps, uid, devicePushesOf(devices, plan, alarmPushOf(alarmID, latest), alarmlessDeviceIDs, true)),
  };
}

/** アラームの登録・取り消しの API が返す本文 (docs/api.md の Alarm オブジェクト) */
export function alarmResponse(id: string, state: AlarmState, delivery: PushResult): Record<string, unknown> {
  return {
    id,
    status: state.status,
    fire_at: state.fireAt.toISOString(),
    title: state.title,
    suppressed_by_quiet_hours: state.suppressedByQuietHours,
    delivery: deliveryResponse(delivery),
  };
}

/** 端末への配送の結果。応答の本文の delivery にする */
export function deliveryResponse(delivery: PushResult): { success_count: number; failure_count: number } {
  return { success_count: delivery.successCount, failure_count: delivery.failureCount };
}

/** 配送結果を、アラームの delivery に保存する形にする */
function deliveryRecordOf(deps: Deps, delivery: PushResult) {
  return {
    sentAt: Timestamp.fromDate(deps.now()),
    successCount: delivery.successCount,
    failureCount: delivery.failureCount,
    errors: delivery.errors,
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
    .update({ delivery: deliveryRecordOf(deps, delivery) });
}

/**
 * 取り消しの push を送った結果 delivery で、どの端末にも届かなかったか。devices は、送る時点で push を送れた端末のうち、
 * 取り消しの時点で登録済みだったもの (registeredBy)。
 * 一部の端末にだけ届かなかった時は含めない。送り直しても届かない端末が 1 台あるだけで、取り消しをいつまでも未完了として数え続けないため。
 * 送れる端末が 1 台も無い時は届かなかったとみなす。FCM の登録が無効になった端末にアラームが残っていることがあり、
 * 登録し直された後に送り直せるようにするため (登録し直されるまでは countPendingAlarms が数えない)。
 * canceledOnDevice は、登録済みの端末で取り消したか。その端末では取り消しが済んでいるため、送る先が無い時と、
 * 送った端末がすべて FCM に登録されていないと返された時は完了とみなす。送っている間に新しいトークンで登録し直した端末は
 * delivery の unregisteredFCMTokens に含まれず (clearUnregisteredFCMTokens)、送り直せば届くため届かなかったとみなす
 */
export function cancelPushFailed(
  delivery: PushResult,
  devices: RegisteredDevice[],
  canceledOnDevice: boolean,
): boolean {
  return (
    delivery.successCount === 0 &&
    (canceledOnDevice
      ? delivery.failureCount > delivery.unregisteredFCMTokens.length
      : delivery.failureCount > 0 || devices.length === 0)
  );
}

/**
 * push を送れる端末 devices のうち、アラームを取り消した時刻 canceledAt に登録済みだったもの。
 * 取り消しの後に初めて登録した端末にはアラームが残っておらず、そこへ取り消しを送ると、覚えのない取り消しの通知が出る上に、
 * 届いたとみなして未達が下り、アラームが残っている端末へ送り直せなくなる
 */
function registeredBy(devices: RegisteredDevice[], canceledAt: Timestamp): RegisteredDevice[] {
  return devices.filter((device) => device.createdAt.toMillis() <= canceledAt.toMillis());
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
 * 送り直しでも、取り消しの後に初めて登録した端末へは送らない (registeredBy)。
 * reportingDeviceID は、その端末で取り消した時の端末。既定の null は外部の API とトークンの失効からの取り消しで、
 * 取り消した端末が無いため全端末へ送る。端末を指定した時は、その端末へは取り消しの push を送らず、登録済みの端末なら
 * 取り消しを反映済みとして deviceReports に記録する。記録は取り消しの確定と同じトランザクションで書き、
 * 取り消しの後に同じ id で登録し直された時に、新しい登録の報告を古い取り消しの記録で上書きしない。
 * expectedTokenID は、トークンの失効から取り消す時のそのトークン。取り消しを確定するトランザクションの中で、アラームを今登録している
 * トークン (tokenId) と比べ、別のトークンが同じ id で登録し直していたら取り消さずに null を返す。既定の null は
 * 外部の API とアプリからの id を指定した取り消しで、登録したトークンを問わずに取り消す。
 * resendOnly が true なら、取り消し済みのアラームへの push の送り直しだけを行い、取り消し済みでなければ (同じ id で登録し直された時を含む)
 * 取り消さずに null を返す。既定の false は、取り消し前のアラームも取り消す。
 * cancelPushPending は取り消しの確定と同時に立て、取り消しの push が届いたとみなせる時 (cancelPushFailed が false) に下ろす。
 * 一度下ろしたら、取り消し済みのアラームへの送り直しが届かなくても立て直さない。
 * 届かなかった時と、配送結果を書く前に処理が止まった時は立ったまま残り、
 * トークンの失効の送り直し (cancelPendingAlarms) と端末の登録し直し (resendPendingCancels) で送り直す。送っている途中のアラームも送り直しの対象と
 * 失効の確認の件数に入り、取り消しの push が 2 回届くことがあるが、取り消しは冪等で状態は取り消し済みに収まるため引き受ける。
 * 配送結果と cancelPushPending は、取り消した時の世代 (updatedAt) のままの時だけ書く (送っている間に登録し直された時は書かない)。
 * アラームが無ければ null を返す
 */
export async function cancelAlarm(
  deps: Deps,
  uid: string,
  alarmID: string,
  reportingDeviceID: string | null = null,
  expectedTokenID: string | null = null,
  resendOnly = false,
): Promise<CanceledAlarm | null> {
  const alarmRef = userRef(deps.firestore, uid).collection(collections.alarms).doc(alarmID);
  const now = deps.now();
  const canceled = await deps.firestore.runTransaction(async (transaction) => {
    const alarmSnapshot = await transaction.get(alarmRef);
    if (!alarmSnapshot.exists) {
      return null;
    }
    if (expectedTokenID !== null && alarmSnapshot.get("tokenId") !== expectedTokenID) {
      return null;
    }
    if (resendOnly && alarmSnapshot.get("status") !== "canceled") {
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
        // 配送結果を書くまでは取り消しが届いていないものとして扱う。この後の読み取りや送信の前に処理が止まっても、
        // トークンの失効の送り直し (cancelPendingAlarms) が取り消しを送り直せるようにする
        cancelPushPending: true,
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
    return {
      snapshot: alarmSnapshot,
      canceledOnDevice: reportsDevice,
      // 取り消した登録の世代。登録し直す・取り消すたびに updatedAt が変わるため、配送結果を書く時にこの値と比べる
      generation:
        alarmSnapshot.get("status") !== "canceled" ? Timestamp.fromDate(now) : (alarmSnapshot.get("updatedAt") as Timestamp),
    };
  });
  if (!canceled) {
    return null;
  }
  const { snapshot, canceledOnDevice, generation } = canceled;
  const state = await currentAlarmState(deps, uid, alarmID, {
    status: "canceled",
    fireAt: (snapshot.get("fireAt") as Timestamp).toDate(),
    title: (snapshot.get("title") as string | null) ?? null,
    suppressedByQuietHours: snapshot.get("suppressedByQuietHours") === true,
    deliveredToDevices: snapshot.get("deliveredToDevices") === true,
  });
  const devices = await listDevices(deps.firestore, uid);
  const devicesWhenCanceled = registeredBy(devices, generation);
  const delivered = await deliverCurrentState(
    deps,
    uid,
    alarmID,
    devices,
    await currentPlan(deps.firestore, uid, now),
    state,
    devices
      .filter((device) => device.deviceId === reportingDeviceID || !devicesWhenCanceled.includes(device))
      .map((device) => device.deviceId),
    // 取り消す文書は既にある
    true,
  );
  // 送っている間に同じ id で登録し直された (や、その後にまた取り消された) 時は、文書はもう別の世代のため、
  // この取り消しの配送結果で後の世代の delivery と cancelPushPending を上書きしない
  await deps.firestore.runTransaction(async (transaction) => {
    const current = await transaction.get(alarmRef);
    if (!current.exists || !(current.get("updatedAt") as Timestamp).isEqual(generation)) {
      return;
    }
    transaction.update(alarmRef, {
      delivery: deliveryRecordOf(deps, delivered.delivery),
      cancelPushPending:
        current.get("cancelPushPending") !== false &&
        cancelPushFailed(delivered.delivery, devicesWhenCanceled, canceledOnDevice),
    });
  });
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
 * トークン tokenID で登録して、まだ鳴る時刻を過ぎていないアラームのうち、端末から消えていない可能性があるものの問い合わせ 2 つ。
 * 1 つ目は取り消し前のアラーム。鳴らさない時間帯で端末へ届けていない登録も status は scheduled のため含む (時間帯が明けると鳴るため)。
 * 2 つ目は取り消したが、取り消しの未達が残っているアラーム (cancelPushPending。送っている途中と、どの端末にも届かなかったもの)。
 * 複合インデックス (tokenId, status, fireAt) と (tokenId, cancelPushPending, fireAt) を firestore.indexes.json に置く
 */
function pendingAlarmsQueries(deps: Deps, uid: string, tokenID: string, now: Date) {
  const alarms = userRef(deps.firestore, uid)
    .collection(collections.alarms)
    .where("tokenId", "==", tokenID)
    .where("fireAt", ">", Timestamp.fromDate(now));
  return [alarms.where("status", "==", "scheduled"), alarms.where("cancelPushPending", "==", true)];
}

/**
 * 取り消しの未達が残っているアラームの文書 docs のうち、push を送れる端末 devices へ送り直せるもの
 * (取り消した時に登録済みだった端末が devices にあるもの)。順序は変えない。
 * 時刻の比較をクエリに入れると新しい複合インデックスが要るため、読んだ後に絞り込む
 */
function resendableCancels(docs: QueryDocumentSnapshot[], devices: RegisteredDevice[]): QueryDocumentSnapshot[] {
  // 取り消し済みのアラームの updatedAt は、取り消した時刻
  return docs.filter((doc) => registeredBy(devices, doc.get("updatedAt") as Timestamp).length > 0);
}

/**
 * 取り消しの未達が残っているアラームを 1 回に読む最大の件数。Pro が 1 か月に登録できる件数で、
 * 取り消したアラームは 30 日で消えるため、鳴る時刻を過ぎたものを含めてもほぼ収まる
 */
const PENDING_CANCEL_READ_LIMIT = planLimits.pro.alarmsPerMonth;

/**
 * トークン tokenID で登録して、まだ鳴っていないアラームのうち、取り消していないものと、取り消しの未達が残っている (cancelPushPending) ものの数。
 * 送り直せる端末が無い取り消しの未達は数えない (resendableCancels)。数えると失効の画面のやり直しが終わらないため
 * (https://github.com/bannzai/Signalarm/issues/265 )。アラームが残っている端末が登録し直されれば、また数える
 */
export async function countPendingAlarms(deps: Deps, uid: string, tokenID: string): Promise<number> {
  const [scheduledQuery, cancelPushPendingQuery] = pendingAlarmsQueries(deps, uid, tokenID, deps.now());
  // 2 つの問い合わせと端末を同じ時点の読み取りにする。別々に読むと、間に取り消しが確定したアラームが
  // 取り消し前の問い合わせにも取り消しの未達の問い合わせにも出ない時や、間に端末が登録し直された時に、0 件と数えられる
  return deps.firestore.runTransaction(
    async (transaction) => {
      const [devices, scheduledCountSnapshot, cancelPushPendingSnapshot] = await Promise.all([
        listDevices(deps.firestore, uid, transaction),
        transaction.get(scheduledQuery.count()),
        transaction.get(cancelPushPendingQuery.limit(PENDING_CANCEL_READ_LIMIT)),
      ]);
      return scheduledCountSnapshot.data().count + resendableCancels(cancelPushPendingSnapshot.docs, devices).length;
    },
    { readOnly: true },
  );
}

/**
 * トークン tokenID で登録して、まだ鳴っていないアラームのうち取り消し前のものと取り消しの未達を送り直せるもの (pendingAlarmsQueries) を、取り消し前のものを先に、
 * それぞれ鳴る時刻の早い順に合わせて最大 PENDING_ALARM_PAGE_SIZE 件取り消し、端末へ取り消しの push を送る。対象にした件数を返す。
 * 取り消しの未達が無くなったアラームは問い合わせに出なくなるため、何度呼んでも残りだけを取り消す (冪等)。
 * 送り直せる端末が無い取り消しの未達は対象にせず (resendableCancels)、残ったままになる。
 * 取り消しを確定する時に、アラームを今登録しているトークンが tokenID であることを確かめる (cancelAlarm の expectedTokenID)
 */
export async function cancelPendingAlarms(deps: Deps, uid: string, tokenID: string): Promise<number> {
  const [scheduledQuery, cancelPushPendingQuery] = pendingAlarmsQueries(deps, uid, tokenID, deps.now());
  const scheduled = await scheduledQuery.orderBy("fireAt", "asc").limit(PENDING_ALARM_PAGE_SIZE).get();
  const docs = [
    ...scheduled.docs,
    ...(scheduled.size < PENDING_ALARM_PAGE_SIZE
      ? resendableCancels(
          (await cancelPushPendingQuery.orderBy("fireAt", "asc").limit(PENDING_CANCEL_READ_LIMIT).get()).docs,
          await listDevices(deps.firestore, uid),
        ).slice(0, PENDING_ALARM_PAGE_SIZE - scheduled.size)
      : []),
  ];
  await Promise.all(docs.map((doc) => cancelAlarm(deps, uid, doc.id, null, tokenID)));
  return docs.length;
}

/** アラームの文書 alarmSnapshot の鳴らす時刻 (fireAt)。1970-01-01 (UTC) からのミリ秒 */
function fireAtMillis(alarmSnapshot: DocumentSnapshot): number {
  return (alarmSnapshot.get("fireAt") as Timestamp).toMillis();
}

/**
 * ユーザー uid のアラームのうち、取り消しの未達が残っていて送り直せる端末があり (resendableCancels)、まだ鳴る時刻を過ぎていないものの
 * 取り消しの push を、鳴る時刻の早い順に最大 PENDING_ALARM_PAGE_SIZE 件送り直す。端末が登録された時に呼ぶ。
 * 送り直せる端末が無い間の失効は、残りを 0 件と数えてアプリのやり直しを終わらせる (countPendingAlarms) ため、ここで送り直さないと取り消しが届かない。
 * 届いたアラームは対象から外れるため、何度呼んでも残りだけを送り直す (冪等)
 */
export async function resendPendingCancels(deps: Deps, uid: string): Promise<void> {
  await Promise.all(
    resendableCancels(
      (
        await userRef(deps.firestore, uid)
          .collection(collections.alarms)
          .where("cancelPushPending", "==", true)
          .limit(PENDING_CANCEL_READ_LIMIT)
          .get()
      ).docs,
      await listDevices(deps.firestore, uid),
    )
      .filter((doc) => fireAtMillis(doc) > deps.now().getTime())
      .sort((a, b) => fireAtMillis(a) - fireAtMillis(b))
      .slice(0, PENDING_ALARM_PAGE_SIZE)
      .map((doc) => cancelAlarm(deps, uid, doc.id, null, null, true)),
  );
}
