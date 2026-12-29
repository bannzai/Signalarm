import { randomUUID } from "node:crypto";
import express, { type Express, type NextFunction, type Request, type Response } from "express";
import { Timestamp, type DocumentReference, type Transaction } from "firebase-admin/firestore";
import { hashApiToken, isApiTokenFormat, parseBearerToken } from "../lib/apiToken.js";
import type { Deps } from "../lib/deps.js";
import { ApiError, badRequestFromZod, errorHandler, notFoundHandler } from "../lib/errors.js";
import {
  alarmResponse,
  cancelAlarm,
  currentAlarmState,
  deliverCurrentState,
  deliveryTargets,
  deliveryResponse,
  nextGeneration,
  pendingCancelOnReschedule,
  recordDelivery,
  sendToDevices,
} from "../lib/alarmDelivery.js";
import { effectivePlan, monthKey, planLimits, scheduledAlarmCountInMonth } from "../lib/plan.js";
import { buildMonthlyLimitNoticeMessage, buildNotificationOnlyMessage } from "../lib/push.js";
import { isInQuietHours } from "../lib/quietHours.js";
import { createRateLimiter, createRecentKeys, type RateLimit } from "../lib/rateLimit.js";
import {
  currentPlan,
  expiresAtOf,
  findUserByApiToken,
  listDeviceDocs,
  listDevices,
  sendableDevicesOf,
  userRef,
  type RegisteredDevice,
  type ResolvedApiToken,
} from "../lib/store.js";
import {
  canonicalUuidSchema,
  collections,
  createAlarmRequestSchema,
  userSchema,
  type Alarm,
  type Plan,
  type User,
} from "../schema/index.js";

/**
 * 認証前に通る分の上限 (Function インスタンスあたり)。
 * 呼び出し元 IP は X-Forwarded-For を詐称できるため、認証前はキーを持たせずインスタンス単位で数える
 */
export const EXTERNAL_GLOBAL_RATE_LIMIT: RateLimit = { limit: 600, windowMs: 60_000 };
/** 認証後の上限。詐称できない API トークン単位で数え、正規の呼び出し元同士が影響し合わないようにする */
export const EXTERNAL_TOKEN_RATE_LIMIT: RateLimit = { limit: 60, windowMs: 60_000 };

/**
 * fire_at に指定できる先の限界。
 * アラーム要求は発火 + 30 日まで残るため、際限なく先を許すと記録が残り続ける。
 * Firestore の Timestamp の上限 (西暦 9999 年) を超える値で内部エラーになるのも防ぐ
 */
export const MAX_FIRE_AT_AHEAD_DAYS = 365;
/**
 * fire_at に必要な最小のリードタイム。
 * 受け付けてから端末に届くまでに Firestore の書き込みと FCM / APNs の配送 (数秒) が挟まり、
 * 届いた時点で過去の日時は AlarmKit が受け付けないため、その分の余裕を要求する
 */
export const MIN_FIRE_AT_LEAD_SECONDS = 30;
const MIN_FIRE_AT_LEAD_MS = MIN_FIRE_AT_LEAD_SECONDS * 1000;
const MAX_FIRE_AT_AHEAD_MS = MAX_FIRE_AT_AHEAD_DAYS * 24 * 60 * 60 * 1000;

export interface ExternalApiOptions {
  globalRateLimit?: RateLimit;
  tokenRateLimit?: RateLimit;
}

function currentCaller(res: Response): ResolvedApiToken {
  const caller = res.locals.caller as ResolvedApiToken | undefined;
  if (!caller) {
    throw new ApiError(401, "unauthenticated", "Missing credentials");
  }
  return caller;
}

function tooManyRequests(): ApiError {
  return new ApiError(429, "rate_limited", "Too many requests. Wait a while and try again");
}

/**
 * 実在が確認できたトークンを覚えておく時間と件数。
 * 認証そのものは毎回 Firestore で行うため、失効は即座に効く。ここで覚えるのはレート制限の枠の振り分けだけ
 */
const KNOWN_TOKEN_TTL_MS = 10 * 60 * 1000;
const KNOWN_TOKEN_MAX_KEYS = 1_000;

function authenticate(deps: Deps, options: Required<ExternalApiOptions>) {
  const unknownTokenLimiter = createRateLimiter({ ...options.globalRateLimit, now: deps.now });
  const tokenLimiter = createRateLimiter({ ...options.tokenRateLimit, now: deps.now });
  const knownTokens = createRecentKeys({
    now: deps.now,
    ttlMs: KNOWN_TOKEN_TTL_MS,
    maxKeys: KNOWN_TOKEN_MAX_KEYS,
  });

  return async (req: Request, res: Response, next: NextFunction): Promise<void> => {
    const plainToken = parseBearerToken(req.header("authorization"));
    // 形式が違うトークンは Firestore を引かずに弾く (認証前の読み取りを増やさない)
    if (!plainToken || !isApiTokenFormat(plainToken)) {
      next(new ApiError(401, "unauthenticated", "Authorization: Bearer <API token> is required"));
      return;
    }
    // 実在が未確認のトークンだけを共有の枠で数える。既知のトークンの呼び出しが、
    // でたらめなトークンの大量送信で 429 になるのを避ける
    const tokenHash = hashApiToken(plainToken);
    if (!knownTokens.has(tokenHash) && !unknownTokenLimiter.consume("unknown")) {
      next(tooManyRequests());
      return;
    }
    // トークンごとの枠も Firestore を引く前に消費する。上限を超えた呼び出しで読み取りを発生させない
    if (!tokenLimiter.consume(tokenHash)) {
      next(tooManyRequests());
      return;
    }
    const resolved = await findUserByApiToken(deps.firestore, plainToken);
    if (!resolved) {
      next(new ApiError(401, "unauthenticated", "Invalid API token"));
      return;
    }
    knownTokens.add(tokenHash);
    res.locals.caller = resolved;
    await userRef(deps.firestore, resolved.uid)
      .collection(collections.apiTokens)
      .doc(resolved.tokenId)
      .update({ lastUsedAt: Timestamp.fromDate(deps.now()) });
    next();
  };
}


/**
 * fire_in (受信時刻からの秒数) を発火時刻にする。
 * リードタイム未満の値は最小値へ繰り上げる (fire_in: 0 で「できるだけ早く」を表せるようにする)。
 * push には秒までしか載せないため秒単位に丸めるが、切り捨てると now の秒未満の分だけリードタイムを割り込むため切り上げる
 */
function relativeFireAt(now: Date, fireInSeconds: number): Date {
  const delayMs = Math.max(fireInSeconds, MIN_FIRE_AT_LEAD_SECONDS) * 1000;
  return new Date(Math.ceil((now.getTime() + delayMs) / 1000) * 1000);
}

/**
 * 月の上限で要求 (アラームの登録か、通知だけの要求) を断ったことを配送先の端末へ通知で知らせる。
 * 外部サービスには 403 が返るだけで、iPhone の持ち主はアラームや通知が届かない理由に気付けないため。
 * 通知が届かなくても要求を断った結果は変わらないため、送信の失敗はログに残すだけにする
 */
async function notifyMonthlyLimit(deps: Deps, devices: RegisteredDevice[]): Promise<void> {
  try {
    await deps.sendPush(devices.map((device) => buildMonthlyLimitNoticeMessage(device.fcmToken)));
  } catch (error) {
    console.error("monthly limit notice delivery failed", error);
  }
}

/** 月の上限で断った要求 */
interface LimitExceeded {
  /** 達した月の上限 */
  limit: number;
  /** 断ったことを端末へ知らせるか (月ごとに最初の 1 回だけ true) */
  notifiesDevices: boolean;
}

/**
 * 要求を受け付けるトランザクションで、ユーザーを読み、認証に使ったトークン tokenID が今も有効かを確かめる。
 * ユーザーが無ければ 404、認証の後に失効したトークンなら 401 を投げる
 */
async function activeUser(transaction: Transaction, userDocRef: DocumentReference, tokenID: string): Promise<User> {
  const userSnapshot = await transaction.get(userDocRef);
  if (!userSnapshot.exists) {
    throw new ApiError(404, "not_found", "User not found");
  }
  // 認証の後に失効したトークンでは登録しない。トークンの文書も読むことで、失効と同時に走った登録は失効の確定の後に読み直されて断られ、
  // 失効の前に確定した登録は失効の後の取り消し (cancelPendingAlarms) の対象に入る
  const tokenSnapshot = await transaction.get(userDocRef.collection(collections.apiTokens).doc(tokenID));
  if (!tokenSnapshot.exists || tokenSnapshot.get("revokedAt") !== null) {
    throw new ApiError(401, "unauthenticated", "Invalid API token");
  }
  return userSchema.parse(userSnapshot.data());
}

/**
 * プラン plan の月の上限を 1 回分使い、null を返す。上限に達していれば使わずに断る内容を返す。
 * transaction に書き込むため、読み取りをすべて終えてから呼ぶ。冪等ではない (呼ぶたびに 1 回分使う)
 */
function consumeMonthlyLimit(
  transaction: Transaction,
  userDocRef: DocumentReference,
  user: User,
  plan: Plan,
  now: Date,
): LimitExceeded | null {
  const currentMonth = monthKey(now);
  const used = scheduledAlarmCountInMonth(user.monthlyUsage, currentMonth);
  const limit = planLimits[plan].alarmsPerMonth;
  if (used >= limit) {
    // 断ったことを端末へ知らせるのは月ごとに最初の 1 回だけ。知らせた月を同じトランザクションで記録し、
    // 403 はトランザクションを確定させた後に返す (ここで throw すると記録も巻き戻るため)
    const notifiesDevices = user.monthlyLimitNotifiedMonth !== currentMonth;
    if (notifiesDevices) {
      transaction.update(userDocRef, { monthlyLimitNotifiedMonth: currentMonth });
    }
    return { limit, notifiesDevices };
  }
  transaction.update(userDocRef, {
    monthlyUsage: { month: currentMonth, scheduledAlarmCount: used + 1 },
    updatedAt: Timestamp.fromDate(now),
  });
  return null;
}

/** 月の上限で断った要求に 403 を投げる。月の最初の 1 回は、その前に配送先の端末へ通知で知らせる */
async function rejectLimitExceeded(
  deps: Deps,
  devices: RegisteredDevice[],
  plan: Plan,
  limitExceeded: LimitExceeded,
): Promise<never> {
  if (limitExceeded.notifiesDevices) {
    await notifyMonthlyLimit(deps, deliveryTargets(devices, plan));
  }
  throw new ApiError(
    403,
    "plan_limit_exceeded",
    `The ${plan} plan allows up to ${limitExceeded.limit} alarms per month`,
  );
}

/**
 * アラームを登録せずに、題 title の通知をプランの配送先へ送り、応答の本文を返す。
 * アラームではないため alarms に記録せず、同じ id のアラームがあっても変えない。
 * 音を鳴らさないため、トークンの鳴らさない時間帯でも送る。
 * 冪等ではない: 記録を持たないため再送も月の上限を 1 回分使う。端末の表示は notificationID ごとに 1 件にまとまる
 */
async function sendNotificationOnly(
  deps: Deps,
  { uid, tokenId }: ResolvedApiToken,
  devices: RegisteredDevice[],
  notificationID: string,
  title: string,
): Promise<Record<string, unknown>> {
  const now = deps.now();
  const userDocRef = userRef(deps.firestore, uid);
  const { limitExceeded, plan } = await deps.firestore.runTransaction(async (transaction) => {
    const user = await activeUser(transaction, userDocRef, tokenId);
    const plan = effectivePlan(user, now);
    return { limitExceeded: consumeMonthlyLimit(transaction, userDocRef, user, plan, now), plan };
  });
  if (limitExceeded) {
    return rejectLimitExceeded(deps, devices, plan, limitExceeded);
  }
  const targets = deliveryTargets(devices, plan);
  return {
    id: notificationID,
    status: "notified",
    fire_at: null,
    title,
    suppressed_by_quiet_hours: false,
    delivery: deliveryResponse(
      await sendToDevices(
        deps,
        uid,
        targets,
        targets.map((device) => buildNotificationOnlyMessage(device.fcmToken, notificationID, title)),
      ),
    ),
  };
}

/** 外部サービス向け API。認証は Bearer の API トークンのみ (App Check の対象外。ADR 0001) */
export function createExternalApi(deps: Deps, options: ExternalApiOptions = {}): Express {
  const resolvedOptions: Required<ExternalApiOptions> = {
    globalRateLimit: options.globalRateLimit ?? EXTERNAL_GLOBAL_RATE_LIMIT,
    tokenRateLimit: options.tokenRateLimit ?? EXTERNAL_TOKEN_RATE_LIMIT,
  };

  const app = express();
  app.disable("x-powered-by");
  app.use(express.json({ limit: "32kb" }));
  app.use(authenticate(deps, resolvedOptions));

  // 同じ id への POST は登録済みアラームの再スケジュールとして扱う (取り消し済みなら登録し直す)
  app.post("/v1/alarms", async (req, res) => {
    const parsed = createAlarmRequestSchema.safeParse(req.body);
    if (!parsed.success) {
      throw badRequestFromZod(parsed.error);
    }
    const { uid, tokenId, quietHours } = currentCaller(res);
    const now = deps.now();
    const fireAt = parsed.data.fire_at ?? relativeFireAt(now, parsed.data.fire_in ?? 0);
    // 範囲の検査は絶対時刻の fire_at にだけ行う。fire_in は schema で 0〜365 日に収まり、リードタイムへの繰り上げも済んでいる
    // (秒への丸めで境界を 1 秒未満はみ出した値まで弾かない)
    if (parsed.data.fire_at !== undefined) {
      if (fireAt.getTime() < now.getTime() + MIN_FIRE_AT_LEAD_MS) {
        throw new ApiError(
          400,
          "invalid_argument",
          `fire_at must be at least ${MIN_FIRE_AT_LEAD_SECONDS} seconds in the future`,
        );
      }
      if (fireAt.getTime() > now.getTime() + MAX_FIRE_AT_AHEAD_MS) {
        throw new ApiError(
          400,
          "invalid_argument",
          `fire_at must be within ${MAX_FIRE_AT_AHEAD_DAYS} days from now`,
        );
      }
    }

    const devices = await listDevices(deps.firestore, uid);
    if (devices.length === 0) {
      throw new ApiError(409, "no_device_registered", "No device is registered to receive alarms");
    }

    const alarmId = parsed.data.id ?? randomUUID();
    const title = parsed.data.title ?? null;
    // 既定は音を鳴らす。silent を知らない既存の呼び出しの挙動を変えないため
    const silent = parsed.data.silent ?? false;
    const sound = parsed.data.sound ?? null;
    if (parsed.data.notification_only === true && title !== null) {
      res.status(201).json(await sendNotificationOnly(deps, currentCaller(res), devices, alarmId, title));
      return;
    }
    // 時間帯は受け付けた時刻ではなく鳴る時刻 (fire_at / fire_in から決めた発火時刻) で判定する
    const suppressedByQuietHours = isInQuietHours(fireAt, quietHours);
    const userDocRef = userRef(deps.firestore, uid);
    const alarmRef = userDocRef.collection(collections.alarms).doc(alarmId);

    // 月間上限の判定と書き込みを同じトランザクションで行う。
    // 上限を消費しないのは「同じ内容の再送」と鳴らさない時間帯に入る登録 (端末では鳴らさない) で、内容が変わる再スケジュールと取り消しからの再登録は消費する。
    // 時間帯に入る登録を数えないのは owner の決定 (https://github.com/bannzai/Signalarm/issues/224#issuecomment-7660580100)
    // 最初の送信の配送先に使うプランは、月間上限と同じスナップショットから決める。読み直すのは、確定の後に別の要求が書き換えた時だけ (deliverCurrentState の呼び出し)
    const { limitExceeded, created, plan, deliveredToDevices, sendableDevices, generation } = await deps.firestore.runTransaction(async (transaction) => {
      const user = await activeUser(transaction, userDocRef, tokenId);
      const alarmSnapshot = await transaction.get(alarmRef);
      // この要求の世代。文書の generation に書き、配送結果を記録する時に別の要求が書き換えていないかを比べる
      const generation = nextGeneration(alarmSnapshot, now);
      // 未達の記録と push の送り先を同じ端末から決め、最初に読んだ後に登録された端末も漏らさないよう、同じトランザクションで読み直す
      const deviceDocs = await listDeviceDocs(deps.firestore, uid, transaction);
      const deviceIDs = deviceDocs.map((doc) => doc.id);
      const sendableDevices = sendableDevicesOf(deviceDocs);
      // pro は失効日時を過ぎていない間だけ (失効の webhook が遅れても上限を解除したままにしない)
      const plan = effectivePlan(user, now);
      // この id の登録を端末へ送ったことがあり、端末に残り得るか (alarms の deliveredToDevices)。
      // 抑止した登録でも、前に届けていた登録を時間帯の中へ移したものは、取り消しが届くまで端末に残り得るため引き継ぐ。
      // 取り消し済み (canceled) の登録も、取り消しの push が届いていない場合があるため、送ったことがあれば引き継ぐ
      const deliveredToDevices =
        !suppressedByQuietHours ||
        (alarmSnapshot.exists &&
          (alarmSnapshot.get("suppressedByQuietHours") !== true ||
            alarmSnapshot.get("deliveredToDevices") === true));
      // 別のトークンからの同じ内容は、そのトークンによる新しい登録として扱う (出どころと上限の付け替え)
      const isSameRequest =
        alarmSnapshot.exists &&
        alarmSnapshot.get("status") === "scheduled" &&
        alarmSnapshot.get("tokenId") === tokenId &&
        (alarmSnapshot.get("fireAt") as Timestamp).toMillis() === fireAt.getTime() &&
        (((alarmSnapshot.get("title") as string | null) ?? null) === title) &&
        (alarmSnapshot.get("silent") === true) === silent &&
        ((alarmSnapshot.get("sound") as string | null | undefined) ?? null) === sound &&
        (alarmSnapshot.get("suppressedByQuietHours") === true) === suppressedByQuietHours;
      if (isSameRequest) {
        // 同じ内容でも push は送り直すため、送り先の変化 (端末の追加・プランの変更) を未達の記録に反映する。
        // 先に送った push の遅れて届いた結果で、この再送の未達を消さないよう世代も進める
        transaction.update(alarmRef, {
          updatedAt: Timestamp.fromDate(now),
          generation,
          ...pendingCancelOnReschedule(alarmSnapshot, deviceIDs, sendableDevices, plan, suppressedByQuietHours, deliveredToDevices),
        });
        return {
          limitExceeded: null,
          created: false,
          plan,
          deliveredToDevices,
          sendableDevices,
          generation,
        };
      }

      if (!suppressedByQuietHours) {
        const limitExceeded = consumeMonthlyLimit(transaction, userDocRef, user, plan, now);
        if (limitExceeded) {
          return { limitExceeded, created: false, plan, deliveredToDevices, sendableDevices, generation };
        }
      }

      if (alarmSnapshot.exists) {
        const pendingCancel = pendingCancelOnReschedule(
          alarmSnapshot,
          deviceIDs,
          sendableDevices,
          plan,
          suppressedByQuietHours,
          deliveredToDevices,
        );
        transaction.update(alarmRef, {
          title,
          silent,
          sound,
          fireAt: Timestamp.fromDate(fireAt),
          status: "scheduled",
          // 履歴の出どころを、その登録を行ったトークンに合わせる
          tokenId,
          updatedAt: Timestamp.fromDate(now),
          generation,
          // 前の登録が鳴り得る間は取り消しを送り直せるよう、未達の記録を新しい発火時刻より先まで残す
          expiresAt: expiresAtOf(
            now,
            new Date(Math.max(fireAt.getTime(), pendingCancel.cancelPushPendingFireAt?.toMillis() ?? fireAt.getTime())),
          ),
          // 以前の発火時刻に対する端末の反映結果なので、新しい発火時刻の登録には引き継がない
          deviceReports: {},
          // 前の登録の配送結果を新しい登録のものとして GET /v1/alarms に見せないため。
          // 直後の recordDelivery が失敗した時に、前の push の成否で新しい登録が説明されるのを防ぐ
          delivery: { sentAt: null, successCount: 0, failureCount: 0, errors: [], generation },
          suppressedByQuietHours,
          deliveredToDevices,
          ...pendingCancel,
          // 取り消し前の状態に戻すため、前の取り消しの送り先は持ち越さない
          cancelTargetDeviceIDs: [],
        });
        return { limitExceeded: null, created: false, plan, deliveredToDevices, sendableDevices, generation };
      }
      const alarm: Alarm = {
        title,
        silent,
        sound,
        fireAt: Timestamp.fromDate(fireAt),
        status: "scheduled",
        tokenId,
        createdAt: Timestamp.fromDate(now),
        updatedAt: Timestamp.fromDate(now),
        generation,
        expiresAt: expiresAtOf(now, fireAt),
        delivery: { sentAt: null, successCount: 0, failureCount: 0, errors: [], generation },
        deviceReports: {},
        suppressedByQuietHours,
        deliveredToDevices,
      };
      transaction.set(alarmRef, alarm);
      return { limitExceeded: null, created: true, plan, deliveredToDevices, sendableDevices, generation };
    });
    if (limitExceeded) {
      await rejectLimitExceeded(deps, devices, plan, limitExceeded);
    }

    const state = await currentAlarmState(deps, uid, alarmId, {
      status: "scheduled",
      fireAt,
      title,
      silent,
      sound,
      tokenID: tokenId,
      suppressedByQuietHours,
      deliveredToDevices,
      generation,
    });
    // 抑止したか・送ったことがあるかは、読み直した同じ文書から決める (間に別の要求が書き換えた時に食い違わないため)。
    // 端末へ送ったことの無い抑止は、取り消す登録も無いため push しない (受け付けた結果だけを返す)。
    // 送ったことのある抑止は、同じ内容の再送でも取り消しを送り直す (前の取り消しの push が届いていない場合があるため)
    if (state.suppressedByQuietHours && !state.deliveredToDevices) {
      res
        .status(created ? 201 : 200)
        .json(alarmResponse(alarmId, state, { successCount: 0, failureCount: 0, errors: [], deliveredFCMTokens: [], unregisteredFCMTokens: [] }));
      return;
    }
    // 確定の後に別の要求が書き換えていたら、その要求の登録をこの要求の時点の端末とプランで取り消さないよう読み直す
    const overwritten = !state.generation.isEqual(generation);
    const delivered = await deliverCurrentState(
      deps,
      uid,
      alarmId,
      overwritten ? await listDevices(deps.firestore, uid) : sendableDevices,
      overwritten ? await currentPlan(deps.firestore, uid, now) : plan,
      state,
      [],
      !created || overwritten,
    );
    await recordDelivery(deps, uid, alarmId, delivered);

    res.status(created ? 201 : 200).json(alarmResponse(alarmId, delivered.state, delivered.delivery));
  });

  // 登録済みのアラームを取り消す。取り消し済みでも同じ応答を返す (冪等)
  app.delete("/v1/alarms/:alarmId", async (req, res) => {
    const { uid } = currentCaller(res);
    const parsedId = canonicalUuidSchema.safeParse(req.params.alarmId);
    if (!parsedId.success) {
      throw badRequestFromZod(parsedId.error);
    }
    const canceled = await cancelAlarm(deps, uid, parsedId.data);
    if (!canceled) {
      throw new ApiError(404, "not_found", "Alarm not found");
    }
    res.status(200).json(alarmResponse(parsedId.data, canceled.state, canceled.delivery));
  });

  app.use(notFoundHandler);
  app.use(errorHandler);
  return app;
}
