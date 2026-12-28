import type { Message, Messaging } from "firebase-admin/messaging";
import type { AlarmStatus } from "../schema/index.js";

/**
 * push の配送経路。本番は実機 + 実 APNs で発火を確認した notification-service を採用している (documents/PROJECT.md「技術方針」)
 * - notification-service: visible push + mutable-content。Notification Service Extension が AlarmKit に登録する
 * - background: content-available の background push。app 本体が登録する
 */
export type PushDeliveryMode = "notification-service" | "background";

export const defaultPushDeliveryMode: PushDeliveryMode = "notification-service";

export function parsePushDeliveryMode(value: string | undefined): PushDeliveryMode {
  return value === "background" || value === "notification-service" ? value : defaultPushDeliveryMode;
}

export type AlarmAction = "schedule" | "cancel";

/**
 * アラームの状態から端末へ送る指示を決める。
 * 鳴らさない時間帯で抑止した登録は端末に残してはいけないため、取り消しと同じく cancel にする
 */
export function alarmActionOf(status: AlarmStatus, suppressedByQuietHours: boolean): AlarmAction {
  return status === "canceled" || suppressedByQuietHours ? "cancel" : "schedule";
}

export interface AlarmPushInput {
  fcmToken: string;
  id: string;
  action: AlarmAction;
  /** schedule では必須。cancel では null */
  fireAt: Date | null;
  title: string | null;
  /** 音を鳴らさないアラームか。true なら、登録・取り消しを知らせる通知の音も鳴らさない */
  silent: boolean;
  /** この指示を決めた、アラームの状態の世代 (alarms の generation)。端末が、届いた順と逆の古い指示を捨てるのに使う */
  generation: Date;
  /** 要求が指定した、アプリに登録した音の名前。指定が無ければ null */
  sound: string | null;
  /** 登録に使った API トークンの id。端末が、トークンに割り当てた音を選ぶのに使う */
  tokenID: string;
  mode: PushDeliveryMode;
}

/** 端末へ送った push の結果 */
export interface PushResult {
  /** 届いた件数 */
  successCount: number;
  /** 届かなかった件数 */
  failureCount: number;
  /**
   * 届かなかった理由。FCM が送信ごとの結果を返した時は、届かなかった送信ごとの FCM のエラーコード (コードが無ければ "unknown")。
   * 送信の呼び出し自体が例外になった時は、件数によらず例外のメッセージ (Error でなければ "unknown") の 1 件だけ
   */
  errors: string[];
  /** 届いた送信の送り先の FCM トークン。取り消しが届いた端末を、アラームの cancelPushPendingDeviceIDs から外すのに使う */
  deliveredFCMTokens: string[];
  /**
   * 届かなかった送信のうち、FCM が登録されていないと返した送り先の FCM トークン (FCM_UNREGISTERED_ERROR_CODE)。
   * 送り直しても届かないため、呼び出し側は、アプリが登録し直すまでこのトークンの端末を送り先から外す
   */
  unregisteredFCMTokens: string[];
}

/**
 * FCM が、送り先のトークンが登録されていない (アプリの削除などで無効になった) と返す時のエラーコード。
 * Firebase の文書がこのコードについてだけ「トークンを消して送るのをやめる」と案内している
 * (https://firebase.google.com/docs/cloud-messaging/error-codes )。
 * messaging/invalid-registration-token は文書の案内がトークンの形式の確認で、削除ではないため含めない
 */
export const FCM_UNREGISTERED_ERROR_CODE = "messaging/registration-token-not-registered";

/**
 * タイトル無しの登録と取り消しの通知の本文を、端末に引かせる Alarmify/Localizable.xcstrings のキー。
 * サーバーは端末の表示言語を知らないため、APNs の loc-key で端末のアプリの Localizable.strings から表示言語の文を引かせる
 * (https://developer.apple.com/documentation/usernotifications/generating-a-remote-notification )。
 * キーは開発言語 (en) の文そのものにする。訳の無い言語では en の文 (= キー) が出る。
 * キーを含まない古いビルドで iOS がキーをそのまま出した場合も英語の文として読めるようにするため (古いビルドでの表示は未確認)
 */
export const alarmPushBodyLocKeys = {
  scheduled: "Alarm registered",
  canceled: "Alarm canceled",
  monthlyLimitReached: "An alarm wasn't registered because this month's alarm limit was reached",
} as const satisfies Record<string, string>;

export type PushSender = (messages: Message[]) => Promise<PushResult>;

/**
 * iOS の ISO8601DateFormatter (既定オプション) は小数秒を解釈しないため、秒までの ISO 8601 にする。
 * Date#toISOString がミリ秒を必ず含むので落とす
 */
export function toIso8601Seconds(date: Date): string {
  return `${date.toISOString().slice(0, 19)}Z`;
}

/**
 * push payload を Alarmify/Shared/AlarmRequest.swift の形式 (`alarm` キー配下) に揃えて組み立てる。
 * FCM の data メッセージは値が文字列に限られるため、APNs の payload を直接指定する
 */
export function buildAlarmMessage(input: AlarmPushInput): Message {
  const alarm: Record<string, string | boolean> = {
    id: input.id,
    action: input.action,
    // 1 秒以内に続いた指示の新旧も比べられるよう、toIso8601Seconds を使わずミリ秒まで送る
    generation: input.generation.toISOString(),
  };
  if (input.fireAt) {
    alarm.fire_at = toIso8601Seconds(input.fireAt);
  }
  if (input.title) {
    alarm.title = input.title;
  }
  if (input.silent && input.action === "schedule") {
    alarm.silent = true;
  }
  if (input.action === "schedule") {
    alarm.token_id = input.tokenID;
    if (input.sound !== null) {
      alarm.sound = input.sound;
    }
  }

  const visible = input.mode === "notification-service";

  return {
    token: input.fcmToken,
    apns: {
      headers: {
        "apns-push-type": visible ? "alert" : "background",
        "apns-priority": visible ? "10" : "5",
      },
      payload: {
        aps: visible
          ? {
              alert:
                input.action === "cancel"
                  ? { title: "Signalarm", locKey: alarmPushBodyLocKeys.canceled }
                  : input.title
                    ? { title: "Signalarm", body: input.title }
                    : { title: "Signalarm", locKey: alarmPushBodyLocKeys.scheduled },
              mutableContent: true,
              ...(input.silent ? {} : { sound: "default" }),
            }
          : { contentAvailable: true },
        alarm,
      },
    },
  };
}

/**
 * 月の上限で要求 (アラームの登録か、通知だけの要求) を断ったことを知らせる通知。alarm キーを持たないため、Notification Service Extension は
 * AlarmKit に触れずに通知をそのまま表示する (AlarmifyNotificationService/NotificationService.swift)。
 * 配送経路 (PushDeliveryMode) に関わらず、利用者に見せる通知として alert で送る
 */
export function buildMonthlyLimitNoticeMessage(fcmToken: string): Message {
  return {
    token: fcmToken,
    apns: {
      headers: { "apns-push-type": "alert", "apns-priority": "10" },
      payload: {
        aps: {
          alert: { title: "Signalarm", locKey: alarmPushBodyLocKeys.monthlyLimitReached },
          sound: "default",
        },
      },
    },
  };
}

/**
 * 外部サービスが送った題 title を、アラームを登録せずに表示する通知。
 * alarm キーも mutable-content も持たないため、どのビルドのアプリでも Notification Service Extension を起動せずに表示される
 * (Extension に渡るのは mutable-content が 1 の時。https://developer.apple.com/documentation/usernotifications/generating-a-remote-notification )。
 * 起こす必要の無い知らせに使うため、sound を指定せず音を鳴らさない。
 * notificationID は apns-collapse-id にする。同じ id の通知は端末で 1 件にまとまり、再送しても並ばない
 * (https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns )。
 * 配送経路 (PushDeliveryMode) に関わらず、利用者に見せる通知として alert で送る
 */
export function buildNotificationOnlyMessage(fcmToken: string, notificationID: string, title: string): Message {
  return {
    token: fcmToken,
    apns: {
      headers: { "apns-push-type": "alert", "apns-priority": "10", "apns-collapse-id": notificationID },
      payload: { aps: { alert: { title: "Signalarm", body: title } } },
    },
  };
}

export function createFcmPushSender(messaging: Messaging): PushSender {
  return async (messages) => {
    if (messages.length === 0) {
      return { successCount: 0, failureCount: 0, errors: [], deliveredFCMTokens: [], unregisteredFCMTokens: [] };
    }
    const response = await messaging.sendEach(messages);
    const errors = response.responses
      .filter((each) => !each.success)
      .map((each) => each.error?.code ?? "unknown");
    // sendEach の responses は messages と同じ順に並ぶ (https://firebase.google.com/docs/cloud-messaging/send/admin-sdk )
    return {
      successCount: response.successCount,
      failureCount: response.failureCount,
      errors,
      deliveredFCMTokens: response.responses.flatMap((each, index) => {
        const message = messages[index];
        return each.success && "token" in message ? [message.token] : [];
      }),
      unregisteredFCMTokens: response.responses.flatMap((each, index) => {
        const message = messages[index];
        return !each.success && each.error?.code === FCM_UNREGISTERED_ERROR_CODE && "token" in message ? [message.token] : [];
      }),
    };
  };
}
