import { z } from "zod";
import { timestampSchema } from "./firestore.js";

/** 1 日の分の数。時間帯の端は 0 時からの経過分 (0〜1439) で持つ */
export const MINUTES_PER_DAY = 24 * 60;

/** IANA のタイムゾーン名 (例: Asia/Tokyo) として Intl が解釈できるか */
function isTimeZoneName(value: string): boolean {
  try {
    new Intl.DateTimeFormat("en-US", { timeZone: value });
    return true;
  } catch {
    return false;
  }
}

/** 時間帯の端。0 時からの経過分 (0〜1439) */
const minuteOfDaySchema = z.number().int().min(0).max(MINUTES_PER_DAY - 1);

/**
 * API トークンごとの「アラームを鳴らさない時間帯」。
 * 発火時刻を timeZone の壁時計で見て [startMinute, endMinute) に入るアラームは、受け付けても端末へ届けない (Issue #224)。
 * startMinute > endMinute は日付をまたぐ時間帯 (例: 23:00〜07:00)。同じ値は長さが決まらないため受け付けない
 */
export const quietHoursSchema = z
  .object({
    /** 時間帯の始まり (0 時からの経過分。この分を含む) */
    startMinute: minuteOfDaySchema,
    /** 時間帯の終わり (0 時からの経過分。この分を含まない) */
    endMinute: minuteOfDaySchema,
    /** 時間帯を判定するタイムゾーン (IANA 名)。アプリが設定時の端末のタイムゾーンを初期値にして送る */
    // 上限 64 は、IANA の最も長い名前 (America/Argentina/ComodRivadavia の 32 文字) に余裕を持たせ、保存する文字列の大きさを抑えるため
    timeZone: z.string().min(1).max(64).refine(isTimeZoneName, {
      message: "time_zone must be an IANA time zone name (e.g. Asia/Tokyo)",
    }),
  })
  .refine((value) => value.startMinute !== value.endMinute, {
    message: "The start and end of the time range must be different",
    path: ["endMinute"],
  });
/** API トークンの鳴らさない時間帯 (apiTokens の quietHours の値) */
export type QuietHours = z.infer<typeof quietHoursSchema>;

/**
 * users/{uid}/apiTokens/{tokenId}
 * 平文のトークンは保存しない。SHA-256 のハッシュと表示用のプレフィックスだけを持つ
 */
export const apiTokenSchema = z.object({
  name: z.string().min(1).max(64),
  hash: z.string().length(64),
  prefix: z.string().min(1),
  createdAt: timestampSchema,
  lastUsedAt: timestampSchema.nullable(),
  revokedAt: timestampSchema.nullable(),
  // 既存のドキュメントには無いフィールドのため optional。無い・null は時間帯を設けない (いつでも鳴らす)
  quietHours: quietHoursSchema.nullable().optional(),
});
export type ApiToken = z.infer<typeof apiTokenSchema>;
