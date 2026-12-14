import { randomUUID } from "node:crypto";
import express, { type Express, type NextFunction, type Request, type Response } from "express";
import { Timestamp } from "firebase-admin/firestore";
import { hashApiToken, isApiTokenFormat, parseBearerToken } from "../lib/apiToken.js";
import type { Deps } from "../lib/deps.js";
import { ApiError, badRequestFromZod, errorHandler, notFoundHandler } from "../lib/errors.js";
import { effectivePlan, monthKey, planLimits } from "../lib/plan.js";
import { alarmActionOf, buildAlarmMessage, type PushResult } from "../lib/push.js";
import { isInQuietHours } from "../lib/quietHours.js";
import { createRateLimiter, createRecentKeys, type RateLimit } from "../lib/rateLimit.js";
import {
  currentPlan,
  expiresAfter,
  expiresAtOf,
  findUserByApiToken,
  listDevices,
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
  type AlarmStatus,
  type Plan,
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
 * そのプランで配送先にする端末。
 * listDevices は登録順 (createdAt の昇順) で返すため、無料プランでは最初に登録された 1 台だけが残る。
 * 配送先を選ぶ設定は設けず、登録の古い順で決める (Issue #90 の商品設計)
 */
function deliveryTargets(devices: RegisteredDevice[], plan: Plan): RegisteredDevice[] {
  return devices.slice(0, planLimits[plan].deliveryDevices);
}

/**
 * 登録済みの端末へ push を送る。
 * 配送の失敗で登録そのものを失敗させると、呼び出し側が id を受け取れないまま再試行して二重登録になるため、
 * 例外は結果として持ち帰る
 */
async function deliver(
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
interface AlarmState {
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
async function currentAlarmState(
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
function alarmPushOf(alarmID: string, state: AlarmState) {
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
async function deliverCurrentState(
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

/**
 * fire_in (受信時刻からの秒数) を発火時刻にする。
 * リードタイム未満の値は最小値へ繰り上げる (fire_in: 0 で「できるだけ早く」を表せるようにする)。
 * push には秒までしか載せないため秒単位に丸めるが、切り捨てると now の秒未満の分だけリードタイムを割り込むため切り上げる
 */
function relativeFireAt(now: Date, fireInSeconds: number): Date {
  const delayMs = Math.max(fireInSeconds, MIN_FIRE_AT_LEAD_SECONDS) * 1000;
  return new Date(Math.ceil((now.getTime() + delayMs) / 1000) * 1000);
}

function alarmResponse(id: string, state: AlarmState, delivery: PushResult): Record<string, unknown> {
  return {
    id,
    status: state.status,
    fire_at: state.fireAt.toISOString(),
    title: state.title,
    suppressed_by_quiet_hours: state.suppressedByQuietHours,
    delivery: { success_count: delivery.successCount, failure_count: delivery.failureCount },
  };
}

async function recordDelivery(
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
    // 時間帯は受け付けた時刻ではなく鳴る時刻 (fire_at / fire_in から決めた発火時刻) で判定する
    const suppressedByQuietHours = isInQuietHours(fireAt, quietHours);
    const userDocRef = userRef(deps.firestore, uid);
    const alarmRef = userDocRef.collection(collections.alarms).doc(alarmId);

    // 月間上限の判定と書き込みを同じトランザクションで行う。
    // 上限を消費しないのは「同じ内容の再送」と鳴らさない時間帯に入る登録 (端末では鳴らさない) で、内容が変わる再スケジュールと取り消しからの再登録は消費する。
    // 時間帯に入る登録を数えないのは owner の決定 (https://github.com/bannzai/Signalarm/issues/224#issuecomment-7660580100)
    // 配送先の判定に使うプランも、月間上限と同じスナップショットから決めて読み直さない
    const { created, plan, deliveredToDevices } = await deps.firestore.runTransaction(async (transaction) => {
      const userSnapshot = await transaction.get(userDocRef);
      if (!userSnapshot.exists) {
        throw new ApiError(404, "not_found", "User not found");
      }
      const alarmSnapshot = await transaction.get(alarmRef);
      const user = userSchema.parse(userSnapshot.data());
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
        (alarmSnapshot.get("suppressedByQuietHours") === true) === suppressedByQuietHours;
      if (isSameRequest) {
        return { created: false, plan, deliveredToDevices };
      }

      if (!suppressedByQuietHours) {
        const currentMonth = monthKey(now);
        const used =
          user.monthlyUsage.month === currentMonth ? user.monthlyUsage.scheduledAlarmCount : 0;
        const limit = planLimits[plan].alarmsPerMonth;
        if (used >= limit) {
          throw new ApiError(
            403,
            "plan_limit_exceeded",
            `The ${plan} plan allows up to ${limit} alarms per month`,
          );
        }
        transaction.update(userDocRef, {
          monthlyUsage: { month: currentMonth, scheduledAlarmCount: used + 1 },
          updatedAt: Timestamp.fromDate(now),
        });
      }

      if (alarmSnapshot.exists) {
        transaction.update(alarmRef, {
          title,
          fireAt: Timestamp.fromDate(fireAt),
          status: "scheduled",
          // 履歴の出どころを、その登録を行ったトークンに合わせる
          tokenId,
          updatedAt: Timestamp.fromDate(now),
          expiresAt: expiresAtOf(now, fireAt),
          // 以前の発火時刻に対する端末の反映結果なので、新しい発火時刻の登録には引き継がない
          deviceReports: {},
          // 前の登録の配送結果を新しい登録のものとして GET /v1/alarms に見せないため。
          // 直後の recordDelivery が失敗した時に、前の push の成否で新しい登録が説明されるのを防ぐ
          delivery: { sentAt: null, successCount: 0, failureCount: 0, errors: [] },
          suppressedByQuietHours,
          deliveredToDevices,
        });
        return { created: false, plan, deliveredToDevices };
      }
      const alarm: Alarm = {
        title,
        fireAt: Timestamp.fromDate(fireAt),
        status: "scheduled",
        tokenId,
        createdAt: Timestamp.fromDate(now),
        updatedAt: Timestamp.fromDate(now),
        expiresAt: expiresAtOf(now, fireAt),
        delivery: { sentAt: null, successCount: 0, failureCount: 0, errors: [] },
        deviceReports: {},
        suppressedByQuietHours,
        deliveredToDevices,
      };
      transaction.set(alarmRef, alarm);
      return { created: true, plan, deliveredToDevices };
    });

    const state = await currentAlarmState(deps, uid, alarmId, {
      status: "scheduled",
      fireAt,
      title,
      suppressedByQuietHours,
      deliveredToDevices,
    });
    // 抑止したか・送ったことがあるかは、読み直した同じ文書から決める (間に別の要求が書き換えた時に食い違わないため)。
    // 端末へ送ったことの無い抑止は、取り消す登録も無いため push しない (受け付けた結果だけを返す)。
    // 送ったことのある抑止は、同じ内容の再送でも取り消しを送り直す (前の取り消しの push が届いていない場合があるため)
    if (state.suppressedByQuietHours && !state.deliveredToDevices) {
      res
        .status(created ? 201 : 200)
        .json(alarmResponse(alarmId, state, { successCount: 0, failureCount: 0, errors: [] }));
      return;
    }
    const { state: deliveredState, delivery } = await deliverCurrentState(
      deps,
      uid,
      alarmId,
      deliveryTargets(devices, plan),
      state,
    );
    await recordDelivery(deps, uid, alarmId, delivery);

    res.status(created ? 201 : 200).json(alarmResponse(alarmId, deliveredState, delivery));
  });

  // 登録済みのアラームを取り消す。取り消し済みでも同じ応答を返す (冪等)
  app.delete("/v1/alarms/:alarmId", async (req, res) => {
    const { uid } = currentCaller(res);
    const parsedId = canonicalUuidSchema.safeParse(req.params.alarmId);
    if (!parsedId.success) {
      throw badRequestFromZod(parsedId.error);
    }
    const alarmId = parsedId.data;
    const alarmRef = userRef(deps.firestore, uid).collection(collections.alarms).doc(alarmId);
    const snapshot = await alarmRef.get();
    if (!snapshot.exists) {
      throw new ApiError(404, "not_found", "Alarm not found");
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

    const state = await currentAlarmState(deps, uid, alarmId, {
      status: "canceled",
      fireAt: (snapshot.get("fireAt") as Timestamp).toDate(),
      title: (snapshot.get("title") as string | null) ?? null,
      suppressedByQuietHours: snapshot.get("suppressedByQuietHours") === true,
      deliveredToDevices: snapshot.get("deliveredToDevices") === true,
    });
    // 取り消しは取り消し時点の配送先へ届ける。登録時の配送先は記録しておらず、
    // 登録から取り消しまでの間にプランが変わっていれば、変わった後のプランで決まる
    const { state: deliveredState, delivery } = await deliverCurrentState(
      deps,
      uid,
      alarmId,
      deliveryTargets(
        await listDevices(deps.firestore, uid),
        await currentPlan(deps.firestore, uid, now),
      ),
      state,
    );
    await recordDelivery(deps, uid, alarmId, delivery);

    res.status(200).json(alarmResponse(alarmId, deliveredState, delivery));
  });

  app.use(notFoundHandler);
  app.use(errorHandler);
  return app;
}
