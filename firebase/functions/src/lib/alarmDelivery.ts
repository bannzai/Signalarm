import type { DocumentSnapshot, Query } from "firebase-admin/firestore";
import { Timestamp } from "firebase-admin/firestore";
import { FieldPath } from "firebase-admin/firestore";
import type { Message } from "firebase-admin/messaging";
import { collections, type Alarm, type AlarmDelivery, type AlarmStatus, type DeviceReport, type Plan } from "../schema/index.js";
import type { Deps } from "./deps.js";
import { planLimits } from "./plan.js";
import { alarmActionOf, buildAlarmMessage, type PushResult } from "./push.js";
import {
  clearUnregisteredFCMTokens,
  currentPlan,
  expiresAfter,
  listDeviceDocs,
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
 * alarmlessDeviceIDs は、取り消しを送る必要の無い端末 (自分で取り消した端末・取り消しが既に届いた端末・取り消しの後に初めて登録した端末)。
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
        silent: alarm.silent,
        generation: alarm.generation,
        sound: alarm.sound,
        tokenID: alarm.tokenID,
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
      deliveredFCMTokens: [],
      unregisteredFCMTokens: [],
    };
  });
  // 外せなくても配送の結果は変わらない。外し残した端末は次の配送でまた登録されていないと返り、その時に外す
  await clearUnregisteredFCMTokens(deps.firestore, uid, devices, result.unregisteredFCMTokens).catch((error: unknown) => {
    console.error("failed to clear unregistered FCM tokens", error);
  });
  return result;
}

/** 端末へ送る指示を決めるのに要る、アラームの状態 */
export interface AlarmState {
  /** 登録済みか取り消し済みか (alarms の status) */
  status: AlarmStatus;
  /** 鳴らす時刻 (alarms の fireAt) */
  fireAt: Date;
  /** 外部サービスが送ったタイトル。送られていなければ null (alarms の title) */
  title: string | null;
  /** 音を鳴らさないアラームか (alarms の silent) */
  silent: boolean;
  /** 要求が指定した音の名前。指定が無ければ null (alarms の sound) */
  sound: string | null;
  /** 登録に使った API トークンの id (alarms の tokenId) */
  tokenID: string;
  /** 鳴らさない時間帯のため端末へ届けない登録か (alarms の suppressedByQuietHours) */
  suppressedByQuietHours: boolean;
  /** この id の登録を端末へ送ったことがあるか (alarms の deliveredToDevices)。抑止した登録に取り消しを送るかを決める */
  deliveredToDevices: boolean;
  /** この状態を書いた要求の世代 (alarms の generation)。内容の変わらない再送でも進む */
  generation: Timestamp;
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
  return snapshot.exists ? alarmStateOf(snapshot) : fallback;
}

/** アラームの文書 snapshot (存在するもの) の指示の世代。generation の無い既存の文書では updatedAt で代える */
function generationOf(snapshot: DocumentSnapshot): Timestamp {
  return (snapshot.get("generation") as Timestamp | undefined) ?? (snapshot.get("updatedAt") as Timestamp);
}

/** アラームの文書 snapshot (存在するもの) が表す、アラームの状態 */
function alarmStateOf(snapshot: DocumentSnapshot): AlarmState {
  return {
    status: snapshot.get("status") as AlarmStatus,
    fireAt: (snapshot.get("fireAt") as Timestamp).toDate(),
    title: (snapshot.get("title") as string | null) ?? null,
    silent: snapshot.get("silent") === true,
    sound: (snapshot.get("sound") as string | null | undefined) ?? null,
    tokenID: snapshot.get("tokenId") as string,
    suppressedByQuietHours: snapshot.get("suppressedByQuietHours") === true,
    deliveredToDevices: snapshot.get("deliveredToDevices") === true,
    generation: generationOf(snapshot),
  };
}

/** アラームの状態 a と b が、世代 (generation) を除いて同じ指示を表すか */
function hasSameContent(a: AlarmState, b: AlarmState): boolean {
  return (
    a.status === b.status &&
    a.fireAt.getTime() === b.fireAt.getTime() &&
    a.title === b.title &&
    a.silent === b.silent &&
    a.sound === b.sound &&
    a.tokenID === b.tokenID &&
    a.suppressedByQuietHours === b.suppressedByQuietHours
  );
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
  /** 音を鳴らさないアラームか */
  silent: boolean;
  /** この指示を決めた、アラームの状態の世代 (AlarmState の generation) */
  generation: Date;
  /** 要求が指定した音の名前。指定が無ければ null */
  sound: string | null;
  /** 登録に使った API トークンの id */
  tokenID: string;
}

/** 状態に対応する push の内容。取り消しの指示には発火時刻を載せない */
export function alarmPushOf(alarmID: string, state: AlarmState): AlarmPush {
  const action = alarmActionOf(state.status, state.suppressedByQuietHours);
  return {
    id: alarmID,
    action,
    fireAt: action === "cancel" ? null : state.fireAt,
    title: state.title,
    silent: state.silent,
    generation: state.generation.toDate(),
    sound: state.sound,
    tokenID: state.tokenID,
  };
}

/**
 * アラームの文書 alarmSnapshot を時刻 now に受けた要求が書き換える時の、新しい世代 (alarms の generation)。純粋関数。
 * 通常は now。書き換える前の世代が now 以上の時は、その 1 ミリ秒後にする。now は要求を受けた時刻のため、先に受けた要求が後に確定した時や
 * 同じミリ秒に続いた時に now のまま書くと、後に確定した指示を、端末が古い指示として捨てるか、新旧を比べられなくなる。
 * 文書を読んだのと同じトランザクションの中で書く。文書が無ければ now
 */
export function nextGeneration(alarmSnapshot: DocumentSnapshot, now: Date): Timestamp {
  return Timestamp.fromMillis(
    alarmSnapshot.exists
      ? Math.max(now.getTime(), generationOf(alarmSnapshot).toMillis() + 1)
      : now.getTime(),
  );
}

/** 最後に送った指示と、その配送結果 (`deliverUntilCurrent` の戻り値) */
export interface CurrentDelivery {
  /** 最後に送った指示を決めた、アラームの状態 */
  state: AlarmState;
  /** 最後に送った指示の配送結果 */
  delivery: PushResult;
  /** 最後に送った指示 */
  pushes: DevicePush[];
  /** 送っている間に別の要求が書き換えたため、送り直した前の指示。書き換えた要求の指示より後に端末へ届いていることがある */
  superseded: DevicePush[];
  /** 書き換えが続き、MAX_DELIVERY_ATTEMPTS 回で送り直しを打ち切ったか。true なら、最後に送った指示も書き換えた要求の指示より後に届いていることがある */
  reachedAttemptLimit: boolean;
}

/**
 * 1 つの要求で、アラームの状態が変わるたびに push を送り直す最大の回数 (最初の送信を含む)。
 * 別の要求が送信に 1 回重なると 2 回、2 回重なると 3 回送る。同じ id へ書き込みが続く間、要求が終わらなくなるのを防ぐため区切り、
 * 重なりは多くて数回とみて 5 にした。区切った時は、送った端末を未達に入れ、端末の登録し直しで今の指示を送り直す (pendingCancelAfterDelivery)
 */
export const MAX_DELIVERY_ATTEMPTS = 5;

/**
 * 状態 state から決めた指示 pushes を送り、送っている間に別の要求が文書を書き換えていたら (内容の変わらない再送を含む)、
 * resendPushes が書き換えた後の状態と、それまでに送った指示から決める指示を送り直す。文書が送った時の状態のままになるまで、MAX_DELIVERY_ATTEMPTS 回まで繰り返す。
 * 登録と取り消しが同時に走った時に、端末へ古い方の指示だけが残るのを防ぐ。文書が消えた時は送り直さない
 */
async function deliverUntilCurrent(
  deps: Deps,
  uid: string,
  alarmID: string,
  state: AlarmState,
  pushes: DevicePush[],
  resendPushes: (latest: AlarmState, superseded: DevicePush[]) => Promise<DevicePush[]>,
): Promise<CurrentDelivery> {
  let current: CurrentDelivery = {
    state,
    delivery: await deliver(deps, uid, pushes),
    pushes,
    superseded: [],
    reachedAttemptLimit: false,
  };
  for (let attempt = 1; ; attempt += 1) {
    const latest = await currentAlarmState(deps, uid, alarmID, current.state);
    if (latest.generation.isEqual(current.state.generation) && hasSameContent(latest, current.state)) {
      return current;
    }
    if (attempt >= MAX_DELIVERY_ATTEMPTS) {
      return { ...current, reachedAttemptLimit: true };
    }
    const superseded = [...current.superseded, ...current.pushes];
    const latestPushes = await resendPushes(latest, superseded);
    current = {
      state: latest,
      delivery: await deliver(deps, uid, latestPushes),
      pushes: latestPushes,
      superseded,
      reachedAttemptLimit: false,
    };
  }
}

/**
 * アラームの状態 state の指示を端末へ送り、送っている間に別の要求が文書を書き換えていたら、書き換えた後の指示を送り直す (deliverUntilCurrent)。
 * 送り直しの配送先は、間に変わった端末とプランを読み直して決める。
 * devices は最初の送信の時に登録済みの全端末、plan はその時のプラン、alarmlessDeviceIDs は取り消しを送る必要の無い端末、alarmExistedBefore は
 * 最初の送信の前に同じ id の文書が既にあったか (devicePushesOf)。送り直しは、間に別の要求が同じ文書を書き換えた後の送信のため、
 * alarmExistedBefore を true として送り、この要求が登録を送った端末には、alarmlessDeviceIDs にあっても取り消しを送る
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
): Promise<CurrentDelivery> {
  return deliverUntilCurrent(
    deps,
    uid,
    alarmID,
    state,
    devicePushesOf(devices, plan, alarmPushOf(alarmID, state), alarmlessDeviceIDs, alarmExistedBefore),
    async (latest, superseded) =>
      devicePushesOf(
        await listDevices(deps.firestore, uid),
        await currentPlan(deps.firestore, uid, deps.now()),
        alarmPushOf(alarmID, latest),
        alarmlessDeviceIDs.filter(
          (deviceID) => !superseded.some(({ device, alarm }) => alarm.action === "schedule" && device.deviceId === deviceID),
        ),
        true,
      ),
  );
}

/** アラームの登録・取り消しの API が返す本文 (docs/api.md の Alarm オブジェクト) */
export function alarmResponse(id: string, state: AlarmState, delivery: PushResult): Record<string, unknown> {
  return {
    id,
    status: state.status,
    fire_at: state.fireAt.toISOString(),
    title: state.title,
    silent: state.silent,
    sound: state.sound,
    suppressed_by_quiet_hours: state.suppressedByQuietHours,
    delivery: deliveryResponse(delivery),
  };
}

/** 端末への配送の結果。応答の本文の delivery にする */
export function deliveryResponse(delivery: PushResult): { success_count: number; failure_count: number } {
  return { success_count: delivery.successCount, failure_count: delivery.failureCount };
}

/** 最後に送った指示の配送結果 delivered を、アラームの delivery に保存する形にする */
function deliveryRecordOf(deps: Deps, { delivery, state }: CurrentDelivery): AlarmDelivery {
  return {
    sentAt: Timestamp.fromDate(deps.now()),
    successCount: delivery.successCount,
    failureCount: delivery.failureCount,
    errors: delivery.errors,
    generation: state.generation,
  };
}

/**
 * 登録の要求で最後に送った push の配送結果 delivered を、アラームの delivery に上書きで記録する (冪等)。
 * その後に別の要求が文書を書き換えていた時は、後の世代の配送結果を古い結果で上書きしないよう、delivery は書かない。
 * ただし、内容が同じまま世代だけが進み、文書の配送結果がこの登録より前のもの (配送結果の世代が送った状態の世代より前か、未配送で、その登録の世代が送った状態の世代以前) の時は書く。
 * 未配送の世代も比べるのは、別の内容への登録し直しを挟んで同じ内容に戻った時に、先の登録の結果を後の登録のものとして書かないため。
 * 端末の登録し直しでの送り直し (resendPendingPushesOfScheduledAlarm) は delivery を書かずに世代を進めるため、書かないと、
 * この登録の結果がどの要求からも記録されず、同じ内容の再送では前の配送結果が残る。
 * 取り消しの未達の記録 (pendingCancelAfterDelivery) も更新する。文書が無ければ例外を投げる
 */
export async function recordDelivery(deps: Deps, uid: string, alarmID: string, delivered: CurrentDelivery): Promise<void> {
  const alarmRef = userRef(deps.firestore, uid).collection(collections.alarms).doc(alarmID);
  await deps.firestore.runTransaction(async (transaction) => {
    const current = await transaction.get(alarmRef);
    if (!current.exists) {
      throw new Error(`alarm ${alarmID} was deleted before its delivery was recorded`);
    }
    const recorded = current.get("delivery") as AlarmDelivery;
    const recordedGeneration = recorded.generation ?? recorded.sentAt;
    const deliveredMillis = delivered.state.generation.toMillis();
    const isRecordedEarlier =
      recordedGeneration === null ||
      recordedGeneration.toMillis() < deliveredMillis ||
      (recorded.sentAt === null && recordedGeneration.toMillis() === deliveredMillis);
    const update = {
      ...(generationOf(current).isEqual(delivered.state.generation) ||
      (isRecordedEarlier && hasSameContent(alarmStateOf(current), delivered.state))
        ? { delivery: deliveryRecordOf(deps, delivered) }
        : {}),
      ...pendingCancelAfterDelivery(current, delivered),
    };
    if (Object.keys(update).length > 0) {
      transaction.update(alarmRef, update);
    }
  });
}

/** アラームの文書 alarmSnapshot の、取り消しの push が届いていない端末の id (alarms の cancelPushPendingDeviceIDs)。無ければ空 */
function pendingDeviceIDsOf(alarmSnapshot: DocumentSnapshot): string[] {
  return (alarmSnapshot.get("cancelPushPendingDeviceIDs") as string[] | undefined) ?? [];
}

/**
 * アラームの文書 alarmSnapshot の取り消しの未達の記録を、最後に送った指示の結果 delivered で更新する分。純粋関数。
 * 未達から外すのは、文書が最後に送った状態の世代 (generation。同じ内容の再送でも進む) のままの時だけにする。
 * その後に別の要求が登録し直した・取り消した時は、後の世代の未達を消さないよう、足す端末と時刻だけを更新し、無ければ空にする。
 * 送り直しを打ち切った時 (reachedAttemptLimit) は、どの指示が最後に届いたか分からないため、送った端末をすべて未達に足し、
 * 送った登録と今の登録のうち最も遅い鳴る時刻まで、今の指示を送り直す。
 * 指示が届いた端末は未達から外す。送り直す前にこの要求が登録を送った端末 (superseded) へ、最後に送った取り消しが届かなかった時は、
 * 書き換えた要求の取り消しが先に届いて未達から外れていても、その登録が端末に残り得るため未達に入れ、その登録の鳴る時刻までは送り直す。
 * 未達の端末が無くなれば、前の登録の鳴る時刻も消す (後の取り消しの未達と、解消した登録の時刻が組にならないようにするため)。
 * 時刻はアラームに 1 つで端末ごとには持たないため、一部の端末にだけ届いた時は、残った端末の登録より遅い時刻のまま残ることがある。
 * その間は、鳴り終わった端末へも取り消しを送り得る。早く打ち切って前の登録が鳴るより、余分な取り消しの通知の方が害が小さいため引き受ける
 */
function pendingCancelAfterDelivery(
  alarmSnapshot: DocumentSnapshot,
  { state, delivery, pushes, superseded, reachedAttemptLimit }: CurrentDelivery,
): Partial<Pick<Alarm, "cancelPushPendingDeviceIDs" | "cancelPushPendingFireAt">> {
  if (reachedAttemptLimit) {
    const sent = [...superseded, ...pushes];
    return {
      cancelPushPendingDeviceIDs: [
        ...new Set([...pendingDeviceIDsOf(alarmSnapshot), ...sent.map(({ device }) => device.deviceId)]),
      ],
      cancelPushPendingFireAt: Timestamp.fromMillis(
        Math.max(
          ...sent.flatMap(({ alarm }) => alarm.fireAt?.getTime() ?? []),
          (alarmSnapshot.get("fireAt") as Timestamp).toMillis(),
          // 0 は、記録した時刻が無い時に、ほかの時刻を選ぶための値
          (alarmSnapshot.get("cancelPushPendingFireAt") as Timestamp | null | undefined)?.toMillis() ?? 0,
        ),
      ),
    };
  }
  const isCurrentGeneration = generationOf(alarmSnapshot).isEqual(state.generation);
  const undelivered = pushes.filter(({ device }) => !delivery.deliveredFCMTokens.includes(device.fcmToken));
  const remaining = superseded.filter(
    ({ device, alarm }) =>
      alarm.fireAt !== null &&
      undelivered.some((push) => push.alarm.action === "cancel" && push.device.deviceId === device.deviceId),
  );
  if (!isCurrentGeneration && remaining.length === 0) {
    return {};
  }
  const pendingDeviceIDs = [
    ...new Set([
      ...pendingDeviceIDsOf(alarmSnapshot).filter(
        (deviceID) =>
          !isCurrentGeneration ||
          !pushes.some((push) => push.device.deviceId === deviceID && !undelivered.includes(push)),
      ),
      ...remaining.map(({ device }) => device.deviceId),
    ]),
  ];
  return {
    cancelPushPendingDeviceIDs: pendingDeviceIDs,
    ...(pendingDeviceIDs.length === 0 ? { cancelPushPendingFireAt: null } : {}),
    ...(remaining.length > 0
      ? {
          cancelPushPendingFireAt: Timestamp.fromMillis(
            Math.max(
              ...remaining.flatMap(({ alarm }) => alarm.fireAt?.getTime() ?? []),
              // 0 は、記録した時刻が無い時に、残り得る登録の時刻を選ぶための値
              (alarmSnapshot.get("cancelPushPendingFireAt") as Timestamp | null | undefined)?.toMillis() ?? 0,
            ),
          ),
        }
      : {}),
  };
}

/**
 * 既にあるアラーム alarmSnapshot を同じ id で登録し直す時に保存する、取り消しの未達の記録。
 * 登録し直しでは、鳴らさない時間帯に入る登録なら全端末へ、そうでなければ配送先 (deliveryTargets) から外れた端末へ取り消しを送る (devicePushesOf)。
 * その端末と、前の取り消しが届いていない端末を未達にする。新しい登録を送る配送先は、送り直しで新しい登録を消さないよう除く。
 * deviceIDs は登録済みの全端末の id (push を送れない端末を含む)、devices はそのうち push を送れる端末。
 * push を送れない端末を足すのは、どのプランでも取り消しを送る、鳴らさない時間帯に入る登録の時だけ。
 * deliveredToDevices が false (端末へ送ったことの無い抑止) なら、取り消す登録が端末に無いため未達は無い。
 * 前の登録の鳴る時刻は、既に記録した時刻と、alarmSnapshot の鳴る時刻の遅い方にする。ただし、alarmSnapshot が抑止した登録で、記録した時刻がある時は、
 * 抑止した登録は端末へ送っておらず残らないため、記録した時刻のままにする。
 * 抑止していない登録では、前から未達の端末にも送り直し (resendPushesOf) で今の登録が届いていることがあるため、届いていないとみなさず遅い方にする。
 * そのため、取り消しが届かないまま同じ内容を再送すると時刻が今の登録まで延び、前の登録が鳴り終わった後にも取り消しの通知を送り得る。前の登録が鳴るより害が小さいため引き受ける
 */
export function pendingCancelOnReschedule(
  alarmSnapshot: DocumentSnapshot,
  deviceIDs: string[],
  devices: RegisteredDevice[],
  plan: Plan,
  suppressedByQuietHours: boolean,
  deliveredToDevices: boolean,
): Pick<Alarm, "cancelPushPendingDeviceIDs" | "cancelPushPendingFireAt"> {
  const scheduleTargetIDs = suppressedByQuietHours ? [] : deliveryTargets(devices, plan).map((device) => device.deviceId);
  const pendingDeviceIDs = deliveredToDevices
    ? [
        ...new Set([
          ...(suppressedByQuietHours ? deviceIDs : devices.map((device) => device.deviceId)),
          ...pendingDeviceIDsOf(alarmSnapshot),
        ]),
      ].filter((deviceID) => !scheduleTargetIDs.includes(deviceID))
    : [];
  const previousFireAt = alarmSnapshot.get("fireAt") as Timestamp;
  const previousPendingFireAt = alarmSnapshot.get("cancelPushPendingFireAt") as Timestamp | null | undefined;
  return {
    cancelPushPendingDeviceIDs: pendingDeviceIDs,
    cancelPushPendingFireAt:
      pendingDeviceIDs.length === 0
        ? null
        : previousPendingFireAt &&
            (alarmSnapshot.get("suppressedByQuietHours") === true || previousPendingFireAt.toMillis() > previousFireAt.toMillis())
          ? previousPendingFireAt
          : previousFireAt,
  };
}

/** 取り消しを確定させて配送した結果 (`cancelAlarm` の戻り値) */
export interface CanceledAlarm {
  /** 取り消した後のアラームの状態 */
  state: AlarmState;
  /** 取り消しの push の配送結果 */
  delivery: PushResult;
}

/**
 * 登録済みのアラームを取り消し、登録済みの端末 (プランの配送先から外れた端末を含む) へ取り消しの push を送って配送結果を記録する。
 * 取り消し済みでも push を送り直す。何度呼んでも状態は取り消し済みに収束する。
 * 取り消しが届いていない端末は cancelPushPendingDeviceIDs に持つ。取り消しの確定と同時に、その時点で登録済みの全端末
 * (FCM が登録されていないと返して送り先から外れている端末を含み、取り消した端末を除く) を入れ、push が届いた端末から外す。
 * 登録し直した時の取り消しが届いていない端末 (pendingCancelOnReschedule) は、文書が消えていても引き継ぐ。
 * 届かなかった端末と、配送結果を書く前に処理が止まった時の端末は残り、トークンの失効の送り直し (cancelPendingAlarms) と
 * 端末の登録し直し (resendPendingCancels) で送り直す。送っている途中の端末にも取り消しの push が 2 回届くことがあるが、
 * 取り消しは冪等で状態は取り消し済みに収まるため引き受ける。
 * push は、送れる端末のうち届いていないものへ送る。それが無い時の再送 (送れない端末にだけ届いていない時を含む) では、取り消しを確定した時に登録済みだった
 * 端末 (cancelTargetDeviceIDs) へ送る (FCM が受け付けても、端末が受け取れないことがあるため)。
 * reportingDeviceID は、その端末で取り消した時の端末。既定の null は外部の API とトークンの失効からの取り消しで、
 * 取り消した端末が無いため、どの端末も未達の記録と送り先から除かない。端末を指定した時は、その端末へは取り消しの push を送らず、登録済みの端末なら
 * 取り消しを反映済みとして deviceReports に記録する。記録は取り消しの確定と同じトランザクションで書き、
 * 取り消しの後に同じ id で登録し直された時に、新しい登録の報告を古い取り消しの記録で上書きしない。
 * expectedTokenID は、トークンの失効から取り消す時のそのトークン。取り消しを確定するトランザクションの中で、アラームを今登録している
 * トークン (tokenId) と比べ、別のトークンが同じ id で登録し直していたら取り消さずに null を返す。既定の null は
 * 外部の API とアプリからの id を指定した取り消しで、登録したトークンを問わずに取り消す。
 * resendOnly が true なら、取り消し済みのアラームへの push の送り直しだけを行い、取り消し済みでなければ (同じ id で登録し直された時を含む)
 * 取り消さずに null を返す。push を送れる端末のうち届いていないものがもう無い時 (並行した送り直しが先に届けた時) も、送らずに null を返す。既定を false にするのは、端末の登録し直し (resendPendingCancels) 以外の呼び出し元
 * (外部の API・アプリ・トークンの失効) は、アラームを取り消すこと自体が目的のため。
 * 配送結果は、取り消した時の世代 (generation) のままの時だけ書く (送っている間に登録し直された時は書かない)。
 * 取り消しの未達の記録も更新する (pendingCancelAfterDelivery)。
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
    // 確定と同じトランザクションで読み、読んだ後に登録された端末を漏らさない
    const deviceDocs = await listDeviceDocs(deps.firestore, uid, transaction);
    const deviceIDs = deviceDocs.map((doc) => doc.id);
    const pendingDeviceIDs = (
      alarmSnapshot.get("status") !== "canceled"
        ? [...new Set([...deviceIDs, ...pendingDeviceIDsOf(alarmSnapshot)])]
        : pendingDeviceIDsOf(alarmSnapshot)
    ).filter((deviceID) => deviceID !== reportingDeviceID);
    // push を送れない端末 (fcmToken が null) と文書の無い端末は、未達のまま残すが送り先にはならない
    const sendablePendingDeviceIDs = pendingDeviceIDs.filter((deviceID) =>
      deviceDocs.some((doc) => doc.id === deviceID && doc.get("fcmToken") !== null),
    );
    if (resendOnly && sendablePendingDeviceIDs.length === 0) {
      return null;
    }
    // 取り消した登録の世代。登録し直す・取り消すたびに変わるため、配送結果を書く時にこの値と比べる
    const generation =
      alarmSnapshot.get("status") !== "canceled"
        ? nextGeneration(alarmSnapshot, now)
        : generationOf(alarmSnapshot);
    transaction.update(alarmRef, {
      cancelPushPendingDeviceIDs: pendingDeviceIDs,
      ...(pendingDeviceIDs.length === 0 ? { cancelPushPendingFireAt: null } : {}),
    });
    if (alarmSnapshot.get("status") !== "canceled") {
      transaction.update(alarmRef, {
        status: "canceled",
        cancelTargetDeviceIDs: deviceIDs,
        updatedAt: Timestamp.fromDate(now),
        generation,
        // 取り消したアラームを発火予定まで残す理由はないため、保持期間を取り消し時点から数え直す
        expiresAt: expiresAfter(now),
      });
    }
    // 報告の API と同じく、登録済みの端末の分だけを書く (任意の device_id でキーを増やさせない)
    if (reportingDeviceID !== null && deviceIDs.includes(reportingDeviceID)) {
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
      recipientDeviceIDs:
        sendablePendingDeviceIDs.length > 0
          ? sendablePendingDeviceIDs
          : alarmSnapshot.get("status") !== "canceled"
            ? deviceIDs
            : (alarmSnapshot.get("cancelTargetDeviceIDs") as string[] | undefined),
      generation,
    };
  });
  if (!canceled) {
    return null;
  }
  const { snapshot, recipientDeviceIDs, generation } = canceled;
  const state = await currentAlarmState(deps, uid, alarmID, {
    status: "canceled",
    fireAt: (snapshot.get("fireAt") as Timestamp).toDate(),
    title: (snapshot.get("title") as string | null) ?? null,
    silent: snapshot.get("silent") === true,
    sound: (snapshot.get("sound") as string | null | undefined) ?? null,
    tokenID: snapshot.get("tokenId") as string,
    suppressedByQuietHours: snapshot.get("suppressedByQuietHours") === true,
    deliveredToDevices: snapshot.get("deliveredToDevices") === true,
    generation,
  });
  const devices = await listDevices(deps.firestore, uid);
  const delivered = await deliverCurrentState(
    deps,
    uid,
    alarmID,
    devices,
    await currentPlan(deps.firestore, uid, now),
    state,
    devices
      .filter(
        (device) =>
          device.deviceId === reportingDeviceID ||
          (recipientDeviceIDs !== undefined && !recipientDeviceIDs.includes(device.deviceId)),
      )
      .map((device) => device.deviceId),
    // 取り消す文書は既にある
    true,
  );
  // 送っている間に同じ id で登録し直された (や、その後にまた取り消された) 時は、文書はもう別の世代のため、
  // この取り消しの配送結果で後の世代の delivery を上書きしない
  await deps.firestore.runTransaction(async (transaction) => {
    const current = await transaction.get(alarmRef);
    if (!current.exists) {
      return;
    }
    const update = {
      ...(delivered.state.generation.isEqual(generation) && generationOf(current).isEqual(generation)
        ? { delivery: deliveryRecordOf(deps, delivered) }
        : {}),
      ...pendingCancelAfterDelivery(current, delivered),
    };
    if (Object.keys(update).length > 0) {
      transaction.update(alarmRef, update);
    }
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
 * ユーザー uid がトークン tokenID で登録し、鳴る時刻が now より後の、取り消し前のアラームの問い合わせ。
 * 鳴らさない時間帯で端末へ届けていない登録も status は scheduled のため含む (時間帯が明けると鳴るため)。
 * 複合インデックス (tokenId, status, fireAt) を firestore.indexes.json に置く
 */
function scheduledAlarmsQuery(deps: Deps, uid: string, tokenID: string, now: Date): Query {
  return userRef(deps.firestore, uid)
    .collection(collections.alarms)
    .where("tokenId", "==", tokenID)
    .where("status", "==", "scheduled")
    .where("fireAt", ">", Timestamp.fromDate(now));
}

/**
 * ユーザー uid のアラームのうち、時刻 fireAtField が now より後で、push を送れる端末 devices のどれかに取り消しが届いていないものの問い合わせ
 * (送っている途中のものを含む)。取り消したものと、登録し直した時の取り消しが届いていないもの (status は scheduled) の両方を含む。
 * fireAtField は、アラームの今の鳴る時刻 (fireAt) か、端末に残り得る前の登録の鳴る時刻 (cancelPushPendingFireAt)。
 * push を送れない端末にだけ届いていないものは含まない。devices は 1 台以上 (空の一覧では問い合わせを作れない)。
 * 複合インデックスは、status で絞る fireAt の問い合わせの (cancelPushPendingDeviceIDs, status, fireAt) と、
 * (cancelPushPendingDeviceIDs, cancelPushPendingFireAt) を firestore.indexes.json に置く。array-contains-any に渡せる値は 30 個までで、端末の上限 (MAX_DEVICES_PER_USER) はそれより少ない
 * (https://firebase.google.com/docs/firestore/query-data/queries#array-contains-any )
 */
function pendingCancelsQuery(
  deps: Deps,
  uid: string,
  devices: RegisteredDevice[],
  fireAtField: "fireAt" | "cancelPushPendingFireAt",
  now: Date,
): Query {
  return userRef(deps.firestore, uid)
    .collection(collections.alarms)
    .where(
      "cancelPushPendingDeviceIDs",
      "array-contains-any",
      devices.map((device) => device.deviceId),
    )
    .where(fireAtField, ">", Timestamp.fromDate(now));
}

/**
 * トークン tokenID で登録し、鳴る時刻が now より後の、取り消し済みのアラームのうち、取り消しが届いていないもの (pendingCancelsQuery) の問い合わせ。
 * 登録し直した時の取り消しが届いていないものは、取り消し前のアラーム (scheduledAlarmsQuery) に入るため、二重に数えないよう除く。
 * 鳴る時刻 (fireAt) を過ぎたものは、前の登録がまだ鳴り得ても数えない。失効の残り件数は、まだ鳴っていないアラームの数を表すため。
 * それらの取り消しは、失効の後も端末の登録し直し (resendPendingCancels) で送り直す
 */
function canceledPendingCancelsQuery(
  deps: Deps,
  uid: string,
  devices: RegisteredDevice[],
  tokenID: string,
  now: Date,
): Query {
  return pendingCancelsQuery(deps, uid, devices, "fireAt", now)
    .where("tokenId", "==", tokenID)
    .where("status", "==", "canceled");
}

/**
 * トークン tokenID で登録して、まだ鳴っていないアラームのうち、取り消していないものと、push を送れる端末のどれかに取り消しが
 * 届いていないもの (canceledPendingCancelsQuery) の数を pending_alarm_count に、そのうち取り消していないものだけの数を scheduled_alarm_count に入れて返す。
 * 取り消しが届かない間は、取り消しを確定させても合計は変わらず、取り消していないものの数だけが減る。
 * push を送れない端末にだけ届いていない取り消しは数えない。数えると失効の画面のやり直しが終わらないため
 * (https://github.com/bannzai/Signalarm/issues/265 )。その端末が登録し直されれば、また数える
 */
export async function countPendingAlarms(
  deps: Deps,
  uid: string,
  tokenID: string,
): Promise<{ pending_alarm_count: number; scheduled_alarm_count: number }> {
  const now = deps.now();
  // 2 つの問い合わせと端末を同じ時点の読み取りにする。別々に読むと、間に取り消しが確定したアラームが
  // 取り消し前の問い合わせにも取り消しの未達の問い合わせにも出ない時や、間に端末が登録し直された時に、0 件と数えられる
  return deps.firestore.runTransaction(
    async (transaction) => {
      const devices = await listDevices(deps.firestore, uid, transaction);
      const [scheduledAlarmCount, ...pendingCancelCounts] = await Promise.all(
        [
          scheduledAlarmsQuery(deps, uid, tokenID, now),
          ...(devices.length > 0
            ? [canceledPendingCancelsQuery(deps, uid, devices, tokenID, now)]
            : []),
        ].map(async (query) => (await transaction.get(query.count())).data().count),
      );
      return {
        pending_alarm_count: pendingCancelCounts.reduce((total, count) => total + count, scheduledAlarmCount),
        scheduled_alarm_count: scheduledAlarmCount,
      };
    },
    { readOnly: true },
  );
}

/**
 * トークン tokenID で登録して、まだ鳴っていないアラームのうち、取り消し前のものと、push を送れる端末のどれかに取り消しが届いていないもの
 * (canceledPendingCancelsQuery) を、取り消し前のものを先に、それぞれ鳴る時刻の早い順に合わせて最大 PENDING_ALARM_PAGE_SIZE 件取り消し、
 * 端末へ取り消しの push を送る。対象にした件数を返す。
 * 取り消しが届いたアラームは問い合わせに出なくなるため、何度呼んでも残りだけを取り消す (冪等)。
 * push を送れない端末にだけ届いていない取り消しは対象にせず、残ったままになる。
 * 取り消しを確定する時に、アラームを今登録しているトークンが tokenID であることを確かめる (cancelAlarm の expectedTokenID)
 */
export async function cancelPendingAlarms(deps: Deps, uid: string, tokenID: string): Promise<number> {
  const now = deps.now();
  const scheduled = await scheduledAlarmsQuery(deps, uid, tokenID, now)
    .orderBy("fireAt", "asc")
    .limit(PENDING_ALARM_PAGE_SIZE)
    .get();
  const devices = await listDevices(deps.firestore, uid);
  const docs = [
    ...scheduled.docs,
    ...(scheduled.size < PENDING_ALARM_PAGE_SIZE && devices.length > 0
      ? (
          await canceledPendingCancelsQuery(deps, uid, devices, tokenID, now)
            .orderBy("fireAt", "asc")
            .limit(PENDING_ALARM_PAGE_SIZE - scheduled.size)
            .get()
        ).docs
      : []),
  ];
  await Promise.all(docs.map((doc) => cancelAlarm(deps, uid, doc.id, null, tokenID)));
  return docs.length;
}

/**
 * 取り消しが未達の端末 recipients へ送り直す指示を、アラーム alarmID の状態 state から決める。純粋関数。
 * devices は push を送れる全端末、plan は今のプラン。登録し直した後の端末の増減やプランの変更で配送先になった端末へは、
 * 有効な登録を取り消さないよう、取り消しではなく今の登録を送る。鳴る時刻が now を過ぎた登録は、どの端末へも送らず取り消す
 */
function resendPushesOf(
  alarmID: string,
  state: AlarmState,
  devices: RegisteredDevice[],
  plan: Plan,
  recipients: RegisteredDevice[],
  now: Date,
): DevicePush[] {
  const push = alarmPushOf(alarmID, state);
  return devicePushesOf(
    devices,
    plan,
    push.fireAt !== null && push.fireAt.getTime() <= now.getTime() ? { ...push, action: "cancel", fireAt: null } : push,
    [],
    true,
  ).filter(({ device }) => recipients.some((recipient) => recipient.deviceId === device.deviceId));
}

/**
 * 登録し直した時の取り消しの push が届いていない、取り消し前のアラームの文書 snapshot について、届いていない端末のうち push を送れるものへ
 * 今の指示 (resendPushesOf) を送り、届いた端末を未達の記録から外す。アラーム自体は取り消さない。
 * devices は push を送れる全端末、plan は今のプラン。
 * delivery は書かない (配送先への登録の結果を、別の端末への送り直しの結果で上書きしないため)。
 * 前に取り消しを送った端末へ今の登録を送ることがあるため、送る前に世代 (generation) を進め、遅れて届いた前の取り消しを端末が古い指示として捨てられるようにする。
 * 送っている間に別の要求がアラームを書き換えた時は、その要求の登録を後から届いた取り消しで消さないよう、書き換えた後の指示を同じ端末へ送る (deliverUntilCurrent)。
 * 何度送っても端末の状態は同じになる (冪等)
 */
async function resendPendingPushesOfScheduledAlarm(
  deps: Deps,
  uid: string,
  snapshot: DocumentSnapshot,
  devices: RegisteredDevice[],
  plan: Plan,
): Promise<void> {
  const recipients = devices.filter((device) => pendingDeviceIDsOf(snapshot).includes(device.deviceId));
  const state = await deps.firestore.runTransaction(async (transaction) => {
    const current = await transaction.get(snapshot.ref);
    // 読んだ後に消された・取り消された・登録し直された時は進めない。送った後の読み直し (deliverUntilCurrent) が今の指示を送る
    if (!current.exists || !generationOf(current).isEqual(generationOf(snapshot))) {
      return alarmStateOf(snapshot);
    }
    const now = deps.now();
    const generation = nextGeneration(current, now);
    transaction.update(snapshot.ref, { updatedAt: Timestamp.fromDate(now), generation });
    return { ...alarmStateOf(snapshot), generation };
  });
  const delivered = await deliverUntilCurrent(
    deps,
    uid,
    snapshot.id,
    state,
    resendPushesOf(snapshot.id, state, devices, plan, recipients, deps.now()),
    // 送っている間に端末が増減すると配送先も変わるため、端末とプランを読み直して決める
    async (latest) =>
      resendPushesOf(
        snapshot.id,
        latest,
        await listDevices(deps.firestore, uid),
        await currentPlan(deps.firestore, uid, deps.now()),
        recipients,
        deps.now(),
      ),
  );
  await deps.firestore.runTransaction(async (transaction) => {
    const current = await transaction.get(snapshot.ref);
    const update = current.exists ? pendingCancelAfterDelivery(current, delivered) : {};
    if (Object.keys(update).length > 0) {
      transaction.update(snapshot.ref, update);
    }
  });
}

/**
 * ユーザー uid のアラームのうち、push を送れる端末のどれかに取り消しが届いていないもの (pendingCancelsQuery) の push を送り直す。
 * 対象は、取り消し済みで鳴る時刻 (fireAt) がまだ来ていないものと、端末に残り得る前の登録の鳴る時刻 (cancelPushPendingFireAt) がまだ来ていないもの。
 * 前の登録より早い時刻へ登録し直すと、今の鳴る時刻を過ぎた後にも前の登録が鳴り得るため、後者は今の鳴る時刻を問わない。
 * 取り消し前のアラームは後者だけで選び、前の登録が鳴り終わった後に取り消しの通知を出さない。
 * 送り先は、アラームを読んだ後に読み直した端末とプランで決める。先に読んだ端末で決めると、間に端末の登録と登録し直しが確定した時に、
 * 配送先から外れた端末へ登録を送って未達から外してしまう。アラームを読んだ後の登録し直しは世代 (generation) の違いで分かる。
 * それぞれ早い順に最大 PENDING_ALARM_PAGE_SIZE 件ずつ送る。端末が登録された時に呼ぶ。
 * push を送れない端末にだけ届いていない間の失効は、残りを 0 件と数えてアプリのやり直しを終わらせる (countPendingAlarms) ため、
 * ここで送り直さないと取り消しが届かない。届いたアラームは対象から外れるため、何度呼んでも残りだけを送り直す (冪等)
 */
export async function resendPendingCancels(deps: Deps, uid: string): Promise<void> {
  const devicesBeforeQuery = await listDevices(deps.firestore, uid);
  if (devicesBeforeQuery.length === 0) {
    return;
  }
  const now = deps.now();
  // 両方の問い合わせに出るアラームへ 2 回送らないよう、id で 1 つにまとめる
  const pendingAlarms = new Map(
    (
      await Promise.all([
        pendingCancelsQuery(deps, uid, devicesBeforeQuery, "fireAt", now)
          .where("status", "==", "canceled")
          .orderBy("fireAt", "asc")
          .limit(PENDING_ALARM_PAGE_SIZE)
          .get(),
        pendingCancelsQuery(deps, uid, devicesBeforeQuery, "cancelPushPendingFireAt", now)
          .orderBy("cancelPushPendingFireAt", "asc")
          .limit(PENDING_ALARM_PAGE_SIZE)
          .get(),
      ])
    )
      .flatMap((snapshot) => snapshot.docs)
      .map((doc) => [doc.id, doc]),
  );
  if (pendingAlarms.size === 0) {
    return;
  }
  const devices = await listDevices(deps.firestore, uid);
  const plan = await currentPlan(deps.firestore, uid, now);
  await Promise.all(
    [...pendingAlarms.values()].map((doc) =>
      doc.get("status") === "canceled"
        ? cancelAlarm(deps, uid, doc.id, null, null, true)
        : resendPendingPushesOfScheduledAlarm(deps, uid, doc, devices, plan),
    ),
  );
}
