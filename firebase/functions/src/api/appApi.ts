import express, { type Express, type NextFunction, type Request, type Response } from "express";
import {
  FieldPath,
  Timestamp,
  type DocumentData,
  type Query,
  type QueryDocumentSnapshot,
  type QuerySnapshot,
  type Transaction,
} from "firebase-admin/firestore";
import { logger } from "firebase-functions";
import { generateApiToken, parseBearerToken } from "../lib/apiToken.js";
import { requireAppCheck } from "../lib/appCheck.js";
import { CONTACT_INQUIRY_RETENTION_DAYS, formatContactInquirySlackText } from "../lib/contactInquiry.js";
import { createRateLimiter, type RateLimit } from "../lib/rateLimit.js";
import { contactInquirySlackChannel } from "../lib/slackChannel.js";
import type { Deps, VerifiedIdToken } from "../lib/deps.js";
import { ApiError, badRequestFromZod, errorHandler, notFoundHandler } from "../lib/errors.js";
import { alarmResponse, cancelAlarm, cancelPendingAlarms, countPendingAlarms, resendPendingCancels } from "../lib/alarmDelivery.js";
import { effectivePlan, monthKey, planLimits, scheduledAlarmCountInMonth } from "../lib/plan.js";
import { decodeCursor, encodeCursor, type ListCursor } from "../lib/cursor.js";
import {
  currentPlan,
  deletionMarkerRef,
  MAX_DEVICES_PER_USER,
  newUserDocument,
  userRef,
} from "../lib/store.js";
import {
  accountMergeFields,
  alarmHistoryLimitSchema,
  canonicalUuidSchema,
  cancelAlarmFromAppRequestSchema,
  collections,
  listCursorSchema,
  createApiTokenRequestSchema,
  createContactInquiryRequestSchema,
  mergeAnonymousAccountRequestSchema,
  registerDeviceRequestSchema,
  reportDeviceResultRequestSchema,
  revokeAPITokenQuerySchema,
  updateAPITokenRequestSchema,
  userSchema,
  type ContactInquiry,
  type DeviceReport,
  type QuietHours,
} from "../schema/index.js";

/**
 * アカウントごとのお問い合わせの送信の上限。人が書いて送るフォームで 1 時間に 5 件を超えることは無く、
 * それ以上は誤操作の連打か Slack への大量投稿の試みとみなす (インスタンス単位のため厳密な総量制限ではない)
 */
const CONTACT_INQUIRY_RATE_LIMIT: RateLimit = { limit: 5, windowMs: 60 * 60 * 1000 };

/** 匿名認証で発行された ID トークンの `firebase.sign_in_provider` (Firebase Auth の仕様値) */
const ANONYMOUS_SIGN_IN_PROVIDER = "anonymous";

/**
 * 削除処理中 (目印がある) アカウントのデータを作り直さない。
 * 削除前に発行された ID トークンで届いた書き込みが、掃除の後にドキュメントを復活させないよう、書き込みと同じトランザクションで判定する
 */
async function rejectIfAccountDeleted(transaction: Transaction, deps: Deps, uid: string): Promise<void> {
  const marker = await transaction.get(deletionMarkerRef(deps.firestore, uid));
  if (marker.exists) {
    throw new ApiError(410, "account_deleted", "The account has been deleted");
  }
}

function currentUid(res: Response): string {
  const uid = res.locals.uid;
  if (typeof uid !== "string") {
    throw new ApiError(401, "unauthenticated", "Missing credentials");
  }
  return uid;
}

interface Page {
  limit: number;
  cursor: ListCursor | null;
}

function parsePage(req: Request): Page {
  const parsedLimit = alarmHistoryLimitSchema.safeParse(req.query.limit ?? undefined);
  if (!parsedLimit.success) {
    throw badRequestFromZod(parsedLimit.error);
  }
  const parsedCursor = listCursorSchema.safeParse(req.query.cursor ?? undefined);
  if (!parsedCursor.success) {
    throw badRequestFromZod(parsedCursor.error);
  }
  if (!parsedCursor.data) {
    return { limit: parsedLimit.data, cursor: null };
  }
  const cursor = decodeCursor(parsedCursor.data);
  if (!cursor) {
    throw new ApiError(400, "invalid_argument", "cursor is malformed");
  }
  return { limit: parsedLimit.data, cursor };
}

/**
 * 作成日時の新しい順に 1 ページ分を取る。
 * cursor には並び順の値を持たせ、そのドキュメントが削除されていても続きを辿れるようにする
 */
async function paginate(
  collection: Query<DocumentData>,
  page: Page,
): Promise<QuerySnapshot<DocumentData>> {
  const ordered = collection.orderBy("createdAt", "desc").orderBy(FieldPath.documentId(), "desc");
  const positioned = page.cursor
    ? ordered.startAfter(page.cursor.createdAt, page.cursor.id)
    : ordered;
  return positioned.limit(page.limit).get();
}

function nextCursor(snapshot: QuerySnapshot<DocumentData>, limit: number): string | null {
  if (snapshot.size < limit) {
    return null;
  }
  const last = snapshot.docs[snapshot.size - 1];
  return encodeCursor({ createdAt: last.get("createdAt") as Timestamp, id: last.id });
}

/** API トークン 1 件の応答 (GET /v1/api-tokens の要素と PATCH /v1/api-tokens/{tokenId} の応答)。平文とハッシュは含めない */
function apiTokenItem(tokenID: string, apiTokenData: DocumentData): Record<string, unknown> {
  const quietHours = (apiTokenData.quietHours as QuietHours | null | undefined) ?? null;
  return {
    id: tokenID,
    name: apiTokenData.name,
    prefix: apiTokenData.prefix,
    created_at: (apiTokenData.createdAt as Timestamp).toDate().toISOString(),
    last_used_at: (apiTokenData.lastUsedAt as Timestamp | null | undefined)?.toDate().toISOString() ?? null,
    quiet_hours: quietHours && {
      start_minute: quietHours.startMinute,
      end_minute: quietHours.endMinute,
      time_zone: quietHours.timeZone,
    },
  };
}

function alarmHistoryItem(doc: QueryDocumentSnapshot<DocumentData>): Record<string, unknown> {
  const delivery = doc.get("delivery") as { successCount: number; failureCount: number };
  const deviceReports = (doc.get("deviceReports") as Record<string, DeviceReport> | undefined) ?? {};
  return {
    id: doc.id,
    status: doc.get("status"),
    title: doc.get("title"),
    fire_at: (doc.get("fireAt") as Timestamp).toDate().toISOString(),
    created_at: (doc.get("createdAt") as Timestamp).toDate().toISOString(),
    updated_at: (doc.get("updatedAt") as Timestamp).toDate().toISOString(),
    token_id: doc.get("tokenId"),
    suppressed_by_quiet_hours: doc.get("suppressedByQuietHours") === true,
    delivered_to_devices: doc.get("deliveredToDevices") === true,
    delivery: { success_count: delivery.successCount, failure_count: delivery.failureCount },
    // device_id の昇順に並べる (順序を安定させ、iOS 側の差分表示を予測可能にする)
    device_reports: Object.entries(deviceReports)
      .sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))
      .map(([deviceId, report]) => ({
        device_id: deviceId,
        action: report.action,
        result: report.result,
        error: report.error,
        occurred_at: (report.occurredAt as Timestamp).toDate().toISOString(),
      })),
  };
}

function authenticate(deps: Deps) {
  return async (req: Request, res: Response, next: NextFunction): Promise<void> => {
    const idToken = parseBearerToken(req.header("authorization"));
    if (!idToken) {
      next(new ApiError(401, "unauthenticated", "Authorization: Bearer <Firebase ID token> is required"));
      return;
    }
    let verified: VerifiedIdToken;
    try {
      verified = await deps.verifyIdToken(idToken);
    } catch {
      next(new ApiError(401, "unauthenticated", "Could not verify the ID token"));
      return;
    }
    res.locals.uid = verified.uid;
    res.locals.signInProvider = verified.signInProvider;
    next();
  };
}

/**
 * アプリ向け API。Firebase Auth の ID トークンで認証し、App Check で正規のアプリからの呼び出しに限る。
 * App Check の検証を ID トークンの検証より先に置き、アプリ以外からの呼び出しは認証まで進ませない
 */
export function createAppApi(deps: Deps): Express {
  const app = express();
  app.disable("x-powered-by");
  app.use(express.json({ limit: "32kb" }));
  app.use(requireAppCheck(deps));
  app.use(authenticate(deps));
  const contactInquiryLimiter = createRateLimiter({ ...CONTACT_INQUIRY_RATE_LIMIT, now: deps.now });

  // 端末の FCM トークンを登録する。同じ device_id への再登録で上書きする (冪等)
  app.post("/v1/devices", async (req, res) => {
    const parsed = registerDeviceRequestSchema.safeParse(req.body);
    if (!parsed.success) {
      throw badRequestFromZod(parsed.error);
    }
    const uid = currentUid(res);
    const now = deps.now();
    const userDocRef = userRef(deps.firestore, uid);
    const devicesRef = userDocRef.collection(collections.devices);
    const deviceRef = devicesRef.doc(parsed.data.device_id);

    await deps.firestore.runTransaction(async (transaction) => {
      await rejectIfAccountDeleted(transaction, deps, uid);
      const userSnapshot = await transaction.get(userDocRef);
      const deviceSnapshot = await transaction.get(deviceRef);
      // 無料プランでも 2 台目以降の登録は受け付ける (アプリが起動時に自動登録するため、拒否すると 2 台目で使えなく見える)。
      // Pro の配送は登録済みの全端末に行うため、取りこぼしが出ないよう配送で見る上限と同じ数で登録を止める
      if (!deviceSnapshot.exists) {
        const registered = await transaction.get(devicesRef.orderBy("createdAt", "asc").limit(MAX_DEVICES_PER_USER));
        if (registered.size >= MAX_DEVICES_PER_USER) {
          // FCM が登録されていないと返した端末は push を送れないため、上限に達していたら登録の古いものから場所を譲らせる
          const unregisteredDevice = registered.docs.find((doc) => doc.get("fcmToken") === null);
          if (!unregisteredDevice) {
            throw new ApiError(
              403,
              "device_limit_exceeded",
              `Up to ${MAX_DEVICES_PER_USER} devices can be registered`,
            );
          }
          transaction.delete(unregisteredDevice.ref);
        }
      }
      if (!userSnapshot.exists) {
        transaction.set(userDocRef, newUserDocument(now));
      }
      transaction.set(deviceRef, {
        fcmToken: parsed.data.fcm_token,
        platform: parsed.data.platform,
        createdAt: deviceSnapshot.exists ? deviceSnapshot.get("createdAt") : Timestamp.fromDate(now),
        updatedAt: Timestamp.fromDate(now),
      });
    });
    // 送り直せなくても登録は済んでいるため失敗にしない。未達の記録は残り、アプリの次の起動時の登録でまた送り直す
    await resendPendingCancels(deps, uid).catch((error: unknown) => {
      console.error("failed to resend pending cancels", error);
    });
    res.status(200).json({ device_id: parsed.data.device_id, platform: parsed.data.platform });
  });

  // 上限に達した時に、使わなくなった端末を見つけて消せるようにする
  app.get("/v1/devices", async (_req, res) => {
    const uid = currentUid(res);
    const snapshot = await userRef(deps.firestore, uid)
      .collection(collections.devices)
      .orderBy("createdAt", "asc")
      .limit(MAX_DEVICES_PER_USER)
      .get();
    res.status(200).json({
      // FCM が登録されていないと返した端末は、アプリが登録し直すまで登録済みの端末として見せない
      devices: snapshot.docs.filter((doc) => doc.get("fcmToken") !== null).map((doc) => ({
        device_id: doc.id,
        platform: doc.get("platform"),
        created_at: (doc.get("createdAt") as Timestamp).toDate().toISOString(),
        updated_at: (doc.get("updatedAt") as Timestamp).toDate().toISOString(),
      })),
    });
  });

  app.delete("/v1/devices/:deviceId", async (req, res) => {
    const uid = currentUid(res);
    await userRef(deps.firestore, uid)
      .collection(collections.devices)
      .doc(req.params.deviceId)
      .delete();
    res.status(204).send();
  });

  // 匿名ユーザーが既存の Apple アカウントでサインインした時に、匿名側の端末を呼び出し元 (Apple 側) へ移して匿名アカウントを消す。
  // Apple 側を正とし、API トークン・当月の利用数・プランは Apple 側のものを残す (無料枠をリセットしない)。
  // 統合元は ID トークンで本人であることを確かめ、匿名アカウントに限る (識別済みのアカウント同士を統合させない)。
  // 統合元が既に削除済みでも、移す端末が無いだけで同じ結果になる (冪等。応答が失われた後の再送を成功で終わらせる)
  app.post("/v1/account/merge", async (req, res) => {
    const parsed = mergeAnonymousAccountRequestSchema.safeParse(req.body);
    if (!parsed.success) {
      throw badRequestFromZod(parsed.error);
    }
    const uid = currentUid(res);
    if (res.locals.signInProvider === ANONYMOUS_SIGN_IN_PROVIDER) {
      throw new ApiError(403, "merge_target_anonymous", "The merge target must not be an anonymous account");
    }
    let anonymous: VerifiedIdToken;
    try {
      anonymous = await deps.verifyIdToken(parsed.data.anonymous_id_token);
    } catch {
      throw new ApiError(400, "invalid_anonymous_id_token", "Could not verify the ID token of the account to merge");
    }
    if (anonymous.signInProvider !== ANONYMOUS_SIGN_IN_PROVIDER) {
      throw new ApiError(400, "invalid_anonymous_id_token", "The account to merge must be anonymous");
    }
    if (anonymous.uid === uid) {
      throw new ApiError(400, "invalid_anonymous_id_token", "The account to merge is the same as the merge target");
    }
    // ID トークンの sign_in_provider は発行時点の値のため、発行後に Apple をリンクした uid のトークンも anonymous のまま通る。
    // 今もプロバイダがリンクされていないことを確かめ、識別済みのアカウントを統合元にさせない。
    // ユーザーが既に無い (前回の統合で削除済み) 時は、移す端末が無いだけなので続ける
    const anonymousProviderIds = await deps.authUserProviderIds(anonymous.uid);
    if (anonymousProviderIds !== null && anonymousProviderIds.length > 0) {
      throw new ApiError(400, "invalid_anonymous_id_token", "The account to merge must be anonymous");
    }
    const now = deps.now();
    const userDocRef = userRef(deps.firestore, uid);
    const devicesRef = userDocRef.collection(collections.devices);
    const anonymousDevicesRef = userRef(deps.firestore, anonymous.uid).collection(collections.devices);
    const accountMergeRef = deps.firestore.collection(collections.accountMerges).doc(anonymous.uid);

    const movedDevices = await deps.firestore.runTransaction(async (transaction) => {
      await rejectIfAccountDeleted(transaction, deps, uid);
      const userSnapshot = await transaction.get(userDocRef);
      const anonymousDevices = await transaction.get(
        anonymousDevicesRef.orderBy("createdAt", "asc").limit(MAX_DEVICES_PER_USER),
      );
      const registered = await transaction.get(devicesRef.orderBy("createdAt", "asc").limit(MAX_DEVICES_PER_USER));
      const registeredById = new Map(registered.docs.map((doc) => [doc.id, doc]));
      // 端末登録と同じ上限を超えて移さない。超えた分は移さずに匿名アカウントと一緒に消える
      // (匿名アカウントは端末ごとに作られるため、実際に移るのはサインインした端末の 1 台だけになる)
      let remaining = MAX_DEVICES_PER_USER - registered.size;
      // 送り先から外れた端末は push を送れないため移さない。アプリが登録し直した時に Apple 側へ登録される
      const movingDevices = anonymousDevices.docs.filter((doc) => doc.get("fcmToken") !== null);
      const movingDeviceIDs = new Set(movingDevices.map((doc) => doc.id));
      // 端末登録と同じく、上限に達していたら push を送れない端末に登録の古いものから場所を譲らせる。統合元から移す端末は上書きするため除く
      const replaceableDevices = registered.docs.filter(
        (doc) => doc.get("fcmToken") === null && !movingDeviceIDs.has(doc.id),
      );
      let moved = 0;
      for (const device of movingDevices) {
        const existing = registeredById.get(device.id);
        if (!existing) {
          if (remaining > 0) {
            remaining -= 1;
          } else {
            const replaceableDevice = replaceableDevices.shift();
            if (!replaceableDevice) {
              continue;
            }
            transaction.delete(replaceableDevice.ref);
          }
        } else if (
          existing.get("fcmToken") !== null &&
          (existing.get("updatedAt") as Timestamp).toMillis() >= (device.get("updatedAt") as Timestamp).toMillis()
        ) {
          // 同じ端末が Apple 側で登録し直した値の方が新しい (FCM トークンのローテーション後) なら上書きしない
          continue;
        }
        transaction.set(devicesRef.doc(device.id), {
          fcmToken: device.get("fcmToken"),
          platform: device.get("platform"),
          // 移した端末は今 Apple 側に登録した端末として扱う。無料プランの配送先は最後に登録した 1 台 (createdAt の降順の先頭) のため、
          // 2 台目の iPhone で Apple アカウントにサインインすると、その iPhone が配送先になる (機種変更の引き継ぎ)
          createdAt: existing ? existing.get("createdAt") : Timestamp.fromDate(now),
          updatedAt: Timestamp.fromDate(now),
        });
        moved += 1;
      }
      if (!userSnapshot.exists && moved > 0) {
        transaction.set(userDocRef, newUserDocument(now));
      }
      // 端末の移動と同じトランザクションで記録を置く。この後の匿名アカウントの削除が失敗し、アプリの送り直しに使う
      // 匿名の ID トークンが期限切れになっても、定期実行 (completePendingAccountMerges) が削除を完了させる
      transaction.set(accountMergeRef, {
        [accountMergeFields.targetUid]: uid,
        [accountMergeFields.mergedAt]: Timestamp.fromDate(now),
      });
      return moved;
    });
    // 届かなかった取り消しは、ここでは送り直さない。アプリは統合の後に続けて端末を登録し (AccountSession の registerDeviceAndLinkPurchases)、
    // その登録が送り直す。Apple 側のアラームが、取り消しの届いていない端末として同じ端末の id を持っている時だけ送り直しの対象になる
    await deps.deleteUserAccount(anonymous.uid);
    await accountMergeRef.delete();
    res.status(200).json({ moved_devices: movedDevices });
  });

  // API トークンを発行する。平文はここでしか返さない
  app.post("/v1/api-tokens", async (req, res) => {
    const parsed = createApiTokenRequestSchema.safeParse(req.body ?? {});
    if (!parsed.success) {
      throw badRequestFromZod(parsed.error);
    }
    const uid = currentUid(res);
    const now = deps.now();
    const userDocRef = userRef(deps.firestore, uid);
    const tokensRef = userDocRef.collection(collections.apiTokens);
    const generated = generateApiToken();
    const ref = tokensRef.doc();

    // 上限の判定と発行を同じトランザクションで行い、同時実行で上限を超えて発行されないようにする
    await deps.firestore.runTransaction(async (transaction) => {
      await rejectIfAccountDeleted(transaction, deps, uid);
      const userSnapshot = await transaction.get(userDocRef);
      const user = userSnapshot.exists ? userSchema.parse(userSnapshot.data()) : null;
      // pro は失効日時を過ぎていない間だけ (失効の webhook が遅れても上限を解除したままにしない)
      const plan = user ? effectivePlan(user, now) : "free";
      const limit = planLimits[plan].apiTokens;
      if (Number.isFinite(limit)) {
        const active = await transaction.get(
          tokensRef.where("revokedAt", "==", null).limit(limit),
        );
        if (active.size >= limit) {
          throw new ApiError(
            403,
            "plan_limit_exceeded",
            `The ${plan} plan allows up to ${limit} API tokens`,
          );
        }
      }
      if (!user) {
        transaction.set(userDocRef, newUserDocument(now));
      }
      transaction.set(ref, {
        name: parsed.data.name,
        hash: generated.hash,
        prefix: generated.prefix,
        createdAt: Timestamp.fromDate(now),
        lastUsedAt: null,
        revokedAt: null,
      });
    });

    res.status(201).json({
      id: ref.id,
      name: parsed.data.name,
      prefix: generated.prefix,
      // 平文を返すのは発行時の 1 度だけ
      token: generated.token,
      created_at: now.toISOString(),
    });
  });

  app.get("/v1/api-tokens", async (req, res) => {
    const page = parsePage(req);
    const uid = currentUid(res);
    const snapshot = await paginate(
      userRef(deps.firestore, uid).collection(collections.apiTokens).where("revokedAt", "==", null),
      page,
    );
    res.status(200).json({
      api_tokens: snapshot.docs.map((doc) => apiTokenItem(doc.id, doc.data())),
      next_cursor: nextCursor(snapshot, page.limit),
    });
  });

  // トークンの設定 (鳴らさない時間帯) を変える。同じ内容の再送は同じ結果になる (冪等)。失効済みのトークンは 404
  app.patch("/v1/api-tokens/:tokenId", async (req, res) => {
    const parsed = updateAPITokenRequestSchema.safeParse(req.body);
    if (!parsed.success) {
      throw badRequestFromZod(parsed.error);
    }
    const uid = currentUid(res);
    const ref = userRef(deps.firestore, uid)
      .collection(collections.apiTokens)
      .doc(req.params.tokenId);
    res.status(200).json(
      apiTokenItem(
        ref.id,
        await deps.firestore.runTransaction(async (transaction) => {
          await rejectIfAccountDeleted(transaction, deps, uid);
          const snapshot = await transaction.get(ref);
          if (!snapshot.exists || snapshot.get("revokedAt") !== null) {
            throw new ApiError(404, "not_found", "API token not found");
          }
          transaction.update(ref, { quietHours: parsed.data.quiet_hours });
          return { ...snapshot.data(), quietHours: parsed.data.quiet_hours };
        }),
      ),
    );
  });

  // 失効させる前の確認に使う、そのトークンで登録してまだ鳴っていないアラームのうち、取り消し前のものと
  // push を送れる端末のどれかに取り消しが届いていないものの合計と、取り消し前のものだけの数 (countPendingAlarms)。push を送れない端末にだけ届いていないものは、
  // その端末が登録し直されるまで数えない。失効済みのトークンでも数える
  // (失効だけが済んで取り消しが途中で止まった後に、残りを確かめられるようにする)
  app.get("/v1/api-tokens/:tokenId/pending-alarm-count", async (req, res) => {
    const uid = currentUid(res);
    const snapshot = await userRef(deps.firestore, uid)
      .collection(collections.apiTokens)
      .doc(req.params.tokenId)
      .get();
    if (!snapshot.exists) {
      throw new ApiError(404, "not_found", "API token not found");
    }
    res.status(200).json(await countPendingAlarms(deps, uid, snapshot.id));
  });

  // 失効させる。既に失効済みでも 204 を返す (冪等)。
  // cancel_alarms=true なら、そのトークンで登録してまだ鳴っていないアラームのうち取り消しが端末へ届いていないものも
  // 1 回の要求で最大 PENDING_ALARM_PAGE_SIZE 件取り消し、端末へ取り消しの push を送る (push を送れる端末のどれかに届いていない取り消しも、
  // 届いていない端末へ送り直す)。push を送れない端末へは、その端末が登録し直した時に送り直す (POST /v1/devices)。
  // 失効を先に確定させてから取り消す。アプリは pending-alarm-count で残りを確かめ、
  // 残っていれば同じ要求を送り直して続きを取り消す (失効済みのトークンに残ったアラームも取り消す)
  app.delete("/v1/api-tokens/:tokenId", async (req, res) => {
    const parsedQuery = revokeAPITokenQuerySchema.safeParse(req.query);
    if (!parsedQuery.success) {
      throw badRequestFromZod(parsedQuery.error);
    }
    const uid = currentUid(res);
    const ref = userRef(deps.firestore, uid)
      .collection(collections.apiTokens)
      .doc(req.params.tokenId);
    const snapshot = await ref.get();
    if (!snapshot.exists) {
      throw new ApiError(404, "not_found", "API token not found");
    }
    if (snapshot.get("revokedAt") === null) {
      await ref.update({ revokedAt: Timestamp.fromDate(deps.now()) });
    }
    if (parsedQuery.data.cancel_alarms) {
      await cancelPendingAlarms(deps, uid, ref.id);
    }
    res.status(204).send();
  });

  // 今月 (UTC) の登録数と、今のプランの月の上限。外部サービスからの登録が上限で断られていないかをアプリで確かめるために使う
  app.get("/v1/usage", async (_req, res) => {
    const now = deps.now();
    const snapshot = await userRef(deps.firestore, currentUid(res)).get();
    const user = snapshot.exists ? userSchema.parse(snapshot.data()) : null;
    const plan = user ? effectivePlan(user, now) : "free";
    const month = monthKey(now);
    res.status(200).json({
      plan,
      month,
      scheduled_alarm_count: user ? scheduledAlarmCountInMonth(user.monthlyUsage, month) : 0,
      alarms_per_month: planLimits[plan].alarmsPerMonth,
    });
  });

  app.get("/v1/alarms", async (req, res) => {
    const page = parsePage(req);
    const uid = currentUid(res);
    const plan = await currentPlan(deps.firestore, uid, deps.now());
    const limit = Math.min(page.limit, planLimits[plan].alarmHistory);
    // free は直近 N 件だけを見せる機能のため、cursor を受け取っても先頭ページに固定し、次のページも案内しない
    const resolvedPage: Page = plan === "free" ? { limit, cursor: null } : { limit, cursor: page.cursor };
    const snapshot = await paginate(
      userRef(deps.firestore, uid).collection(collections.alarms),
      resolvedPage,
    );
    res.status(200).json({
      alarms: snapshot.docs.map((doc) => alarmHistoryItem(doc)),
      next_cursor: plan === "free" ? null : nextCursor(snapshot, limit),
    });
  });

  // アプリの「アラームを取り消す」をサーバーの取り消しとして記録し、ほかの配送先の端末へ取り消しの push を送る。
  // 取り消した端末 (device_id) へは送らず、その端末が反映した結果として記録する (端末は AlarmKit から消し終えている)。
  // 取り消し済みでも同じ応答を返す (冪等)。サーバーが知らない id (開発者メニューのアラーム等) は 404
  app.post("/v1/alarms/:alarmId/cancel", async (req, res) => {
    const parsedID = canonicalUuidSchema.safeParse(req.params.alarmId);
    if (!parsedID.success) {
      throw badRequestFromZod(parsedID.error);
    }
    const parsedBody = cancelAlarmFromAppRequestSchema.safeParse(req.body ?? {});
    if (!parsedBody.success) {
      throw badRequestFromZod(parsedBody.error);
    }
    const alarmID = parsedID.data;
    const canceled = await cancelAlarm(deps, currentUid(res), alarmID, parsedBody.data.device_id ?? null);
    if (!canceled) {
      throw new ApiError(404, "alarm_not_found", "Alarm not found");
    }
    // 取り消した端末には push を送らないため、端末が後から届いた古い登録を捨てられるよう、push と同じ世代を応答で返す
    res.status(200).json({
      ...alarmResponse(alarmID, canceled.state, canceled.delivery),
      generation: canceled.state.generation.toDate().toISOString(),
    });
  });

  // 端末が push で届いた AlarmRequest を AlarmKit へ反映した結果を報告する。同じ device_id の再送は上書きになる (冪等)
  app.post("/v1/alarms/:alarmId/device-reports", async (req, res) => {
    const parsedId = canonicalUuidSchema.safeParse(req.params.alarmId);
    if (!parsedId.success) {
      throw badRequestFromZod(parsedId.error);
    }
    const parsedBody = reportDeviceResultRequestSchema.safeParse(req.body);
    if (!parsedBody.success) {
      throw badRequestFromZod(parsedBody.error);
    }
    const uid = currentUid(res);
    const alarmId = parsedId.data;
    const now = deps.now();
    const alarmRef = userRef(deps.firestore, uid).collection(collections.alarms).doc(alarmId);

    const deviceRef = userRef(deps.firestore, uid)
      .collection(collections.devices)
      .doc(parsedBody.data.device_id);

    await deps.firestore.runTransaction(async (transaction) => {
      await rejectIfAccountDeleted(transaction, deps, uid);
      const snapshot = await transaction.get(alarmRef);
      if (!snapshot.exists) {
        // 古いデプロイの appApi はこのエンドポイント自体が無く、notFoundHandler が code "not_found" の 404 を返す。
        // iOS 側はアラームが本当に無い 404 だけ報告を捨てられるよう、code で区別できるようにする
        throw new ApiError(404, "alarm_not_found", "Alarm not found");
      }
      // 任意の device_id で報告を書けると 1 つのアラーム文書に無制限にキーが増える (端末登録の上限を迂回する)ため、
      // 登録済みの端末からの報告だけ受け付ける
      const deviceSnapshot = await transaction.get(deviceRef);
      if (!deviceSnapshot.exists) {
        throw new ApiError(404, "device_not_found", "Device is not registered");
      }
      if (parsedBody.data.action === "schedule" && parsedBody.data.fire_at !== undefined) {
        // push payload の fire_at は toIso8601Seconds で秒までに丸めて配送し、端末もその値をそのまま返す。
        // 一方 fire_in で登録したアラームの Firestore 上の fireAt はミリ秒を持つため、秒単位に揃えてから比べる
        const registeredFireAtSeconds = Math.floor(
          (snapshot.get("fireAt") as Timestamp).toMillis() / 1000,
        );
        const reportedFireAtSeconds = Math.floor(parsedBody.data.fire_at.getTime() / 1000);
        if (registeredFireAtSeconds !== reportedFireAtSeconds) {
          // 同じ id で再スケジュールされた後に遅れて届いた、前の登録に対する報告を弾く。
          // 再スケジュール時に空にした deviceReports を古い内容で埋め直さないよう、何も書き込まない
          throw new ApiError(
            409,
            "alarm_revision_mismatch",
            "The reported fire time does not match the current schedule",
          );
        }
      }
      const deviceReports =
        (snapshot.get("deviceReports") as Record<string, DeviceReport> | undefined) ?? {};
      const existingReport = deviceReports[parsedBody.data.device_id];
      const occurredAt = Timestamp.fromDate(parsedBody.data.occurred_at);
      // 同じ登録に対する報告でも、再試行や並行送信で HTTP の到着順が入れ替わると後着が勝ってしまい、
      // 新しい失敗を古い成功で上書きし得るため、端末の時計 (occurredAt) で見て古い報告は捨てる。
      // occurredAt が同じ場合は上書きする (内容を変えて再送した場合の既存の挙動を維持する)
      if (existingReport && existingReport.occurredAt.toMillis() > occurredAt.toMillis()) {
        return;
      }
      const report: DeviceReport = {
        action: parsedBody.data.action,
        result: parsedBody.data.result,
        error: parsedBody.data.error ?? null,
        occurredAt,
        reportedAt: Timestamp.fromDate(now),
      };
      // device_id に "." が含まれても入れ子として解釈させないよう、文字列のドットパスではなく FieldPath のセグメントで書き込む
      transaction.update(alarmRef, new FieldPath("deviceReports", parsedBody.data.device_id), report);
    });

    res.status(200).json({ alarm_id: alarmId, device_id: parsedBody.data.device_id });
  });

  // お問い合わせフォームの送信。保存してから Slack へ通知する (bannzai/Focus のお問い合わせと同じ流れ)。
  // 通知に失敗しても問い合わせは保存済みのため 201 を返し、error ログから Firestore の文書を辿れるようにする。
  // 冪等にしない: 送信ごとに id を採番するため、応答を受け取れずに再送すると同じ内容が 2 件届く。
  // 人が書いて送るフォームで重複は目で見て判別でき、取りこぼしより重複の方が害が小さいため受け入れる
  app.post("/v1/contact-inquiries", async (req, res) => {
    const parsed = createContactInquiryRequestSchema.safeParse(req.body);
    if (!parsed.success) {
      throw badRequestFromZod(parsed.error);
    }
    const uid = currentUid(res);
    if (!contactInquiryLimiter.consume(uid)) {
      throw new ApiError(429, "rate_limited", "Too many inquiries. Wait a while and try again");
    }
    const now = deps.now();
    const ref = deps.firestore.collection(collections.contactInquiries).doc();
    const inquiry: ContactInquiry = {
      uid,
      inquiryType: parsed.data.inquiry_type,
      content: parsed.data.content,
      emailAddress: parsed.data.email_address,
      appVersion: parsed.data.app_version ?? null,
      createdAt: Timestamp.fromDate(now),
      expiresAt: Timestamp.fromMillis(now.getTime() + CONTACT_INQUIRY_RETENTION_DAYS * 24 * 60 * 60 * 1000),
    };
    // 削除前に発行された ID トークンで、削除後のアカウントから問い合わせを新しく保存・通知させない
    await deps.firestore.runTransaction(async (transaction) => {
      await rejectIfAccountDeleted(transaction, deps, uid);
      transaction.set(ref, inquiry);
    });
    try {
      await deps.postSlackMessage(
        contactInquirySlackChannel(parsed.data.test === true),
        formatContactInquirySlackText({ projectId: deps.projectId(), inquiryId: ref.id, ...inquiry }),
      );
    } catch (error) {
      logger.error("contact inquiry notification failed", { inquiryId: ref.id, error: String(error) });
    }
    res.status(201).json({ id: ref.id });
  });

  app.use(notFoundHandler);
  app.use(errorHandler);
  return app;
}
