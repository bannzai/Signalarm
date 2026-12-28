import { onNewFatalIssuePublished } from "firebase-functions/v2/alerts/crashlytics";
import type { CrashlyticsEvent, NewFatalIssuePayload } from "firebase-functions/v2/alerts/crashlytics";
import { createOwnerAlarmRinger, ringOwnerAlarmSafely, signalarmOwnerAPIToken, type RingOwnerAlarm } from "./ownerAlarm.js";

/** 新しい致命的なクラッシュを知らせるアラームの題。issueTitle は Crashlytics の issue の題 */
export function crashAlarmTitle(issueTitle: string): string {
  return `Signalarm: 新しい致命的なクラッシュ ${issueTitle}`;
}

/** 新しい fatal issue のイベント (CrashlyticsEvent<NewFatalIssuePayload>) のうち、アラームに使う部分 */
export interface CrashAlarmEvent {
  /** Firebase のアプリ ID */
  appId: string;
  /** イベントが起きた時刻 (RFC 3339。CloudEvent の time) */
  time: string;
  /** アラートの本体。issue を持たないイベントも受け取れるよう、途中の値を省ける形にする */
  data?: { payload?: { issue?: { id: string; title: string } } };
}

/**
 * イベントの時刻から、アラームを鳴らす時刻までの秒数。API が求める余裕 (受け付けから 30 秒以上先) に、
 * イベントが関数に届くまでの遅れの分を足した値。届くのがこれより遅れたイベントでは API に断られて鳴らない (Slack への転送は別の関数が行う)
 */
export const CRASH_ALARM_DELAY_SECONDS = 120;

/**
 * 新しい fatal issue のイベント 1 件について、ring で運営者のアラームを鳴らす。鳴らしたら true を返す。
 * issue を持たないイベントと、時刻を読めないイベントでは何もせず false を返す。鳴らせなかった時も例外にせず false を返す (ringOwnerAlarmSafely)。
 * 冪等: アラームの id はアプリと issue から、鳴らす時刻はイベントの時刻から決める。同じイベントが重ねて届いても、
 * 鳴る前なら同じ時刻の同じアラームに置き換わり、鳴り終わった後なら過去の時刻として API に断られるため、鳴るのは 1 回
 */
export async function ringCrashAlarm(ring: RingOwnerAlarm, event: CrashAlarmEvent): Promise<boolean> {
  const issue = event.data?.payload?.issue;
  if (!issue || Number.isNaN(Date.parse(event.time))) {
    return false;
  }
  return ringOwnerAlarmSafely(
    ring,
    `crash/${event.appId}/${issue.id}`,
    crashAlarmTitle(issue.title),
    { issueID: issue.id, appID: event.appId },
    new Date(Date.parse(event.time) + CRASH_ALARM_DELAY_SECONDS * 1000),
  );
}

/**
 * Crashlytics が新しい致命的な (fatal) issue を見つけた時に、運営者の iPhone のアラームを鳴らす。
 * Slack への転送 (crashlyticsNewFatalIssueToSlack。castle の skill が管理するファイル) とは別の関数にして、そのファイルを手で変えない。
 * regression・velocity では鳴らさない (同じ issue で繰り返し届き得て、月のアラームの件数を使い切るため)。
 * retry は付けない: 鳴らせなかった時は ringCrashAlarm がログに残して正常に終えるため、再配送で直る失敗が無い。
 * region は index.ts の global options (全関数に共通) に任せる
 */
export const crashlyticsNewFatalIssueToSignalarm = onNewFatalIssuePublished(
  { secrets: [signalarmOwnerAPIToken] },
  async (event: CrashlyticsEvent<NewFatalIssuePayload>) => {
    await ringCrashAlarm(createOwnerAlarmRinger(() => signalarmOwnerAPIToken.value()), event);
  },
);
