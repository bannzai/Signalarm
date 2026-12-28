import { onNewFatalIssuePublished } from "firebase-functions/v2/alerts/crashlytics";
import type { CrashlyticsEvent, NewFatalIssuePayload } from "firebase-functions/v2/alerts/crashlytics";
import { createOwnerAlarmRinger, ringOwnerAlarmSafely, signalarmOwnerApiToken, type RingOwnerAlarm } from "./ownerAlarm.js";

/** 新しい致命的なクラッシュを知らせるアラームの題。issueTitle は Crashlytics の issue の題 */
export function crashAlarmTitle(issueTitle: string): string {
  return `Signalarm: 新しい致命的なクラッシュ ${issueTitle}`;
}

/** 新しい fatal issue のイベント (CrashlyticsEvent<NewFatalIssuePayload>) のうち、アラームに使う部分 */
export interface CrashAlarmEvent {
  /** Firebase のアプリ ID */
  appId: string;
  /** アラートの本体。issue を持たないイベントも受け取れるよう、途中の値を省ける形にする */
  data?: { payload?: { issue?: { id: string; title: string } } };
}

/**
 * 新しい fatal issue のイベント 1 件について、ring で運営者のアラームを鳴らす。鳴らしたら true を返す。
 * issue を持たないイベントでは何もせず false を返す。鳴らせなかった時も例外にせず false を返す (ringOwnerAlarmSafely)。
 * アラームの id は アプリと issue から決めるため、同じイベントが重ねて届いても鳴るのは 1 回
 */
export async function ringCrashAlarm(ring: RingOwnerAlarm, event: CrashAlarmEvent): Promise<boolean> {
  const issue = event.data?.payload?.issue;
  if (!issue) {
    return false;
  }
  return ringOwnerAlarmSafely(ring, `crash/${event.appId}/${issue.id}`, crashAlarmTitle(issue.title), {
    issueID: issue.id,
    appID: event.appId,
  });
}

/**
 * Crashlytics が新しい致命的な (fatal) issue を見つけた時に、運営者の iPhone のアラームを鳴らす。
 * Slack への転送 (crashlyticsNewFatalIssueToSlack。castle の skill が管理するファイル) とは別の関数にして、そのファイルを手で変えない。
 * regression・velocity では鳴らさない (同じ issue で繰り返し届き得て、月のアラームの件数を使い切るため)。
 * retry は付けない: 鳴らせなかった時は ringCrashAlarm がログに残して正常に終えるため、再配送で直る失敗が無い。
 * region は index.ts の global options (全関数に共通) に任せる
 */
export const crashlyticsNewFatalIssueToSignalarm = onNewFatalIssuePublished(
  { secrets: [signalarmOwnerApiToken] },
  async (event: CrashlyticsEvent<NewFatalIssuePayload>) => {
    await ringCrashAlarm(createOwnerAlarmRinger(() => signalarmOwnerApiToken.value()), event);
  },
);
