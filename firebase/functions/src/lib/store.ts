import type { DocumentData, DocumentReference, Firestore, QueryDocumentSnapshot, Transaction } from "firebase-admin/firestore";
import { GrpcStatus, Timestamp } from "firebase-admin/firestore";
import { hashApiToken, hashEquals } from "./apiToken.js";
import { effectivePlan, monthKey } from "./plan.js";
import {
  apiTokenSchema,
  collections,
  userSchema,
  type Device,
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

/** push を送れる登録済みの端末 */
export interface RegisteredDevice {
  /** 端末の識別子 (devices の文書の id) */
  deviceId: string;
  /** push の送り先の FCM トークン */
  fcmToken: string;
  /** 初めて登録した時刻。登録し直しても変わらない */
  createdAt: Timestamp;
}

/**
 * ユーザー uid の登録済みの全端末 (push を送れない端末を含む) の文書を登録順 (createdAt の昇順) で返す。
 * transaction を渡すと、その中の他の読み取りと同じ時点の端末を返し、null なら呼んだ時点の最新の端末を返す。
 * 一覧取得には必ず limit を付ける (.claude/rules/firestore-db-rules.md)
 */
export async function listDeviceDocs(
  firestore: Firestore,
  uid: string,
  transaction: Transaction | null,
): Promise<QueryDocumentSnapshot[]> {
  const query = userRef(firestore, uid)
    .collection(collections.devices)
    .orderBy("createdAt", "asc")
    .limit(MAX_DEVICES_PER_USER);
  return (await (transaction ? transaction.get(query) : query.get())).docs;
}

/**
 * 端末の文書 deviceDocs のうち push を送れるもの (FCM トークンを持つ端末) を、同じ順で返す。
 * FCM が登録されていないと返した端末 (fcmToken が null) は、アプリが登録し直すまで含めない
 */
export function sendableDevicesOf(deviceDocs: QueryDocumentSnapshot[]): RegisteredDevice[] {
  return deviceDocs.flatMap((doc) => {
    const fcmToken = doc.get("fcmToken");
    return typeof fcmToken === "string" && fcmToken.length > 0
      ? [{ deviceId: doc.id, fcmToken, createdAt: doc.get("createdAt") as Timestamp }]
      : [];
  });
}

/**
 * push を送れる端末 (sendableDevicesOf) を登録順 (createdAt の昇順) で返す。
 * transaction の扱いは listDeviceDocs と同じ。既定を null にするのは、多くの呼び出し元は、送る時点の最新の端末が分かればよいため
 */
export async function listDevices(
  firestore: Firestore,
  uid: string,
  transaction: Transaction | null = null,
): Promise<RegisteredDevice[]> {
  return sendableDevicesOf(await listDeviceDocs(firestore, uid, transaction));
}

/**
 * FCM が登録されていないと返したトークン (PushResult の unregisteredFCMTokens) の端末を、ユーザー uid の送り先から外す。
 * 端末の文書は残して fcmToken だけを null にし、アプリが登録し直した時に createdAt (登録順) が変わらないようにする。
 * 送った後に同じ端末がアプリから新しいトークンで登録し直していた時は変えない (読んだ文書の fcmToken が送った時のトークンのままで、
 * 読んだ後に書き換わっていない時だけ null にする)。既に外した端末と、文書が消えた端末には何もしない (冪等)
 */
export async function clearUnregisteredFCMTokens(
  firestore: Firestore,
  uid: string,
  devices: RegisteredDevice[],
  unregisteredFCMTokens: string[],
): Promise<void> {
  await Promise.all(
    devices
      .filter((device) => unregisteredFCMTokens.includes(device.fcmToken))
      .map(async (device) => {
        const deviceRef = userRef(firestore, uid).collection(collections.devices).doc(device.deviceId);
        const snapshot = await deviceRef.get();
        if (snapshot.get("fcmToken") !== device.fcmToken) {
          return;
        }
        // トランザクションにせず、読んだ時の更新時刻を条件に書く。失効では同じ端末へ送ったアラームを並列に取り消すため、
        // 同じ文書を読むトランザクションが重なって競合し、再試行しても通らないことがある
        // (https://firebase.google.com/docs/firestore/transaction-data-contention )
        await deviceRef
          .update({ fcmToken: null } satisfies Partial<Device>, { lastUpdateTime: snapshot.updateTime })
          .catch((error: unknown) => {
            // 読んだ後に、登録し直された・並列の取り消しが先に外した (FAILED_PRECONDITION)、文書が消された (NOT_FOUND) 時は、外すものが無い
            const code = (error as { code?: unknown }).code;
            if (code !== GrpcStatus.FAILED_PRECONDITION && code !== GrpcStatus.NOT_FOUND) {
              throw error;
            }
          });
      }),
  );
}
