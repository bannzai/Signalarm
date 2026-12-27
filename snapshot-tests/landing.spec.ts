import { readdirSync } from 'node:fs';
import path from 'node:path';

import { expect, test } from '@playwright/test';

/** 配信するサイトの生成先 (scripts/site/build.mjs の出力)。workflow がテストの前に生成する */
const siteDirectory = path.join(__dirname, '../tmp/site');

// 1280: パソコンの画面の幅の見当。390 × 844: iPhone の標準の大きさの画面。800 は撮る絵に効かない (ページの全体を撮るため)
for (const [viewportName, viewport] of [
  ['desktop', { width: 1280, height: 800 }],
  ['iphone', { width: 390, height: 844 }],
] as const) {
  test.describe(viewportName, () => {
    test.use({ viewport });
    // ページを足した時に基準画像の撮り忘れで落ちるよう、一覧を書かずに生成した全部のページを撮る
    for (const pagePath of readdirSync(siteDirectory, { recursive: true, encoding: 'utf8' }).filter((file) => file.endsWith('.html')).sort()) {
      test(`${pagePath} の見た目が基準画像と一致する`, async ({ page, baseURL }) => {
        // 生成したファイルを返す。無いファイルか配信先ではない宛先を読むとテストが失敗する
        await page.route('**/*', (route) => {
          const url = new URL(route.request().url());
          if (url.origin !== baseURL) {
            throw new Error(`ページが、配信先ではない宛先を読んでいる: ${url}`);
          }
          return route.fulfill({ path: path.join(siteDirectory, decodeURIComponent(url.pathname)) });
        });
        await page.goto(`/${pagePath}`);
        await page.evaluate(() => document.fonts.ready);
        // 0.03: 既定の許容幅 (0.2) は、背景と枠のような近い暗い色の変化を何画素でも見逃すため狭める
        await expect(page).toHaveScreenshot(`${pagePath.replace(/\.html$/, '').replaceAll(path.sep, '-')}-${viewportName}.png`, {
          animations: 'disabled',
          fullPage: true,
          threshold: 0.03,
        });
      });
    }
  });
}
