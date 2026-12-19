import { Timestamp } from "firebase-admin/firestore";
import { z } from "zod";

/** Firestore のコレクション名。文字列リテラルをコード内へ散らばらせない (.claude/rules/firestore-db-rules.md) */
export const collections = {
  users: "users",
  apiTokens: "apiTokens",
  devices: "devices",
  alarms: "alarms",
  /** 削除処理中のアカウントの目印 (`deletedAccounts/{uid}`) */
  deletedAccounts: "deletedAccounts",
  /** 統合した匿名アカウントの削除が済むまでの記録 (`accountMerges/{匿名アカウントの uid}`) */
  accountMerges: "accountMerges",
  /** 予算通知を Slack へ転送した記録 (`budgetNotifications/{budgetId}`) */
  budgetNotifications: "budgetNotifications",
  /** アプリのお問い合わせフォームから送られた問い合わせ (`contactInquiries/{自動採番 id}`) */
  contactInquiries: "contactInquiries",
} as const;

export const timestampSchema = z.custom<Timestamp>(
  (value) => value instanceof Timestamp,
  { message: "A Firestore Timestamp is required" },
);
