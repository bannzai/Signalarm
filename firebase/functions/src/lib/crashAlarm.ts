import { onNewFatalIssuePublished } from "firebase-functions/v2/alerts/crashlytics";
import type { CrashlyticsEvent, NewFatalIssuePayload } from "firebase-functions/v2/alerts/crashlytics";
import { createOwnerAlarmRinger, ringOwnerAlarmSafely, signalarmOwnerApiToken } from "./ownerAlarm.js";

/** 新しい致命的なクラッシュを知らせるアラームの題。issueTitle は Crashlytics の issue の題 */
export function crashAlarmTitle(issueTitle: string): string {
  return `Signalarm: 新しい致命的なクラッシュ ${issueTitle}`;
}

/**
 * Crashlytics が新しい致命的な (fatal) issue を見つけた時に、運営者の iPhone のアラームを鳴らす。
 * Slack への転送 (crashlyticsNewFatalIssueToSlack。castle の skill が管理するファイル) とは別の関数にして、そのファイルを手で変えない。
 * regression・velocity では鳴らさない (同じ issue で繰り返し届き得て、月のアラームの件数を使い切るため)。
 * retry は付けない: 再配送されるたびに別のアラームが鳴るため。鳴らせなかった時はログに残して終える
 */
export const crashlyticsNewFatalIssueToSignalarm = onNewFatalIssuePublished(
  { secrets: [signalarmOwnerApiToken], region: "asia-northeast1" },
  async (event: CrashlyticsEvent<NewFatalIssuePayload>) => {
    const issue = event.data?.payload?.issue;
    if (!issue) {
      return;
    }
    await ringOwnerAlarmSafely(
      createOwnerAlarmRinger(() => signalarmOwnerApiToken.value()),
      crashAlarmTitle(issue.title),
      { issueId: issue.id, appId: event.appId },
    );
  },
);
