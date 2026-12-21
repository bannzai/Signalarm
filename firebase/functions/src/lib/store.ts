import type { DocumentData, DocumentReference, Firestore } from "firebase-admin/firestore";
import { Timestamp } from "firebase-admin/firestore";
import { hashApiToken, hashEquals } from "./apiToken.js";
import { effectivePlan, monthKey } from "./plan.js";
import {
  apiTokenSchema,
  collections,
  userSchema,
  type Plan,
  type QuietHours,
  type User,
} from "../schema/index.js";

/** アラーム要求の保持期間。expiresAt を過ぎたものは Firestore の TTL ポリシーが削除する (ADR 0008) */
export const ALARM_RETENTION_DAYS = 30;

/** 1 ユーザーが登録できる端末数の上限。Pro の配送はここまでの全端末に行う (無料は planLimits.deliveryDevices で 1 台に絞る) */
export const MAX_DEVICES_PER_USER = 20;

export function userRef(firestore: Firestore, uid: string): DocumentReference<DocumentData> {
  return firestore.collection(collections.users).doc(uid);
}

/** アカウント削除の目印 (`deletedAccounts/{uid}`)。存在する間はそのユーザーのデータを作り直さない */
export function deletionMarkerRef(firestore: Firestore, uid: string): DocumentReference<DocumentData> {
  return firestore.collection(collections.deletedAccounts).doc(uid);
}

export function newUserDocument(now: Date): User {
  const timestamp = Timestamp.fromDate(now);
  return {
    plan: "free",
    monthlyUsage: { month: monthKey(now), scheduledAlarmCount: 0 },
    createdAt: timestamp,
    updatedAt: timestamp,
  };
}

/** 今この瞬間に適用するプラン。ユーザードキュメントが無ければ free (端末登録や課金より前に呼ばれた場合) */
export async function currentPlan(firestore: Firestore, uid: string, now: Date): Promise<Plan> {
  const snapshot = await userRef(firestore, uid).get();
  return snapshot.exists ? effectivePlan(userSchema.parse(snapshot.data()), now) : "free";
}

/** 基準時刻から保持期間が経過した時刻 */
export function expiresAfter(base: Date): Timestamp {
  return Timestamp.fromMillis(base.getTime() + ALARM_RETENTION_DAYS * 24 * 60 * 60 * 1000);
}

/**
 * 登録中のアラーム要求を削除してよくなる時刻。
 * 発火が保持期間より先のアラームでも、発火するまでは取り消せる必要があるため、発火時刻を基準に取る
 */
export function expiresAtOf(createdAt: Date, fireAt: Date): Timestamp {
  return expiresAfter(createdAt.getTime() >= fireAt.getTime() ? createdAt : fireAt);
}

export interface ResolvedApiToken {
  uid: string;
  tokenId: string;
  /** そのトークンの鳴らさない時間帯。未設定なら null */
  quietHours: QuietHours | null;
}

/**
 * 平文の API トークンから所有者を引く。
 * 保存しているのは SHA-256 のハッシュだけなので、ハッシュの一致で照合する
 */
export async function findUserByApiToken(
  firestore: Firestore,
  plainToken: string,
): Promise<ResolvedApiToken | null> {
  const hash = hashApiToken(plainToken);
  const snapshot = await firestore
    .collectionGroup(collections.apiTokens)
    .where("hash", "==", hash)
    .limit(2)
    .get();
  for (const doc of snapshot.docs) {
    const storedHash = doc.get("hash");
    if (typeof storedHash !== "string" || !hashEquals(storedHash, hash)) {
      continue;
    }
    if (doc.get("revokedAt") !== null) {
      continue;
    }
    const uid = doc.ref.parent.parent?.id;
    if (!uid) {
      continue;
    }
    return {
      uid,
      tokenId: doc.id,
      quietHours: apiTokenSchema.shape.quietHours.parse(doc.get("quietHours")) ?? null,
    };
  }
  return null;
}

export interface RegisteredDevice {
  deviceId: string;
  fcmToken: string;
}

/** 一覧取得には必ず limit を付ける (.claude/rules/firestore-db-rules.md) */
export async function listDevices(firestore: Firestore, uid: string): Promise<RegisteredDevice[]> {
  const snapshot = await userRef(firestore, uid)
    .collection(collections.devices)
    .orderBy("createdAt", "asc")
    .limit(MAX_DEVICES_PER_USER)
    .get();
  return snapshot.docs.flatMap((doc) => {
    const fcmToken = doc.get("fcmToken");
    return typeof fcmToken === "string" && fcmToken.length > 0
      ? [{ deviceId: doc.id, fcmToken }]
      : [];
  });
}

/**
 * FCM が登録されていないと返したトークン (PushResult の unregisteredFCMTokens) の端末を、ユーザー uid の devices から消し、
 * devices に残っていないことを確かめたトークン (消した端末と、既に消えていた端末のトークン) を返す。
 * 送った後に同じ端末がアプリから新しいトークンで登録し直していた時は消さず、そのトークンを返さない (読んだ文書の fcmToken が
 * 送った時のトークンのままで、読んだ後に書き換わっていない時だけ消す。新しいトークンへ送り直せば届くため)。
 * 消した端末も、アプリが次に起動して登録し直せば devices に戻る。既に消えている端末は何もしない (冪等)
 */
export async function removeUnregisteredDevices(
  firestore: Firestore,
  uid: string,
  devices: RegisteredDevice[],
  unregisteredFCMTokens: string[],
): Promise<string[]> {
  return (
    await Promise.all(
      devices
        .filter((device) => unregisteredFCMTokens.includes(device.fcmToken))
        .map(async (device): Promise<string[]> => {
          const deviceRef = userRef(firestore, uid).collection(collections.devices).doc(device.deviceId);
          const snapshot = await deviceRef.get();
          if (!snapshot.exists) {
            return [device.fcmToken];
          }
          if (snapshot.get("fcmToken") !== device.fcmToken) {
            return [];
          }
          // トランザクションにせず、読んだ時の更新時刻を条件に消す。失効では同じ端末へ送ったアラームを並列に取り消すため、
          // 同じ文書を読むトランザクションが重なって競合し、再試行しても通らないことがある
          // (https://firebase.google.com/docs/firestore/transaction-data-contention )。
          // 条件が外れた (読んだ後に登録し直された・先に消された) 時は読み直し、文書が無ければ消し終えたものとして返す
          return deviceRef
            .delete({ lastUpdateTime: snapshot.updateTime })
            .then(() => [device.fcmToken])
            .catch(async () => ((await deviceRef.get()).exists ? [] : [device.fcmToken]));
        }),
    )
  ).flat();
}
