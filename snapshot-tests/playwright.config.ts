import { defineConfig } from '@playwright/test';

/**
 * 公開サイトのページの snapshot テストの Playwright の設定。
 * 基準画像のパスに OS・ブラウザ名を含めないのは、CI (.github/workflows/snapshot-testing.yml) のコンテナで撮ったものだけを使うため。
 */
export default defineConfig({
  testDir: '.',
  outputDir: 'test-results',
  snapshotPathTemplate: '{testDir}/__Snapshots__/landing/{arg}{ext}',
  reporter: 'list',
  use: {
    // 実在しない名前 (.test は予約済み)。landing.spec.ts がこの宛先への読み込みに、生成したサイトのファイルを返す
    baseURL: 'http://landing.test',
    browserName: 'chromium',
  },
});
