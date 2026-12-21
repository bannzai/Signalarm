import type { Server } from "node:http";
import { once } from "node:events";
import type { Express } from "express";
import { getApps, initializeApp } from "firebase-admin/app";
import { getFirestore, type Firestore } from "firebase-admin/firestore";
import type { Message, TokenMessage } from "firebase-admin/messaging";
import { deleteUserAccount } from "../src/account/deleteAccount.js";
import type { AppCheckEnforcementMode } from "../src/lib/appCheck.js";
import type { Deps } from "../src/lib/deps.js";
import { FCM_UNREGISTERED_ERROR_CODE } from "../src/lib/push.js";

/** ローカルは demo-alarmify のエミュレータで動かす (.claude/rules/firestore-db-rules.md) */
export const PROJECT_ID = "demo-alarmify";
export const TEST_NOW = new Date("2026-09-02T00:00:00Z");
export const VALID_ID_TOKEN = "valid-id-token";
export const VALID_APP_CHECK_TOKEN = "valid-app-check-token";
/** 匿名アカウントの統合で、統合元として渡す匿名ユーザーの ID トークン */
export const ANONYMOUS_ID_TOKEN = "anonymous-id-token";
/** ANONYMOUS_ID_TOKEN を検証した時の uid */
export const ANONYMOUS_UID = "anonymous-uid";

export function emulatorHost(): string {
  const host = process.env.FIRESTORE_EMULATOR_HOST;
  if (!host) {
    throw new Error("FIRESTORE_EMULATOR_HOST が未設定です。npm test から実行してください");
  }
  return host;
}

export function testFirestore(): Firestore {
  if (getApps().length === 0) {
    initializeApp({ projectId: PROJECT_ID });
  }
  return getFirestore();
}

/** テスト間で状態を持ち越さないよう、エミュレータの全ドキュメントを消す */
export async function clearFirestore(): Promise<void> {
  const url = `http://${emulatorHost()}/emulator/v1/projects/${PROJECT_ID}/databases/(default)/documents`;
  const response = await fetch(url, { method: "DELETE" });
  if (!response.ok) {
    throw new Error(`Firestore エミュレータの初期化に失敗しました: ${response.status}`);
  }
}

export interface TestContext {
  deps: Deps;
  uid: string;
  /** sendPush が受け取ったメッセージ (呼び出しごとの配列) */
  sentBatches: Message[][];
  setNow(date: Date): void;
  setAppCheckEnforcementMode(mode: AppCheckEnforcementMode): void;
  failNextPush(): void;
  /** 次の 1 回の送信で、指定した FCM トークン宛てのメッセージだけを失敗させる (端末別の配送結果の確認用) */
  failNextPushForToken(fcmToken: string): void;
  throwNextPush(): void;
  /**
   * 以後のすべての送信で、指定した FCM トークン宛てのメッセージを、FCM が登録されていないと返した失敗にする
   * (アプリの削除などでトークンが恒久的に無効になった端末の再現用)
   */
  unregisterFcmToken(fcmToken: string): void;
  /** Firebase Auth にユーザーが存在するかの応答を差し替える (既定は存在する) */
  setAuthUserExists(exists: boolean): void;
  /** VALID_ID_TOKEN のサインイン方法を差し替える (既定はアプリの初回起動と同じ匿名認証) */
  setSignInProvider(signInProvider: string): void;
  /** deleteUserAccount が Firebase Auth から削除した uid (呼び出し順) */
  deletedAuthUids: string[];
  /** ANONYMOUS_UID のユーザーに今リンクされているプロバイダを差し替える (既定は匿名のまま = 空配列) */
  setAnonymousUserProviderIds(providerIds: string[]): void;
  /** postSlackMessage が受け取った投稿 (呼び出し順) */
  slackMessages: { channel: string; text: string }[];
  /** 次の 1 回の Slack への投稿を失敗させる */
  failNextSlackMessage(): void;
}

/**
 * 既定を enforce にするのは、本番の最終形 (App Check の強制適用) で全フローが通ることを常に検証するため。
 * monitor の挙動を確かめるテストだけが setAppCheckEnforcementMode で切り替える
 */
export function createTestContext(uid = "test-uid"): TestContext {
  let now = TEST_NOW;
  let appCheckEnforcementMode: AppCheckEnforcementMode = "enforce";
  let failNext = false;
  let failNextToken: string | null = null;
  let throwNext = false;
  const unregisteredFcmTokens = new Set<string>();
  let authUserExists = true;
  // アプリは初回起動で匿名認証するため、既存のテストが前提にしてきた状態 (匿名アカウント) を既定にする
  let signInProvider = "anonymous";
  const sentBatches: Message[][] = [];
  const deletedAuthUids: string[] = [];
  let anonymousUserProviderIds: string[] = [];
  const slackMessages: { channel: string; text: string }[] = [];
  let failNextSlack = false;
  const firestore = testFirestore();
  const deps: Deps = {
    firestore,
    sendPush: async (messages) => {
      sentBatches.push(messages);
      if (throwNext) {
        throwNext = false;
        throw new Error("fcm unavailable");
      }
      if (failNext) {
        failNext = false;
        return {
          successCount: 0,
          failureCount: messages.length,
          errors: ["messaging/invalid-registration-token"],
          unregisteredFcmTokens: [],
        };
      }
      const unregistered = messages
        .map((message) => (message as TokenMessage).token)
        .filter((token) => unregisteredFcmTokens.has(token));
      if (unregistered.length > 0) {
        return {
          successCount: messages.length - unregistered.length,
          failureCount: unregistered.length,
          errors: unregistered.map(() => FCM_UNREGISTERED_ERROR_CODE),
          unregisteredFcmTokens: unregistered,
        };
      }
      // 本番の sendEach はメッセージごとに成否を返すため、宛先を絞った失敗も同じ形で再現する
      if (failNextToken !== null) {
        const failed = messages.filter((message) => (message as TokenMessage).token === failNextToken);
        failNextToken = null;
        return {
          successCount: messages.length - failed.length,
          failureCount: failed.length,
          errors: failed.map(() => "messaging/invalid-registration-token"),
          unregisteredFcmTokens: [],
        };
      }
      return { successCount: messages.length, failureCount: 0, errors: [], unregisteredFcmTokens: [] };
    },
    verifyIdToken: async (idToken) => {
      if (idToken === ANONYMOUS_ID_TOKEN) {
        return { uid: ANONYMOUS_UID, signInProvider: "anonymous" };
      }
      if (idToken !== VALID_ID_TOKEN) {
        throw new Error("invalid id token");
      }
      return { uid, signInProvider };
    },
    verifyAppCheckToken: async (appCheckToken) => {
      if (appCheckToken !== VALID_APP_CHECK_TOKEN) {
        throw new Error("invalid app check token");
      }
      return { appId: "1:320409781062:ios:test" };
    },
    appCheckEnforcementMode: () => appCheckEnforcementMode,
    authUserExists: async () => authUserExists,
    // ANONYMOUS_UID 以外は、統合元として渡すテストが無いため Apple をリンク済みとして返す
    authUserProviderIds: async (targetUid) => (targetUid === ANONYMOUS_UID ? anonymousUserProviderIds : ["apple.com"]),
    // Firestore 側の削除は本物を通し、Auth のユーザーの削除だけを記録に置き換える (Auth エミュレータのユーザーを用意しなくて済むようにする)
    deleteUserAccount: (targetUid) =>
      deleteUserAccount(
        {
          firestore,
          auth: {
            deleteUser: async (deletedUid) => {
              deletedAuthUids.push(deletedUid);
            },
            getUser: async () => {
              throw Object.assign(new Error("user not found"), { code: "auth/user-not-found" });
            },
          },
        },
        targetUid,
      ),
    pushDeliveryMode: () => "notification-service",
    postSlackMessage: async (channel, text) => {
      slackMessages.push({ channel, text });
      if (failNextSlack) {
        failNextSlack = false;
        throw new Error("slack unavailable");
      }
    },
    projectId: () => PROJECT_ID,
    now: () => now,
  };
  return {
    deps,
    uid,
    sentBatches,
    setNow: (date) => {
      now = date;
    },
    setAppCheckEnforcementMode: (mode) => {
      appCheckEnforcementMode = mode;
    },
    failNextPush: () => {
      failNext = true;
    },
    failNextPushForToken: (fcmToken) => {
      failNextToken = fcmToken;
    },
    throwNextPush: () => {
      throwNext = true;
    },
    unregisterFcmToken: (fcmToken) => {
      unregisteredFcmTokens.add(fcmToken);
    },
    setAuthUserExists: (exists) => {
      authUserExists = exists;
    },
    setSignInProvider: (provider) => {
      signInProvider = provider;
    },
    deletedAuthUids,
    setAnonymousUserProviderIds: (providerIds) => {
      anonymousUserProviderIds = providerIds;
    },
    slackMessages,
    failNextSlackMessage: () => {
      failNextSlack = true;
    },
  };
}

/**
 * テスト用の HTTP サーバーを 127.0.0.1 に束ねて起動する。
 * supertest の既定 (ポート 0 で待ち受け、127.0.0.1 へ接続) では待ち受けが `::` になり、
 * 同じ番号の IPv4 ポートを別のプロセスが持っていると、そちらへリクエストが飛んでしまう
 */
export async function startTestServer(app: Express): Promise<Server> {
  const server = app.listen(0, "127.0.0.1");
  await once(server, "listening");
  return server;
}

export async function stopTestServer(server: Server): Promise<void> {
  await new Promise<void>((resolve, reject) => {
    server.close((error) => (error ? reject(error) : resolve()));
  });
}
