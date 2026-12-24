#!/usr/bin/env node
// デザイン案 (redesign-fable-5-2) のアートボード (*.dc.html)・canvas.json・files.txt の生成元。
// 画面に出す情報・操作・文言は今のアプリ (Alarmify/ 配下の各 View と Localizable.xcstrings の英語原文) のままにし、見た目だけを変えている。
// 実行: node design_handoff/redesign-fable-5-2/canvas/build.mjs (冪等。同じ入力から同じファイルを上書きする)
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

/** 生成物を書き出すディレクトリ (このスクリプトと同じ場所) */
const OUT = dirname(fileURLToPath(import.meta.url));

/** 配色。値の説明は ../tokens.md が正 */
const THEMES = {
  dark: {
    suffix: 'Dark', scheme: 'dark',
    bg: '#000000', inset: '#141414', fg: '#F5F5F2',
    fg2: 'rgba(245,245,242,0.78)', fg3: 'rgba(245,245,242,0.60)', fg4: 'rgba(245,245,242,0.36)',
    rule: 'rgba(245,245,242,0.14)', ruleStrong: 'rgba(245,245,242,0.28)',
    signal: '#F97316', signalText: '#F97316', ink: '#0A0A0B', ink2: 'rgba(10,10,11,0.78)', destructive: '#FF6961',
  },
  light: {
    suffix: 'Light', scheme: 'light',
    bg: '#FFFFFF', inset: '#F1F0EC', fg: '#0A0A0B',
    fg2: 'rgba(10,10,11,0.76)', fg3: 'rgba(10,10,11,0.62)', fg4: 'rgba(10,10,11,0.36)',
    rule: 'rgba(10,10,11,0.12)', ruleStrong: 'rgba(10,10,11,0.28)',
    signal: '#F97316', signalText: '#C2410C', ink: '#0A0A0B', ink2: 'rgba(10,10,11,0.78)', destructive: '#D70015',
  },
};

/** 見出し・数字の書体。実装では SF Pro の幅広 (`Font.Width.expanded`) に当たる。カンバスでは Archivo の wdth 125 で代える */
const DISPLAY = "'Archivo', -apple-system, system-ui, sans-serif";
/** 本文の書体。実装ではシステムの既定 (SF Pro Text) */
const BODY = "-apple-system, 'SF Pro Text', system-ui, 'Helvetica Neue', sans-serif";
/** 等幅の書体。トークン・コード・エンドポイントに使う。実装では SF Mono */
const MONO = "ui-monospace, 'SF Mono', Menlo, monospace";

/** アイコンの線画 (24×24 の viewBox の中身)。実装では今の SF Symbols をそのまま使う (../tokens.md の「アイコン」) */
const ICONS = {
  chevronRight: '<path d="m9 18 6-6-6-6"/>',
  chevronLeft: '<path d="m15 18-6-6 6-6"/>',
  check: '<path d="M20 6 9 17l-5-5"/>',
  close: '<path d="M18 6 6 18"/><path d="m6 6 12 12"/>',
  copy: '<rect width="14" height="14" x="8" y="8" rx="2"/><path d="M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2"/>',
  bell: '<path d="M6 8a6 6 0 0 1 12 0c0 7 3 9 3 9H3s3-2 3-9"/><path d="M10.3 21a1.94 1.94 0 0 0 3.4 0"/>',
  key: '<circle cx="7.5" cy="15.5" r="5.5"/><path d="m21 2-9.6 9.6"/><path d="m15.5 7.5 3 3L22 7l-3-3"/>',
  plug: '<path d="M12 22v-5"/><path d="M9 8V2"/><path d="M15 8V2"/><path d="M18 8v5a4 4 0 0 1-4 4h-4a4 4 0 0 1-4-4V8Z"/>',
  alarm: '<circle cx="12" cy="13" r="8"/><path d="M12 9v4l2 2"/><path d="M5 3 2 6"/><path d="m22 6-3-3"/>',
  server: '<rect width="20" height="8" x="2" y="2" rx="2"/><rect width="20" height="8" x="2" y="14" rx="2"/><path d="M6 6h.01"/><path d="M6 18h.01"/>',
  terminal: '<path d="m4 17 6-6-6-6"/><path d="M12 19h8"/>',
  phone: '<rect width="14" height="20" x="5" y="2" rx="2"/><path d="M12 18h.01"/>',
  moon: '<path d="M12 3a6 6 0 0 0 9 9 9 9 0 1 1-9-9Z"/>',
  history: '<path d="M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8"/><path d="M3 3v5h5"/><path d="M12 7v5l4 2"/>',
  sliders: '<path d="M4 6h10"/><path d="M18 6h2"/><circle cx="16" cy="6" r="2"/><path d="M4 18h2"/><path d="M10 18h10"/><circle cx="8" cy="18" r="2"/>',
  external: '<path d="M15 3h6v6"/><path d="M10 14 21 3"/><path d="M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6"/>',
  book: '<path d="M4 19.5v-15A2.5 2.5 0 0 1 6.5 2H20v20H6.5a2.5 2.5 0 0 1 0-5H20"/>',
};

/** 装飾のアイコン 1 つの SVG を返す。`name` は ICONS のキー、`size` は一辺の px、`color` は線の色 */
function icon(name, size, color) {
  return `<svg width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="${color}" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" style="flex-shrink: 0">${ICONS[name]}</svg>`;
}

/** 見出し・数字の書体のインラインスタイルを返す。`size` は px、`weight` は太さ、`lineHeight` は行の高さの倍率 */
function display(size, weight, lineHeight) {
  return `font-family: ${DISPLAY}; font-stretch: 125%; font-weight: ${weight}; font-size: ${size}px; line-height: ${lineHeight}; letter-spacing: -0.01em`;
}

/** セクションのラベル (幅広の大文字の小さな見出し) を返す。`color` は文字色 */
function label(text, color) {
  return `<div style="${display(11, 700, 1.3)}; letter-spacing: 0.08em; text-transform: uppercase; color: ${color}">${text}</div>`;
}

/** 画面の左右 20px の内側に置くセクションのラベルの行を返す */
function sectionLabel(theme, text) {
  return `<div style="padding: 28px 20px 10px; border-bottom: 1px solid ${theme.ruleStrong}">${label(text, theme.fg3)}</div>`;
}

/** 画面上端のセーフエリアの余白 (ステータスバーは描かない) */
function safeArea() {
  return '<div style="height: 54px; flex-shrink: 0"></div>';
}

/**
 * 罫線で区切る 1 行を返す。`href` があれば遷移するリンク、無ければボタンにする。
 * `opts`: iconName (左のアイコン)、value (右の値)、chevron (右の矢印)、mono (値を等幅にする)、color (ラベルの色)、href (遷移先のアートボード)
 */
function row(theme, text, opts) {
  const inner = `${opts.iconName ? icon(opts.iconName, 20, theme.fg3) : ''}<span style="flex-grow: 1; font-size: 17px; line-height: 22px; color: ${opts.color ?? theme.fg}; text-align: left">${text}</span>${opts.value ? `<span style="font-size: ${opts.mono ? 13 : 17}px; color: ${theme.fg3}; ${opts.mono ? `font-family: ${MONO};` : ''} font-variant-numeric: tabular-nums">${opts.value}</span>` : ''}${opts.chevron ? icon('chevronRight', 16, theme.fg4) : ''}`;
  const style = `display: flex; align-items: center; gap: 14px; min-height: 56px; padding: 0 20px; border: 0; border-bottom: 1px solid ${theme.rule}; background: none; font-family: ${BODY}; width: 100%; box-sizing: border-box`;
  return opts.href ? `<a href="${opts.href}" style="${style}">${inner}</a>` : `<button type="button" style="${style}">${inner}</button>`;
}

/** 主ボタン (文字色の塗りの丸ボタン)。1 画面に 1 つ。`iconName` は左のアイコン (任意) */
function primaryButton(theme, text, iconName) {
  return `<button type="button" style="display: flex; align-items: center; justify-content: center; gap: 10px; width: 100%; min-height: 56px; padding: 8px 20px; border: 0; border-radius: 28px; background: ${theme.fg}; color: ${theme.bg}; font-family: ${BODY}; font-size: 17px; font-weight: 600; line-height: 22px">${iconName ? icon(iconName, 20, theme.bg) : ''}${text}</button>`;
}

/** 副ボタン (枠だけの丸ボタン)。`height` は px、`color` は文字の色。枠も同じ色にするが、`color` が本文の色 (`theme.fg`) の時だけ枠を `theme.ruleStrong` に弱める */
function secondaryButton(theme, text, height, color) {
  return `<button type="button" style="display: flex; align-items: center; justify-content: center; gap: 8px; width: 100%; min-height: ${height}px; padding: 0 18px; border: 1.5px solid ${color === theme.fg ? theme.ruleStrong : color}; border-radius: ${height / 2}px; background: none; color: ${color}; font-family: ${BODY}; font-size: 16px; font-weight: 600">${text}</button>`;
}

/** テキストだけのボタン (オンボーディングの「Not now」等) */
function textButton(theme, text) {
  return `<button type="button" style="width: 100%; min-height: 44px; border: 0; background: none; color: ${theme.fg3}; font-family: ${BODY}; font-size: 17px">${text}</button>`;
}

/** コードの紙片。等幅のコードと、右上の「Copy」。`wraps` が false のコードは折り返さず、横にはみ出す分は紙片の中で横にスクロールする (スクロールバーは出さない) */
function codeSlip(theme, code, wraps) {
  return `<div style="background: ${theme.inset}; border-radius: 6px; padding: 12px 14px 14px; display: flex; flex-direction: column; gap: 6px">
  <div style="display: flex; justify-content: flex-end"><button type="button" style="display: flex; align-items: center; gap: 6px; min-height: 28px; border: 0; background: none; color: ${theme.fg}; font-family: ${BODY}; font-size: 14px; font-weight: 600; padding: 0">${icon('copy', 15, theme.fg)}Copy</button></div>
  <pre style="margin: 0; font-family: ${MONO}; font-size: 12.5px; line-height: 19px; color: ${theme.fg2}; white-space: ${wraps ? 'pre-wrap' : 'pre'}; overflow-wrap: anywhere; overflow-x: auto; scrollbar-width: none">${code}</pre>
</div>`;
}

/** 押し込んで進んだ画面の上端。戻るボタンと、幅広の書体の題。`backHref` は戻り先、`trailing` は右端に置く要素 (任意) */
function pushedHeader(theme, title, backHref, trailing) {
  return `${safeArea()}
<div style="display: flex; align-items: center; justify-content: space-between; height: 44px; padding: 0 8px; flex-shrink: 0">
  <a href="${backHref}" aria-label="Back" style="display: flex; align-items: center; justify-content: center; width: 44px; height: 44px">${icon('chevronLeft', 24, theme.fg)}</a>
  ${trailing ?? ''}
</div>
<h1 style="margin: 0; padding: 8px 20px 4px; ${display(30, 800, 1.1)}; color: ${theme.fg}">${title}</h1>`;
}

/** アートボード 1 枚の HTML 全体を返す。`height` はアートボードの高さ (px)、`body` は画面の中身 */
function page(theme, title, height, body) {
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>${title}</title>
<script src="./support.js"></script>
</head>
<body>
<x-dc>
<helmet>
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Archivo:wdth,wght@62..125,100..900&display=swap">
<style>
body{margin:0;background:${theme.bg};color-scheme:${theme.scheme};-webkit-font-smoothing:antialiased}
a{color:inherit;text-decoration:none}a:hover{color:inherit}
*{box-sizing:border-box}
</style>
</helmet>
<div data-root style="width: ${PHONE_WIDTH}px; height: ${height}px; background: ${theme.bg}; color: ${theme.fg}; font-family: ${BODY}; display: flex; flex-direction: column">
${body}
</div>
</x-dc>
<script type="text/x-dc" data-dc-script data-props='{"$preview":{"width":${PHONE_WIDTH},"height":${height}}}'>
class Component extends DCLogic {
renderVals() {
return {};
}
}
</script>
</body>
</html>
`;
}

/** オンボーディングの上端。左に段階のラベル、右に 4 つの点の進捗。`step` は 1〜4 (今いる画面) */
function onboardingTop(theme, stepLabel, step) {
  return `${safeArea()}
<div style="display: flex; align-items: center; justify-content: space-between; height: 44px; padding: 0 24px; flex-shrink: 0">
  ${label(stepLabel, theme.signalText)}
  <div style="display: flex; gap: 6px" role="img" aria-label="Screen ${step} of 4">${[1, 2, 3, 4].map((dotStep) => `<div style="width: ${dotStep === step ? 24 : 8}px; height: 8px; border-radius: 4px; background: ${dotStep <= step ? theme.fg : theme.ruleStrong}"></div>`).join('')}</div>
</div>`;
}

/** オンボーディングの見出しとリード文 */
function onboardingHeading(theme, title, lead) {
  return `<div style="padding: 20px 24px 0; display: flex; flex-direction: column; gap: 14px">
  <h1 style="margin: 0; ${display(36, 800, 1.08)}; color: ${theme.fg}">${title}</h1>
  <p style="margin: 0; font-size: 17px; line-height: 25px; color: ${theme.fg2}">${lead}</p>
</div>`;
}

/** オンボーディングの下端のボタン群。`buttons` は上から並べる HTML */
function onboardingButtons(buttons) {
  return `<div style="flex-grow: 1; min-height: 24px"></div>
<div style="padding: 0 20px 34px; display: flex; flex-direction: column; gap: 4px; flex-shrink: 0">${buttons}</div>`;
}

/** 路線図の 1 駅。`last` は最後の駅 (鳴る駅。橙の塗りにし、下へ続く線を描かない) */
function routeStop(theme, iconName, title, subtitle, monoSubtitle, last) {
  return `<div style="display: flex; gap: 18px">
  <div style="display: flex; flex-direction: column; align-items: center; width: 44px; flex-shrink: 0">
    <div style="width: 44px; height: 44px; border-radius: 22px; display: flex; align-items: center; justify-content: center; ${last ? `background: ${theme.signal}` : `border: 1.5px solid ${theme.ruleStrong}`}">${icon(iconName, 20, last ? theme.ink : theme.fg)}</div>
    ${last ? '' : `<div style="width: 1.5px; flex-grow: 1; min-height: 28px; background: ${theme.ruleStrong}"></div>`}
  </div>
  <div style="padding: 1px 0 ${last ? 0 : 26}px; display: flex; flex-direction: column; gap: 3px; min-width: 0">
    <div style="font-size: 17px; font-weight: 600; line-height: 22px; color: ${theme.fg}">${title}</div>
    <div style="font-size: 13px; line-height: 18px; color: ${theme.fg3}; ${monoSubtitle ? `font-family: ${MONO}` : ''}">${subtitle}</div>
  </div>
</div>`;
}

/** オンボーディング 1: コンセプト */
function onboardingConcept(theme, height) {
  return page(theme, 'Onboarding: concept', height, `${onboardingTop(theme, 'Signalarm', 1)}
${onboardingHeading(theme, 'Ring a real alarm with an HTTP request', 'Send one HTTP request from your service and this iPhone rings. Not a notification but an alarm that cuts through Silent mode and Focus even when the app is closed.')}
<div style="padding: 32px 24px 0; display: flex; flex-direction: column">
${routeStop(theme, 'server', 'Your service', 'GitHub Actions · Home Assistant · cron', false, false)}
${routeStop(theme, 'terminal', 'Signalarm API', 'POST /v1/alarms', true, false)}
${routeStop(theme, 'bell', 'This iPhone rings', 'AlarmKit alarm on the Lock Screen', false, true)}
</div>
${onboardingButtons(`${primaryButton(theme, 'Get started')}<div style="height: 44px"></div>`)}`);
}

/** 権限の画面で、その権限で何ができるかを罫線の 3 行で示す */
function permissionList(theme, iconName, title, lines) {
  return `<div style="padding: 32px 24px 0">
  <div style="display: flex; align-items: center; gap: 12px; padding-bottom: 14px; border-bottom: 1px solid ${theme.ruleStrong}">${icon(iconName, 22, theme.fg)}<div style="${display(15, 700, 1.3)}; color: ${theme.fg}">${title}</div></div>
  ${lines.map((line) => `<div style="display: flex; align-items: center; gap: 14px; min-height: 54px; border-bottom: 1px solid ${theme.rule}">${icon('check', 18, theme.signalText)}<div style="font-size: 16px; line-height: 21px; color: ${theme.fg2}">${line}</div></div>`).join('\n  ')}
</div>`;
}

/** オンボーディング 2: アラームの許可 */
function onboardingAlarms(theme, height) {
  return page(theme, 'Onboarding: allow alarms', height, `${onboardingTop(theme, 'Step 1 of 3', 2)}
${onboardingHeading(theme, 'Allow alarms', 'Signalarm rings through AlarmKit, the same system as the built-in Clock. Nothing can ring without this permission.')}
${permissionList(theme, 'bell', 'What alarms can do', ['Ring in Silent mode and every Focus', 'Show full screen on the Lock Screen', 'Keep ringing until you stop them'])}
${onboardingButtons(`${primaryButton(theme, 'Allow alarms')}${textButton(theme, 'Not now')}`)}`);
}

/** オンボーディング 3: 通知の許可 */
function onboardingPush(theme, height) {
  return page(theme, 'Onboarding: allow notifications', height, `${onboardingTop(theme, 'Step 2 of 3', 3)}
${onboardingHeading(theme, 'Allow notifications', "Alarm requests from your services reach this iPhone as notifications. If you don't allow them, alarms from your services won't ring.")}
${permissionList(theme, 'phone', 'What push is used for', ['Deliver alarm requests from your services', 'Schedule the alarm in the background', 'No marketing and no unrelated banners'])}
${onboardingButtons(`${primaryButton(theme, 'Allow notifications')}${textButton(theme, 'Not now')}`)}`);
}

/** 見本のトークンの prefix (一覧・履歴に出す先頭の 8 文字)。実在しない値 */
const SAMPLE_PREFIX = 'alm_9f2c';
/** 見本のトークンの平文。実在しない値 */
const SAMPLE_SECRET = `${SAMPLE_PREFIX}EXAMPLEEXAMPLEEXAMPLEEXAMPLE`;
/** curl の例。形は Alarmify/API/APIToken.swift の `APITokenUsageExample.curl` と同じ */
const SAMPLE_CURL = `curl -X POST https://api.signalarm.app/v1/alarms -H 'Authorization: Bearer ${SAMPLE_SECRET}' -H 'Content-Type: application/json' -d '{"fire_in":60,"title":"Hello from curl"}'`;

/** curl の例の下に出す、いつ鳴るかの注記 */
function fireTimeNote(theme) {
  return `<p style="margin: 0; font-size: 13px; line-height: 18px; color: ${theme.fg3}">Send this command and this iPhone's alarm rings 1 minute later. Sent now, it rings at 7:31:05 AM.</p>`;
}

/** オンボーディング 4: 最初の API トークン */
function onboardingToken(theme, height) {
  return page(theme, 'Onboarding: first API token', height, `${onboardingTop(theme, 'Step 3 of 3', 4)}
${onboardingHeading(theme, 'Your first API token', "Run the curl command below and this iPhone's alarm rings.")}
<div style="padding: 24px 24px 0; display: flex; flex-direction: column; gap: 14px">
  <div style="border-top: 2px solid ${theme.signal}; padding-top: 12px; display: flex; flex-direction: column; gap: 8px">
    ${label('Token', theme.fg3)}
    <div style="font-family: ${MONO}; font-size: 15px; line-height: 21px; color: ${theme.fg}; overflow-wrap: anywhere">${SAMPLE_SECRET}</div>
    <div style="display: flex; align-items: center; justify-content: space-between">
      <div style="font-size: 13px; color: ${theme.fg3}">Saved on this iPhone</div>
      <div style="width: 96px">${secondaryButton(theme, `${icon('copy', 15, theme.fg)}Copy`, 36, theme.fg)}</div>
    </div>
  </div>
  ${codeSlip(theme, SAMPLE_CURL, true)}
  ${fireTimeNote(theme)}
</div>
${onboardingButtons(`${primaryButton(theme, 'Send the same request from this iPhone', 'bell')}${textButton(theme, 'Go to home')}`)}`);
}

/** ホームの履歴 1 行。左に時刻と日付の列、右にタイトル・状態・送信元のトークン */
function historyRow(theme, time, date, title, status, prefix) {
  return `<div style="display: flex; gap: 16px; padding: 14px 20px; border-bottom: 1px solid ${theme.rule}">
  <div style="width: 92px; flex-shrink: 0; display: flex; flex-direction: column; gap: 2px; white-space: nowrap">
    <div style="${display(15, 700, 1.4)}; font-variant-numeric: tabular-nums; color: ${theme.fg}">${time}</div>
    <div style="font-size: 12px; line-height: 16px; color: ${theme.fg3}">${date}</div>
  </div>
  <div style="min-width: 0; flex-grow: 1; display: flex; flex-direction: column; gap: 3px">
    <div style="font-size: 16px; font-weight: 600; line-height: 21px; color: ${theme.fg}; white-space: nowrap; overflow: hidden; text-overflow: ellipsis">${title}</div>
    <div style="display: flex; justify-content: space-between; gap: 8px; font-size: 13px; line-height: 18px; color: ${theme.fg3}"><span>${status}</span><span style="font-family: ${MONO}; font-size: 12px">${prefix}</span></div>
  </div>
</div>`;
}

/** ホーム。次に鳴るアラームの帯・登録済みのアラームの行・直近の履歴・連携の行 */
function home(theme, height) {
  return page(theme, 'Home', height, `${safeArea()}
<div style="display: flex; align-items: center; justify-content: space-between; height: 52px; padding: 0 8px 0 20px; flex-shrink: 0">
  <h1 style="margin: 0; ${display(22, 800, 1.2)}; color: ${theme.fg}">Signalarm</h1>
  <a href="Settings${theme.suffix}.dc.html" aria-label="Settings" style="display: flex; align-items: center; justify-content: center; width: 44px; height: 44px">${icon('sliders', 22, theme.fg)}</a>
</div>
<div style="background: ${theme.signal}; color: ${theme.ink}; padding: 20px 20px 22px; margin-top: 8px">
  <div style="display: flex; justify-content: space-between; align-items: baseline">${label('Next alarm', theme.ink)}<div style="font-size: 13px; color: ${theme.ink2}">Rings in 42 min</div></div>
  <div style="display: flex; align-items: baseline; gap: 10px; margin-top: 16px"><div style="${display(84, 800, 0.9)}; font-variant-numeric: tabular-nums">07:30</div><div style="${display(20, 700, 1)}">AM</div></div>
  <div style="font-size: 15px; line-height: 20px; color: ${theme.ink2}; margin-top: 12px">Today</div>
  <div style="font-size: 20px; font-weight: 600; line-height: 25px; margin-top: 4px">Deploy to production finished</div>
  <div style="display: inline-flex; align-items: center; height: 24px; padding: 0 8px; margin-top: 12px; border: 1.5px solid ${theme.ink}; border-radius: 4px; font-family: ${MONO}; font-size: 12px">${SAMPLE_PREFIX}</div>
</div>
${row(theme, 'Scheduled alarms', { iconName: 'alarm', value: '2', chevron: true })}
${sectionLabel(theme, 'Recent alarms')}
${historyRow(theme, '7:30 AM', 'Dec 24', 'Deploy to production finished', 'Scheduled on this iPhone', SAMPLE_PREFIX)}
${historyRow(theme, '6:12 AM', 'Dec 24', 'Nightly backup finished', 'Rang', SAMPLE_PREFIX)}
${historyRow(theme, '11:48 PM', 'Dec 23', 'Front door opened', 'Skipped for quiet hours', SAMPLE_PREFIX)}
${row(theme, 'Older alarms are kept in Pro', { color: theme.fg3, chevron: true, href: `Paywall${theme.suffix}.dc.html` })}
${sectionLabel(theme, 'Connect')}
${row(theme, 'API tokens', { iconName: 'key', value: '1', chevron: true, href: `Tokens${theme.suffix}.dc.html` })}
${row(theme, 'Integration recipes', { iconName: 'plug', chevron: true, href: `Recipes${theme.suffix}.dc.html` })}
<div style="height: 40px; flex-shrink: 0"></div>`);
}

/** 枠だけの小さな札。レシピの名前・ペイウォールの「Best value」に使う。`color` は文字の色、`borderColor` は枠の色 */
function chip(text, color, borderColor) {
  return `<span style="display: inline-flex; align-items: center; height: 28px; padding: 0 10px; border: 1px solid ${borderColor}; border-radius: 4px; font-size: 13px; line-height: 1; color: ${color}; white-space: nowrap">${text}</span>`;
}

/** API トークン。発行済みのトークン 1 件と、新しいトークンの発行 */
function tokens(theme, height) {
  return page(theme, 'API tokens', height, `${pushedHeader(theme, 'API tokens', `Home${theme.suffix}.dc.html`)}
${sectionLabel(theme, 'Tokens')}
<div style="padding: 18px 20px 22px; display: flex; flex-direction: column; gap: 16px; border-bottom: 1px solid ${theme.ruleStrong}">
  <div style="display: flex; justify-content: space-between; align-items: flex-start; gap: 12px">
    <div style="display: flex; flex-direction: column; gap: 4px; min-width: 0">
      <div style="${display(20, 700, 1.2)}; color: ${theme.fg}">GitHub Actions</div>
      <div style="font-family: ${MONO}; font-size: 15px; line-height: 20px; color: ${theme.fg2}">${SAMPLE_PREFIX}</div>
      <div style="font-size: 13px; line-height: 18px; color: ${theme.fg3}">Created Dec 12</div>
      <div style="font-size: 13px; line-height: 18px; color: ${theme.fg3}">Last used Dec 24, 6:12 AM</div>
    </div>
    <div style="width: 92px; flex-shrink: 0">${secondaryButton(theme, 'Revoke', 44, theme.destructive)}</div>
  </div>
  <button type="button" style="display: flex; align-items: center; gap: 10px; min-height: 44px; padding: 0; border: 0; border-top: 1px solid ${theme.rule}; border-bottom: 1px solid ${theme.rule}; background: none; font-family: ${BODY}; width: 100%">${icon('moon', 18, theme.fg3)}<span style="flex-grow: 1; text-align: left; font-size: 15px; color: ${theme.fg}">Quiet 11:00 PM–7:00 AM (Asia/Tokyo)</span>${icon('chevronRight', 16, theme.fg4)}</button>
  ${secondaryButton(theme, `${icon('copy', 16, theme.fg)}Copy token`, 44, theme.fg)}
  ${codeSlip(theme, SAMPLE_CURL, true)}
  <p style="margin: 0; font-size: 13px; line-height: 18px; color: ${theme.fg3}">Send this command and this iPhone's alarm rings 1 minute later. Sent now, it rings at 7:31:05 AM.</p>
  <div style="display: flex; flex-wrap: wrap; align-items: center; gap: 8px">
    <span style="font-size: 15px; color: ${theme.fg3}">Recipes</span>
    <a href="RecipeDetail${theme.suffix}.dc.html" style="display: inline-flex; min-height: 44px; align-items: center">${chip('GitHub Actions', theme.fg2, theme.ruleStrong)}</a>
    <a href="Recipes${theme.suffix}.dc.html" style="display: inline-flex; min-height: 44px; align-items: center">${chip('Home Assistant', theme.fg2, theme.ruleStrong)}</a>
    <a href="Recipes${theme.suffix}.dc.html" style="display: inline-flex; min-height: 44px; align-items: center">${chip('Shortcuts', theme.fg2, theme.ruleStrong)}</a>
  </div>
</div>
<div style="padding: 22px 20px 0; display: flex; flex-direction: column; gap: 12px">
  <label style="display: flex; flex-direction: column; gap: 0"><span style="position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%)">Token name</span><input type="text" placeholder="Name (optional, e.g. GitHub Actions)" style="height: 52px; padding: 0; border: 0; border-bottom: 1.5px solid ${theme.ruleStrong}; background: none; color: ${theme.fg}; font-family: ${BODY}; font-size: 17px; outline-offset: 4px"></label>
  ${secondaryButton(theme, 'Issue a token', 52, theme.fg)}
  <p style="margin: 0; font-size: 13px; line-height: 18px; color: ${theme.fg3}; text-align: center">The free plan includes one token and 50 alarms a month</p>
</div>
<div style="height: 40px; flex-shrink: 0"></div>`);
}

/** 連携レシピの一覧の 1 行。名前と要約 */
function recipeRow(theme, name, summary, href) {
  const inner = `<span style="flex-grow: 1; min-width: 0; display: flex; flex-direction: column; gap: 3px; text-align: left"><span style="font-size: 17px; font-weight: 600; line-height: 22px; color: ${theme.fg}">${name}</span><span style="font-size: 13px; line-height: 18px; color: ${theme.fg3}">${summary}</span></span>${icon('chevronRight', 16, theme.fg4)}`;
  const style = `display: flex; align-items: center; gap: 12px; padding: 14px 20px; border: 0; border-bottom: 1px solid ${theme.rule}; background: none; font-family: ${BODY}; width: 100%`;
  return href ? `<a href="${href}" style="${style}">${inner}</a>` : `<button type="button" style="${style}">${inner}</button>`;
}

/** 連携レシピ (一覧) */
function recipes(theme, height) {
  return page(theme, 'Integration recipes', height, `${pushedHeader(theme, 'Integration recipes', `Home${theme.suffix}.dc.html`)}
<p style="margin: 0; padding: 10px 20px 20px; font-size: 16px; line-height: 23px; color: ${theme.fg2}; border-bottom: 1px solid ${theme.ruleStrong}">Every recipe ends with one request to <span style="font-family: ${MONO}; font-size: 14px">POST /v1/alarms</span>. Snippets already carry your token.</p>
${recipeRow(theme, 'cron / shell', 'One curl line for scripts, crontab and CI jobs')}
${recipeRow(theme, 'GitHub Actions', 'Ring when a workflow finishes or fails', `RecipeDetail${theme.suffix}.dc.html`)}
${recipeRow(theme, 'Home Assistant', 'A rest_command you can call from any automation')}
${recipeRow(theme, 'Shortcuts', "The 'Get Contents of URL' action, for Shortcuts automations")}
${recipeRow(theme, 'Grafana', 'A webhook contact point that rings when an alert fires')}
${recipeRow(theme, 'Uptime Kuma', 'A webhook notification that rings when a monitor goes down')}
${sectionLabel(theme, 'Reference')}
${row(theme, 'API reference', { iconName: 'book', chevron: true })}
<div style="height: 40px; flex-shrink: 0"></div>`);
}

/** レシピの手順の 1 行。幅広の数字と手順の文 */
function recipeStep(theme, number, text) {
  return `<div style="display: flex; gap: 16px; padding: 14px 20px; border-bottom: 1px solid ${theme.rule}"><div style="${display(20, 800, 1.1)}; color: ${theme.signalText}; width: 20px; flex-shrink: 0">${number}</div><div style="font-size: 15px; line-height: 21px; color: ${theme.fg2}">${text}</div></div>`;
}

/** レシピのスニペット 1 つ。ファイル名・設定項目名の見出し (大文字にしない) とコード */
function recipeSnippet(theme, snippetLabel, code) {
  return `<div style="padding: 22px 20px 0; display: flex; flex-direction: column; gap: 8px"><div style="font-family: ${MONO}; font-size: 13px; line-height: 18px; color: ${theme.fg3}">${snippetLabel}</div>${codeSlip(theme, code, false)}</div>`;
}

/** 連携レシピ (GitHub Actions の詳細) */
function recipeDetail(theme, height) {
  return page(theme, 'Recipe: GitHub Actions', height, `${pushedHeader(theme, 'GitHub Actions', `Recipes${theme.suffix}.dc.html`, `<a href="https://signalarm.app/recipes/github-actions" aria-label="Open this recipe on the web" style="display: flex; align-items: center; justify-content: center; width: 44px; height: 44px">${icon('external', 22, theme.fg)}</a>`)}
${sectionLabel(theme, 'Steps')}
${recipeStep(theme, '1', "Store the token as the repository secret 'SIGNALARM_TOKEN'. 'gh secret set' prompts for the value, so the token stays out of your shell history.")}
${recipeStep(theme, '2', "Add the step at the end of the job. 'if: always()' also rings after a failure; 'if: failure()' rings only when something broke.")}
${recipeSnippet(theme, 'gh secret set', 'gh secret set SIGNALARM_TOKEN')}
${recipeSnippet(theme, 'API token (paste at the prompt)', SAMPLE_SECRET)}
${recipeSnippet(theme, '.github/workflows/deploy.yml', `      - name: Ring my iPhone
        if: always()
        env:
          SIGNALARM_TOKEN: \${{ secrets.SIGNALARM_TOKEN }}
          WORKFLOW: \${{ github.workflow }}
          STATUS: \${{ job.status }}
        run: |
          curl -sS --fail-with-body -X POST https://api.signalarm.app/v1/alarms \\
            -H "Authorization: Bearer $SIGNALARM_TOKEN" \\
            -H "Content-Type: application/json" \\
            -d "$(jq -cn --arg title "$WORKFLOW: $STATUS" '{fire_in: 0, title: $title}')"`
    // カンバスは `{{ path }}` を値の差し込みとして読む (カンバスの型の reference/format.md「Holes」) ため、GitHub Actions の `${{ }}` の
    // 2 つの `{` の間に空の要素を挟む。カンバスの実行時のコード (カンバスの型の dc-runtime.js) は、雛形を HTML として読んだ後の
    // 文字のノード 1 つずつを `{{…}}` で分けるので、ノードが分かれていれば差し込みとして読まれない (文字参照 `&#123;` は
    // HTML として読んだ時点で `{` に戻るため効かない)。support.js はカンバスが配るファイルで手元には無く、カンバスの画面での
    // 表示は目で確かめていない。確かめたのは上のコードの読み取りと、手元のブラウザで撮った png/RecipeDetail*.png の表示
    .replaceAll('{{', '{<span></span>{'))}
<div style="height: 40px; flex-shrink: 0"></div>`);
}

/** 設定。プラン・権限・アカウント・法務情報・アカウントの削除 */
function settings(theme, height) {
  return page(theme, 'Settings', height, `${pushedHeader(theme, 'Settings', `Home${theme.suffix}.dc.html`)}
${sectionLabel(theme, 'Plan')}
${row(theme, 'Plan', { value: 'Free' })}
${row(theme, 'Alarms registered this month', { value: '12 / 50' })}
<div style="padding: 16px 20px 0">${primaryButton(theme, 'Upgrade to Pro')}</div>
${sectionLabel(theme, 'Permissions')}
${row(theme, 'Alarms', { value: 'Allowed' })}
${row(theme, 'Notifications', { value: 'Allowed' })}
${sectionLabel(theme, 'Account')}
<div style="display: flex; flex-direction: column; gap: 4px; padding: 12px 20px; border-bottom: 1px solid ${theme.rule}"><div style="font-size: 17px; line-height: 22px; color: ${theme.fg}">Account ID</div><div style="font-family: ${MONO}; font-size: 13px; line-height: 18px; color: ${theme.fg3}; overflow-wrap: anywhere">uidEXAMPLEEXAMPLEEXAMPLEEXAM</div></div>
<div style="display: flex; flex-direction: column; gap: 10px; padding: 16px 20px; border-bottom: 1px solid ${theme.rule}">
  <button type="button" style="width: 100%; min-height: 50px; border: 0; border-radius: 25px; background: ${theme.fg}; color: ${theme.bg}; font-family: ${BODY}; font-size: 17px; font-weight: 600">Sign in with Apple</button>
  <p style="margin: 0; font-size: 13px; line-height: 18px; color: ${theme.fg3}">Sign in to use the same API token on multiple iPhones or to move to a new iPhone. On the free plan, alarms ring only on the iPhone added to this account most recently.</p>
</div>
${row(theme, 'Contact Us', { chevron: true })}
${sectionLabel(theme, 'Legal')}
${row(theme, 'Terms of Use', { chevron: true })}
${row(theme, 'Privacy Policy', { chevron: true })}
${row(theme, 'Legal Notice', { chevron: true })}
${row(theme, 'Open Source Licenses', { chevron: true })}
<div style="height: 28px; flex-shrink: 0"></div>
${row(theme, 'Delete Account', { color: theme.destructive })}
<div style="height: 40px; flex-shrink: 0"></div>`);
}

/** ペイウォールの利点 1 行 */
function benefit(theme, iconName, text) {
  return `<div style="display: flex; align-items: center; gap: 14px; min-height: 50px; border-bottom: 1px solid ${theme.rule}">${icon(iconName, 20, theme.fg)}<div style="font-size: 16px; line-height: 21px; color: ${theme.fg}">${text}</div></div>`;
}

/** ペイウォールのプラン 1 つ。横に 2 つ並べる。`selected` は選択中 (太い枠と塗りの丸) */
function planTile(theme, name, price, period, note, selected, bestValue) {
  return `<button type="button" aria-pressed="${selected}" style="display: flex; flex-direction: column; align-items: flex-start; gap: 6px; padding: 14px; min-height: 168px; border: ${selected ? `2px solid ${theme.fg}` : `1px solid ${theme.ruleStrong}`}; border-radius: 8px; background: none; color: ${theme.fg}; font-family: ${BODY}; text-align: left; width: 100%">
  <span style="display: flex; align-items: center; justify-content: space-between; width: 100%"><span style="${display(13, 700, 1.3)}; letter-spacing: 0.04em; text-transform: uppercase">${name}</span><span style="width: 20px; height: 20px; border-radius: 10px; border: 1.5px solid ${selected ? theme.fg : theme.ruleStrong}; display: flex; align-items: center; justify-content: center">${selected ? `<span style="width: 10px; height: 10px; border-radius: 5px; background: ${theme.fg}"></span>` : ''}</span></span>
  <span style="${display(26, 800, 1.1)}; font-variant-numeric: tabular-nums; margin-top: 6px">${price}</span>
  <span style="font-size: 13px; line-height: 18px; color: ${theme.fg3}">${period}</span>
  <span style="font-size: 13px; line-height: 18px; color: ${theme.fg2}">${note}</span>
  ${bestValue ? `<span style="margin-top: auto">${chip('Best value', theme.signalText, theme.signalText)}</span>` : ''}
</button>`;
}

/** ペイウォール (設定から開いた時の文脈) */
function paywall(theme, height) {
  return page(theme, 'Paywall', height, `${safeArea()}
<div style="display: flex; justify-content: flex-end; height: 44px; padding: 0 8px; flex-shrink: 0"><a href="Settings${theme.suffix}.dc.html" aria-label="Close" style="display: flex; align-items: center; justify-content: center; width: 44px; height: 44px">${icon('close', 22, theme.fg)}</a></div>
<div style="padding: 4px 24px 0; display: flex; flex-direction: column; gap: 12px">
  ${label('Signalarm Pro', theme.signalText)}
  <h1 style="margin: 0; ${display(30, 800, 1.1)}; color: ${theme.fg}">More services and every alarm kept</h1>
  <p style="margin: 0; font-size: 15px; line-height: 21px; color: ${theme.fg2}">The free plan includes one token and 50 alarms a month. Pro includes 1000 alarms a month with unlimited tokens and history.</p>
</div>
<div style="margin: 20px 24px 0; border-top: 1px solid ${theme.ruleStrong}">
${benefit(theme, 'key', 'A token for every service')}
${benefit(theme, 'alarm', '1000 alarms a month')}
${benefit(theme, 'history', 'Full alarm history')}
${benefit(theme, 'phone', 'Rings on all your iPhones')}
</div>
<div style="display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 12px; padding: 20px 24px 0">
${planTile(theme, 'Yearly', '$14.99', 'per year', '$1.25 a month billed yearly', true, true)}
${planTile(theme, 'Monthly', '$1.99', 'per month', 'Cancel anytime', false, false)}
</div>
<div style="padding: 20px 24px 0; display: flex; flex-direction: column; gap: 12px">
  ${primaryButton(theme, 'Continue with Yearly')}
  <p style="margin: 0; font-size: 13px; line-height: 18px; color: ${theme.fg2}; text-align: center">Pro requires Sign in with Apple. Your email and name aren't requested.</p>
  <p style="margin: 0; font-size: 12px; line-height: 17px; color: ${theme.fg3}; text-align: center">Renews automatically until you cancel it in the iPhone Settings app under your name > Subscriptions. Prices shown in your local currency.</p>
</div>
<div style="display: flex; justify-content: center; flex-wrap: wrap; gap: 0 20px; padding: 8px 24px 24px; font-size: 13px; color: ${theme.fg3}">
  ${['Restore', 'Terms', 'Privacy', 'Legal notice'].map((text) => `<button type="button" style="min-height: 44px; padding: 0; border: 0; background: none; color: ${theme.fg3}; font-family: ${BODY}; font-size: 13px; text-decoration: underline; text-underline-offset: 3px">${text}</button>`).join('')}
</div>`);
}

/**
 * アートボードの並び。`stem` はファイル名の幹 (配色の接尾辞の前)、`row` はカンバスの段 (0: オンボーディング、1: アプリの画面)。
 * 入口のアートボード (ダークのコンセプト) だけはカンバスの決まりで `Main` という名前にする
 */
const BOARDS = [
  { stem: 'OnboardingConcept', title: 'Onboarding 1: Concept', row: 0, render: onboardingConcept },
  { stem: 'OnboardingAlarms', title: 'Onboarding 2: Allow alarms', row: 0, render: onboardingAlarms },
  { stem: 'OnboardingPush', title: 'Onboarding 3: Allow notifications', row: 0, render: onboardingPush },
  { stem: 'OnboardingToken', title: 'Onboarding 4: First API token', row: 0, render: onboardingToken },
  { stem: 'Home', title: 'Home', row: 1, render: home },
  { stem: 'Tokens', title: 'API tokens', row: 1, render: tokens },
  { stem: 'Recipes', title: 'Integration recipes', row: 1, render: recipes },
  { stem: 'RecipeDetail', title: 'Recipe: GitHub Actions', row: 1, render: recipeDetail },
  { stem: 'Settings', title: 'Settings', row: 1, render: settings },
  { stem: 'Paywall', title: 'Paywall', row: 1, render: paywall },
];

/** アートボードのファイル名を返す。ダークのコンセプトだけ `Main.dc.html` */
function fileName(board, theme) {
  return board.stem === 'OnboardingConcept' && theme.scheme === 'dark' ? 'Main.dc.html' : `${board.stem}${theme.suffix}.dc.html`;
}

/** アートボードの高さの下限 (px)。iPhone の論理解像度 390×844 の高さで、既存の design_handoff/canvas のアートボードと同じ */
const PHONE_HEIGHT = 844;
/** アートボードの幅 (px)。iPhone の論理解像度の幅 */
const PHONE_WIDTH = 390;

/** 中身の高さの実測値 (heights.json。measure-and-shoot.sh が書く)。キーはアートボードのファイル名 */
const measuredHeights = existsSync(join(OUT, 'heights.json')) ? JSON.parse(readFileSync(join(OUT, 'heights.json'), 'utf8')) : {};

/** アートボードの高さを返す。中身の実測値と下限の大きい方。まだ測っていないアートボードは下限 */
function boardHeight(name) {
  return Math.max(PHONE_HEIGHT, measuredHeights[name] ?? PHONE_HEIGHT);
}

/** カンバスの索引。ページはダークとライトの 2 つ */
const canvas = {
  v: 3,
  // 作った日 (2026-12-24)。再実行で同じ canvas.json になるよう、実行した時刻ではなく固定の値にする
  createdOnFiles: { v: 1, at: '2026-12-24T00:00:00Z' },
  title: 'Signalarm 全画面デザイン案 (Fable 5.2)',
  launch: { view: 'canvas', page: 'dark' },
  pages: [{ id: 'dark', name: 'Dark' }, { id: 'light', name: 'Light' }],
  boards: {},
  order: [],
  notes: {},
  designSystems: [],
};

/** 隣のアートボードとの間隔。アートボードの幅の約 2 割で、実測で詰めた値ではない */
const BOARD_GAP = 80;
/** 段の題 (title1。72px の文字の 1 行) の上端から、その段のアートボードの上端までの距離。題の高さの約 4 倍で、実測で詰めた値ではない */
const ROW_TITLE_OFFSET = 300;
/** 上の段の一番高いアートボードの下端から、下の段のアートボードの上端までの距離。段の題の分に、上の段との余白 120 (BOARD_GAP の 1.5 倍。横の間隔より広くして段の切れ目を見分けやすくする。実測で詰めた値ではない) を足す */
const ROW_GAP = ROW_TITLE_OFFSET + 120;

/** 段 (0 = オンボーディング、1 = アプリの画面) に並ぶアートボードの端から端までの幅。段の題の折り返しの幅に使う */
function rowWidth(row) {
  return BOARDS.filter((board) => board.row === row).length * (PHONE_WIDTH + BOARD_GAP) - BOARD_GAP;
}

for (const theme of Object.values(THEMES)) {
  const secondRowY = Math.max(...BOARDS.filter((board) => board.row === 0).map((board) => boardHeight(fileName(board, theme)))) + ROW_GAP;
  for (const row of [0, 1]) {
    BOARDS.filter((board) => board.row === row).forEach((board, index) => {
      const name = fileName(board, theme);
      const height = boardHeight(name);
      writeFileSync(join(OUT, name), board.render(theme, height));
      canvas.boards[name] = { x: index * (PHONE_WIDTH + BOARD_GAP), y: row * secondRowY, w: PHONE_WIDTH, h: height, title: board.title, page: theme.scheme };
      canvas.order.push(name);
    });
  }
  canvas.notes[`onboarding-${theme.scheme}`] = { x: 0, y: -ROW_TITLE_OFFSET, text: 'Onboarding', kind: 'title1', maxW: rowWidth(0), page: theme.scheme };
  canvas.notes[`app-${theme.scheme}`] = { x: 0, y: secondRowY - ROW_TITLE_OFFSET, text: 'App', kind: 'title1', maxW: rowWidth(1), page: theme.scheme };
}

writeFileSync(join(OUT, 'canvas.json'), `${JSON.stringify(canvas, null, 2)}\n`);
writeFileSync(join(OUT, 'files.txt'), `${canvas.order.join('\n')}\n`);
console.log(`artboards=${canvas.order.length}`);
