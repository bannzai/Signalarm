import { z } from "zod";
import { timestampSchema } from "./firestore.js";

export const alarmStatusSchema = z.enum(["scheduled", "canceled"]);
export type AlarmStatus = z.infer<typeof alarmStatusSchema>;

export const alarmDeliverySchema = z.object({
  sentAt: timestampSchema.nullable(),
  successCount: z.number().int().nonnegative(),
  failureCount: z.number().int().nonnegative(),
  errors: z.array(z.string()),
  /**
   * この配送結果を得た指示の世代 (送った時のアラームの generation)。未配送 (sentAt が null) では、これから配送する登録の世代。
   * 既存ドキュメントには無いフィールドのため optional。無い時は sentAt を世代の代わりに使う
   */
  generation: timestampSchema.optional(),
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
  /** 指示を最後に書き換えた時刻。generation を進める書き込みで一緒に更新する。指示の新旧を比べるのには使わない */
  updatedAt: timestampSchema,
  /**
   * 端末へ送る指示の世代。同じアラームの指示の新旧を、サーバーと端末が比べるのに使う。書き換えるたびに必ず前の値より進める (nextGeneration)。
   * 既存ドキュメントには無いフィールドのため optional。無い時は updatedAt を世代の代わりに使う (generationOf)
   */
  generation: timestampSchema.optional(),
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
  /** 音を鳴らさないアラームか。既存ドキュメントには無いフィールドのため optional。無い時は false と同じ (sound・トークンの割り当て・アプリの既定から端末が選ぶ音で鳴る) */
  silent: z.boolean().optional(),
  /** 要求が指定した、アプリに登録した音の名前。指定が無ければ null。既存ドキュメントには無いフィールドのため optional。無い時は null と同じ */
  sound: z.string().nullable().optional(),
  /**
   * この id の登録を端末へ送ったことがあり、取り消しが届くまで端末に残り得るか。
   * 抑止した登録 (suppressedByQuietHours) で true の時は、同じ内容の再送でも取り消しを送り直す。
   * 既存ドキュメントには無いフィールドのため optional。無い時は、抑止していない登録なら送ったことがあるとみなす
   */
  deliveredToDevices: z.boolean().optional(),
  /**
   * 取り消しの push がまだ届いていない端末の id (devices の文書の id)。入れる・外す条件は cancelAlarm と、同じ id で登録し直した時の pendingCancelOnReschedule。
   * status が scheduled でも、登録し直した時に取り消しを送る端末 (鳴らさない時間帯に入る登録の全端末・配送先から外れた端末) に届いていなければ残る。
   * トークンの失効の送り直しと、端末の登録し直しで、取り消しの push を送り直す相手にする。端末の文書が消えても残し、同じ id で登録し直した時に送る。
   * 既存ドキュメントには無いフィールドのため optional。無い時は空と同じ
   */
  cancelPushPendingDeviceIDs: z.array(z.string()).optional(),
  /**
   * 同じ id で登録し直した時に取り消しが未達の端末 (cancelPushPendingDeviceIDs) に残り得る、前の登録の鳴る時刻のうち最も遅いもの。未達が無ければ null。
   * 前の登録より早い時刻へ登録し直した時に、fireAt を過ぎても、この時刻までは端末の登録し直しで取り消しを送り直す。
   * 登録し直しも取り消しもしていないアラームと、このフィールドを足す前に取り消したアラームには無いため optional。無い時は null と同じ
   */
  cancelPushPendingFireAt: timestampSchema.nullable().optional(),
  /**
   * 取り消しを確定した時に登録済みだった端末の id (取り消した端末を含む)。status が canceled の時だけ意味を持ち、同じ id で登録し直した時に空にする。
   * 送れる端末のすべてに届いた取り消しをもう一度送る時の送り先にし、取り消しの後に初めて登録した端末 (アラームが届いていない) へは送らない。
   * 既存ドキュメントには無いフィールドのため optional。無い時は、送り先を登録済みの全端末とみなす
   */
  cancelTargetDeviceIDs: z.array(z.string()).optional(),
});
export type Alarm = z.infer<typeof alarmSchema>;
