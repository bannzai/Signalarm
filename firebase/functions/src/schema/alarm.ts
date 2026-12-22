import { z } from "zod";
import { timestampSchema } from "./firestore.js";

export const alarmStatusSchema = z.enum(["scheduled", "canceled"]);
export type AlarmStatus = z.infer<typeof alarmStatusSchema>;

export const alarmDeliverySchema = z.object({
  sentAt: timestampSchema.nullable(),
  successCount: z.number().int().nonnegative(),
  failureCount: z.number().int().nonnegative(),
  errors: z.array(z.string()),
});
export type AlarmDelivery = z.infer<typeof alarmDeliverySchema>;

export const deviceReportActionSchema = z.enum(["schedule", "cancel"]);
export type DeviceReportAction = z.infer<typeof deviceReportActionSchema>;

export const deviceReportResultSchema = z.enum(["applied", "failed"]);
export type DeviceReportResult = z.infer<typeof deviceReportResultSchema>;

/** 端末が AlarmRequest を AlarmKit へ反映した結果。users/{uid}/alarms/{alarmId}.deviceReports の値 (キーは device_id) */
export const deviceReportSchema = z.object({
  action: deviceReportActionSchema,
  result: deviceReportResultSchema,
  /** result が failed の時のエラーの説明。applied では null */
  error: z.string().nullable(),
  /** 端末が反映を行った時刻 (端末の時計) */
  occurredAt: timestampSchema,
  /** サーバーが報告を受け取った時刻 */
  reportedAt: timestampSchema,
});
export type DeviceReport = z.infer<typeof deviceReportSchema>;

/** users/{uid}/alarms/{alarmId}。alarmId は AlarmRequest.id と同じ UUID。expiresAt を過ぎたら削除する */
export const alarmSchema = z.object({
  title: z.string().nullable(),
  fireAt: timestampSchema,
  status: alarmStatusSchema,
  tokenId: z.string(),
  createdAt: timestampSchema,
  updatedAt: timestampSchema,
  expiresAt: timestampSchema,
  delivery: alarmDeliverySchema,
  // 既存ドキュメントには無いフィールドのため optional。新規作成 (externalApi.ts の POST /v1/alarms) は {} で初期化する
  deviceReports: z.record(z.string(), deviceReportSchema).optional(),
  /**
   * 発火時刻が登録したトークンの鳴らさない時間帯 (apiTokens の quietHours) に入るため、受け付けたが端末では鳴らさない登録か。
   * status は scheduled のまま持ち、端末には登録させない (端末へ送ったことのある登録は取り消しを送る。deliveredToDevices)。
   * 既存ドキュメントには無いフィールドのため optional。無い時は false と同じ
   */
  suppressedByQuietHours: z.boolean().optional(),
  /**
   * この id の登録を端末へ送ったことがあり、取り消しが届くまで端末に残り得るか。
   * 抑止した登録 (suppressedByQuietHours) で true の時は、同じ内容の再送でも取り消しを送り直す。
   * 既存ドキュメントには無いフィールドのため optional。無い時は、抑止していない登録なら送ったことがあるとみなす
   */
  deliveredToDevices: z.boolean().optional(),
  /**
   * 取り消したが、どの端末にも取り消しの push が届いたと記録していないか (取り消しの確定と同時に立て、届いたら下ろす)。
   * 送れる端末が無い時も立てたまま残し、端末が登録し直された後の送り直しの対象にする。
   * トークンの失効の送り直しで、取り消しの push を送り直す対象にする。
   * 既存ドキュメントには無いフィールドのため optional。無い時は false と同じ (届かなかったことを記録する前の取り消し)
   */
  cancelPushPending: z.boolean().optional(),
});
export type Alarm = z.infer<typeof alarmSchema>;
