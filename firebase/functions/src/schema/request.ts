import { z } from "zod";
import { deviceReportActionSchema, deviceReportResultSchema } from "./alarm.js";
import { quietHoursSchema } from "./apiToken.js";
import { contactInquiryTypeSchema } from "./contactInquiry.js";
import { devicePlatformSchema } from "./device.js";

/**
 * ISO 8601 (秒までの日時 + タイムゾーン) の文字列。
 * iOS 側の ISO8601DateFormatter (既定オプション) が解釈できる形式に合わせる
 */
const isoDateTimePattern =
  /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/;

function isIsoDateTime(value: string): boolean {
  const match = isoDateTimePattern.exec(value);
  if (!match) {
    return false;
  }
  const [, year, month, day, hour, minute, second] = match.map(Number);
  // Date.parse は 2027-02-29 のような実在しない日付を翌月へ丸めてしまうため、暦日として実在するかを別に確かめる
  const normalized = new Date(Date.UTC(year, month - 1, day));
  if (
    normalized.getUTCFullYear() !== year ||
    normalized.getUTCMonth() !== month - 1 ||
    normalized.getUTCDate() !== day
  ) {
    return false;
  }
  if (hour > 23 || minute > 59 || second > 59) {
    return false;
  }
  return !Number.isNaN(Date.parse(value));
}

/** push には秒までしか載せないため、小数秒は受け取った時点で切り捨てて以降の判定と揃える */
export const isoDateTimeSchema = z
  .string()
  .refine(isIsoDateTime, {
    message: "Must be an ISO 8601 date-time (e.g. 2026-09-03T07:00:00Z)",
  })
  .transform((value) => new Date(Math.floor(Date.parse(value) / 1000) * 1000));

const uuidPattern = /^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$/;

/**
 * Firestore のドキュメント id は大文字小文字を区別するが、iOS 側の UUID は区別しない。
 * 同じアラームが 2 件登録されないよう、小文字に寄せてから使う
 */
export const canonicalUuidSchema = z
  .string()
  .regex(uuidPattern, { message: "id must be a UUID" })
  .transform((value) => value.toLowerCase());

/** アラームの題 (title) の長さの上限。docs/api.md の title の説明と同じ値 */
export const MAX_ALARM_TITLE_LENGTH = 200;

/**
 * アプリに登録した音の名前。JSON や shell のコマンドにそのまま書け、push の容量 (4 KB) を圧迫しない文字と長さに限る。
 * アプリが登録を受け付ける名前 (Alarmify/Shared/AlarmSoundStore.swift の isValidName) と同じ条件
 */
export const alarmSoundNameSchema = z.string().regex(/^[A-Za-z0-9_-]{1,64}$/, {
  message: "sound must be 1-64 characters of letters, digits, hyphens, and underscores",
});

/**
 * 外部サービス向け: POST /v1/alarms
 * id は呼び出し側が付けるアラームの識別子。再送で同じ id が来た時に、二重登録せず同じアラームを返すために使う。
 * 発火時刻は fire_at (絶対時刻) か fire_in (受信からの秒数) のどちらか一方で指定する。
 * fire_in は、テンプレートで日時を計算できない連携先 (Grafana / Uptime Kuma / ショートカット等) のためにある (docs/api.md)。
 * notification_only が true の要求はアラームを登録せず、受け付けてすぐに通知を送る。時刻を指定しても待てないため発火時刻は受け付けず、
 * 通知の本文になる title を必須にする。
 * silent が true のアラームは、画面とバイブだけで音を鳴らさない。sound はアプリに登録した音の名前で、silent が true なら使われない。
 * 通知だけの要求はもともと音を鳴らさないため、silent と sound を受け付けない
 */
export const createAlarmRequestSchema = z
  .object({
    id: canonicalUuidSchema.optional(),
    fire_at: isoDateTimeSchema.optional(),
    // 上限は fire_at と同じ 365 日 (externalApi.ts の MAX_FIRE_AT_AHEAD_DAYS)。Date の範囲を超える値で内部エラーにしない
    fire_in: z
      .number()
      .int()
      .min(0)
      .max(365 * 24 * 60 * 60)
      .optional(),
    title: z.string().min(1).max(MAX_ALARM_TITLE_LENGTH).optional(),
    notification_only: z.boolean().optional(),
    silent: z.boolean().optional(),
    sound: alarmSoundNameSchema.optional(),
  })
  .refine(
    (value) => value.notification_only === true || (value.fire_at !== undefined) !== (value.fire_in !== undefined),
    { message: "Specify exactly one of fire_at or fire_in", path: ["fire_at"] },
  )
  .refine(
    (value) => value.notification_only !== true || (value.fire_at === undefined && value.fire_in === undefined),
    { message: "fire_at and fire_in cannot be used with notification_only", path: ["notification_only"] },
  )
  .refine((value) => value.notification_only !== true || value.title !== undefined, {
    message: "title is required with notification_only",
    path: ["title"],
  })
  .refine((value) => value.notification_only !== true || value.silent === undefined, {
    message: "silent cannot be used with notification_only",
    path: ["silent"],
  })
  .refine((value) => value.notification_only !== true || value.sound === undefined, {
    message: "sound cannot be used with notification_only",
    path: ["sound"],
  });
export type CreateAlarmRequest = z.infer<typeof createAlarmRequestSchema>;

/**
 * 端末を指す識別子 (identifierForVendor)。
 * Firestore のドキュメント id に "/" は使えない (パスとして解釈され、別の場所に保存されるか例外になる)
 */
const deviceIdSchema = z
  .string()
  .min(1)
  .max(128)
  .refine((value) => !value.includes("/"), { message: 'device_id must not contain "/"' });

/** アプリ向け: POST /v1/devices */
export const registerDeviceRequestSchema = z.object({
  device_id: deviceIdSchema,
  fcm_token: z.string().min(1).max(4096),
  platform: devicePlatformSchema.default("ios"),
});
export type RegisterDeviceRequest = z.infer<typeof registerDeviceRequestSchema>;

/** アプリ向け: POST /v1/alarms/{alarmId}/device-reports */
export const reportDeviceResultRequestSchema = z
  .object({
    device_id: deviceIdSchema,
    action: deviceReportActionSchema,
    result: deviceReportResultSchema,
    // エラーの説明は端末の localizedDescription。長さの上限は express.json の 32kb より十分小さく、Firestore のドキュメントを膨らませない 500 文字にする
    error: z.string().max(500).nullable().optional(),
    occurred_at: isoDateTimeSchema,
    // 端末が AlarmKit に登録した発火時刻。再スケジュール後に遅れて届いた前の登録の報告を弾くために、現在の登録の fireAt と突き合わせる
    fire_at: isoDateTimeSchema.optional(),
  })
  .superRefine((value, ctx) => {
    // cancel には端末側に発火時刻の概念が無いため fire_at を持たない。schedule だけ突き合わせに使うので必須にする
    if (value.action === "schedule" && value.fire_at === undefined) {
      ctx.addIssue({
        code: "custom",
        message: "fire_at is required when action is schedule",
        path: ["fire_at"],
      });
    }
  });
export type ReportDeviceResultRequest = z.infer<typeof reportDeviceResultRequestSchema>;

/** アプリ向け: POST /v1/api-tokens */
export const createApiTokenRequestSchema = z.object({
  name: z.string().min(1).max(64).default("default"),
});
export type CreateApiTokenRequest = z.infer<typeof createApiTokenRequestSchema>;

/**
 * アプリ向け: PATCH /v1/api-tokens/{tokenId}
 * quiet_hours に null を送ると時間帯を外す (いつでも鳴らす)。値の検査は保存する形 (quietHoursSchema) で行う
 */
export const updateAPITokenRequestSchema = z.object({
  quiet_hours: z
    .object({
      start_minute: z.number(),
      end_minute: z.number(),
      time_zone: z.string(),
    })
    .nullable()
    .transform((value) =>
      value === null
        ? null
        : { startMinute: value.start_minute, endMinute: value.end_minute, timeZone: value.time_zone },
    )
    .pipe(quietHoursSchema.nullable()),
});
/** PATCH /v1/api-tokens/{tokenId} の検査済みの本文 (quiet_hours は保存する形へ変換済み) */
export type UpdateAPITokenRequest = z.infer<typeof updateAPITokenRequestSchema>;

/**
 * アプリ向け: POST /v1/account/merge
 * anonymous_id_token は統合元 (匿名アカウント) の Firebase ID トークン。Firebase の ID トークンは 1 KB 前後の JWT で、
 * 上限は express.json の 32kb より十分小さく、署名の検証に渡す前に異常な長さを弾ける 4096 文字にする
 */
export const mergeAnonymousAccountRequestSchema = z.object({
  anonymous_id_token: z.string().min(1).max(4096),
});
export type MergeAnonymousAccountRequest = z.infer<typeof mergeAnonymousAccountRequestSchema>;

/**
 * アプリ向け: POST /v1/contact-inquiries
 * content の上限は express.json の 32kb より十分小さく、Slack の 1 投稿に収まる 4000 文字にする。
 * email_address の上限は RFC 5321 のアドレス長の上限 (254 文字)
 */
export const createContactInquiryRequestSchema = z.object({
  inquiry_type: contactInquiryTypeSchema,
  content: z.string().trim().min(1).max(4000),
  email_address: z.string().trim().max(254).pipe(z.email()),
  app_version: z.string().min(1).max(32).optional(),
  /** テスト用の引数。true の時は通知を共通のテスト用チャンネルに送る (アプリの DEBUG ビルドが付ける) */
  test: z.boolean().optional(),
});
export type CreateContactInquiryRequest = z.infer<typeof createContactInquiryRequestSchema>;

/** アプリ向け: GET /v1/alarms の limit。上限なしの取得を書かない (.claude/rules/firestore-db-rules.md) */
export const alarmHistoryLimitSchema = z.coerce.number().int().min(1).max(100).default(50);

/** アプリ向け: 一覧の続きを示す cursor (直前のページの最後の要素をエンコードした文字列) */
export const listCursorSchema = z.string().min(1).max(256).optional();

/**
 * アプリ向け: DELETE /v1/api-tokens/{tokenId} の query。
 * cancel_alarms が "true" なら、そのトークンで登録してまだ鳴っていないアラームも取り消す。省略は取り消さない (残す)
 */
export const revokeAPITokenQuerySchema = z.object({
  cancel_alarms: z.enum(["true", "false"]).optional().transform((value) => value === "true"),
});

/**
 * アプリ向け: POST /v1/alarms/{alarmId}/cancel。
 * device_id は取り消しを行った端末。その端末へは取り消しの push を送らず、反映済みとして記録する。省略すると全配送先へ送る
 */
export const cancelAlarmFromAppRequestSchema = z.object({
  device_id: deviceIdSchema.optional(),
});
