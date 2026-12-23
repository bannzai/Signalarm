// Signalarm の再デザイン案 (Opus 5.5、issue #285) のアートボード (.dc.html) と canvas.json を生成する。
// 画面に出す情報・操作・文言は今のアプリ (Alarmify/ と Localizable.xcstrings の ja) のままで、見た目だけを変えた案。
// トークンの値は ../tokens.md が正で、ここは同じ値の転記。生成は冪等 (同じ入力から同じファイルを上書きする)。
// heights.json (shoot-artboards.sh が実測して書く) があれば、各アートボードの高さをその値に固定する。
//
// 実行: node design_handoff/redesign-opus-5-5/canvas/build.mjs
import { writeFileSync, readFileSync, existsSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const outDir = dirname(fileURLToPath(import.meta.url));
const heightsPath = join(outDir, "heights.json");
const heights = existsSync(heightsPath) ? JSON.parse(readFileSync(heightsPath, "utf8")) : {};

const themes = {
  dark: {
    id: "Dark", page: "dark",
    bg: "#0B0D10", panel: "#14171C", inset: "#1B1F26", tint: "#21170F",
    fg: "#EEF0F3", fg2: "rgba(238,240,243,0.76)", fg3: "rgba(238,240,243,0.60)", fg4: "rgba(238,240,243,0.36)",
    hair: "rgba(238,240,243,0.08)", hair2: "rgba(238,240,243,0.16)",
    accent: "#F97316", accentText: "#FF8A3D", accentSoft: "rgba(249,115,22,0.16)", onAccent: "#14161A",
    info: "#6AB4FF", danger: "#FF5A4E", scheme: "dark", appleBg: "#FFFFFF", appleFg: "#000000",
  },
  light: {
    id: "Light", page: "light",
    bg: "#F3F1ED", panel: "#FFFFFF", inset: "#ECE9E3", tint: "#FFF1E6",
    fg: "#14161A", fg2: "rgba(20,22,26,0.74)", fg3: "rgba(20,22,26,0.60)", fg4: "rgba(20,22,26,0.36)",
    hair: "rgba(20,22,26,0.08)", hair2: "rgba(20,22,26,0.16)",
    accent: "#F97316", accentText: "#B93D0A", accentSoft: "rgba(249,115,22,0.14)", onAccent: "#14161A",
    info: "#1D6FD1", danger: "#D92D20", scheme: "light", appleBg: "#000000", appleFg: "#FFFFFF",
  },
};

const sans = `Inter, 'Noto Sans JP', -apple-system, system-ui, sans-serif`;
const mono = `'JetBrains Mono', ui-monospace, 'SF Mono', Menlo, monospace`;

// 24×24 の線画アイコンの SVG。size の既定 20 は、一覧の行と nav の文字 (17px) の横に並べた時に文字の高さと揃う大きさ。
// sw の既定 1.75 は、20px の時に隣の本文 (16〜17px・太さ 400〜500) の文字の線と近い太さになる値で、出力の PNG を目で見て決めた
const icon = (name, size = 20, color = "currentColor", sw = 1.75) =>
  `<svg width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="${color}" stroke-width="${sw}" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${{
    bell: `<path d="M6 16V11a6 6 0 0 1 12 0v5l2 2H4l2-2Z"/><path d="M10 20a2 2 0 0 0 4 0"/>`,
    waves: `<path d="M6 16V11a6 6 0 0 1 12 0v5l2 2H4l2-2Z"/><path d="M10 20a2 2 0 0 0 4 0"/><path d="M1.5 10a10 10 0 0 1 2.5-6"/><path d="M22.5 10a10 10 0 0 0-2.5-6"/>`,
    gear: `<circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.7 1.7 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.8-.3 1.7 1.7 0 0 0-1 1.5V21a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1.1-1.5 1.7 1.7 0 0 0-1.8.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1a1.7 1.7 0 0 0 .3-1.8 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1.1 1.7 1.7 0 0 0-.3-1.8l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.8.3H9a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.8-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.8V9a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1Z"/>`,
    chevron: `<path d="m9 6 6 6-6 6"/>`,
    back: `<path d="m15 6-6 6 6 6"/>`,
    copy: `<rect x="9" y="9" width="11" height="11" rx="2"/><path d="M5 15V5a2 2 0 0 1 2-2h10"/>`,
    key: `<circle cx="8" cy="15" r="4"/><path d="m11 12 9-9"/><path d="m17 6 3 3"/><path d="m14 9 2 2"/>`,
    plug: `<path d="M9 2v6"/><path d="M15 2v6"/><path d="M6 8h12v3a6 6 0 0 1-12 0V8Z"/><path d="M12 17v5"/>`,
    check: `<path d="m5 12 5 5 9-10"/>`,
    terminal: `<path d="m5 7 5 5-5 5"/><path d="M12 17h7"/>`,
    server: `<rect x="3" y="4" width="18" height="7" rx="2"/><rect x="3" y="13" width="18" height="7" rx="2"/><path d="M7 7.5h.01"/><path d="M7 16.5h.01"/>`,
    phone: `<rect x="6" y="2" width="12" height="20" rx="3"/><path d="M10 18h4"/>`,
    history: `<path d="M3 12a9 9 0 1 0 3-6.7"/><path d="M3 4v5h5"/><path d="M12 7v5l3 2"/>`,
    devices: `<rect x="3" y="5" width="12" height="14" rx="2"/><rect x="17" y="9" width="4" height="10" rx="1.5"/>`,
    alarm: `<circle cx="12" cy="13" r="8"/><path d="M12 9v4l2.5 2"/><path d="M5 3 2 6"/><path d="m19 3 3 3"/>`,
    close: `<path d="m6 6 12 12"/><path d="m18 6-12 12"/>`,
    external: `<path d="M14 4h6v6"/><path d="M20 4 10 14"/><path d="M18 13v6H5V6h6"/>`,
    book: `<path d="M4 4h6a3 3 0 0 1 3 3v13a2 2 0 0 0-2-2H4V4Z"/><path d="M20 4h-6a3 3 0 0 0-3 3v13a2 2 0 0 1 2-2h7V4Z"/>`,
    moon: `<path d="M20 14.5A8 8 0 1 1 9.5 4a6.5 6.5 0 0 0 10.5 10.5Z"/>`,
    mail: `<rect x="3" y="5" width="18" height="14" rx="2"/><path d="m3 7 9 6 9-6"/>`,
    alert: `<path d="M12 3 2 20h20L12 3Z"/><path d="M12 10v4"/><path d="M12 17h.01"/>`,
  }[name]}</svg>`;
// Sign in with Apple のボタンに置く Apple のロゴの SVG。c はロゴの塗りの色
const appleLogo = (c) => `<svg width="16" height="18" viewBox="0 0 16 18" aria-hidden="true"><path fill="${c}" d="M13.2 9.6c0-2 1.6-2.9 1.7-3-1-1.4-2.4-1.6-2.9-1.6-1.2-.1-2.4.7-3 .7s-1.6-.7-2.6-.7C4.9 5 3.6 5.8 2.9 7c-1.5 2.6-.4 6.4 1.1 8.5.7 1 1.5 2.2 2.6 2.1 1-.1 1.4-.7 2.7-.7 1.2 0 1.6.7 2.6.6 1.1 0 1.8-1 2.5-2.1.8-1.2 1.100-2.3 1.1-2.4 0 0-2.3-.9-2.3-3.4ZM11.2 3.5c.6-.7 1-1.7.9-2.7-.8 0-1.9.6-2.5 1.3-.5.6-1 1.6-.9 2.6.9.1 1.900-.5 2.5-1.2Z"/></svg>`;

// ---- 部品 ----
const C = (t) => {
  const label = (text, color = t.fg3) =>
    `<div style="font-family: ${mono}; font-size: 11px; line-height: 16px; letter-spacing: 0.12em; text-transform: uppercase; font-weight: 500; color: ${color}">${text}</div>`;
  const section = (text, extra = "") =>
    `<div style="padding: 0 24px; margin: 28px 0 10px; display: flex; justify-content: space-between; align-items: center">${label(text)}${extra}</div>`;
  const card = (inner, { tint = false, pad = "0", gap = 0, id = "" } = {}) =>
    `<div${id ? ` data-a11y="${id}"` : ""} style="margin: 0 16px; background: ${tint ? t.tint : t.panel}; border-radius: 20px; padding: ${pad}; display: flex; flex-direction: column; gap: ${gap}px; overflow: hidden${tint ? `; box-shadow: inset 0 0 0 1px ${t.accentSoft}` : ""}">${inner}</div>`;
  // inset の既定 16 は、カードの行の左の余白 (row の padding 16px) に区切り線の始まりを揃えるため
  const divider = (inset = 16) => `<div style="height: 1px; background: ${t.hair}; margin-left: ${inset}px"></div>`;
  const chev = () => `<span style="display: flex; color: ${t.fg4}">${icon("chevron", 16, t.fg4, 2)}</span>`;
  // size の既定 36 は、行の最小の高さ 52px の中で上下に 8px の余白が残る大きさ
  const iconTile = (name, { accent = false, size = 36 } = {}) =>
    `<span style="width: ${size}px; height: ${size}px; border-radius: ${Math.round(size * 0.32)}px; background: ${accent ? t.accentSoft : t.inset}; display: flex; align-items: center; justify-content: center; flex-shrink: 0">${icon(name, Math.round(size * 0.5), accent ? t.accentText : t.fg2)}</span>`;
  const row = ({ title, value = "", lead = "", chevron = true, id = "", sub = "", titleColor = t.fg, trail = "" }) =>
    `<a href="#" data-a11y="${id}" style="display: flex; align-items: center; gap: 12px; min-height: 52px; padding: 10px 16px; text-decoration: none; color: ${titleColor}">${lead}<span style="flex: 1; min-width: 0; display: flex; flex-direction: column; gap: 2px"><span style="font-size: 16px; line-height: 22px">${title}</span>${sub ? `<span style="font-size: 13px; line-height: 18px; color: ${t.fg3}">${sub}</span>` : ""}</span>${value ? `<span style="font-size: 15px; color: ${t.fg3}">${value}</span>` : ""}${trail}${chevron ? chev() : ""}</a>`;
  // height の既定 54 は tokens.md の「主ボタンの高さ」。現行の 52pt より 2pt 高くし、全幅のカプセルを画面の主操作として目立たせる
  const btn = (text, { id = "", kind = "primary", height = 54, iconName = "", grow = true } = {}) =>
    `<button data-a11y="${id}" style="${grow ? "width: 100%; flex: 1 1 auto; " : "padding: 0 16px; flex-shrink: 0; "}height: ${height}px; border: 0; border-radius: 999px; ${{
      primary: `background: ${t.accent}; color: ${t.onAccent}; font-weight: 600`,
      secondary: `background: ${t.panel}; color: ${t.fg}; box-shadow: inset 0 0 0 1px ${t.hair2}; font-weight: 500`,
      soft: `background: ${t.accentSoft}; color: ${t.accentText}; font-weight: 600`,
      text: `background: transparent; color: ${t.fg2}; font-weight: 500`,
      danger: `background: transparent; color: ${t.danger}; box-shadow: inset 0 0 0 1px ${t.hair2}; font-weight: 500`,
    }[kind]}; font-family: ${sans}; font-size: ${height >= 50 ? 17 : 14}px; display: flex; align-items: center; justify-content: center; gap: 8px; white-space: nowrap">${iconName ? icon(iconName, height >= 50 ? 20 : 15) : ""}${text}</button>`;
  const chip = (text, { filled = false, id = "" } = {}) =>
    `<span data-a11y="${id}" style="display: inline-flex; align-items: center; height: 24px; padding: 0 10px; border-radius: 999px; font-family: ${mono}; font-size: 11px; white-space: nowrap; ${filled ? `background: ${t.accent}; color: ${t.onAccent}` : `background: ${t.inset}; color: ${t.fg2}`}">${text}</span>`;
  const code = (text, { copyId = "", wrap = true } = {}) =>
    `<div style="background: ${t.inset}; border-radius: 14px; overflow: hidden"><pre style="margin: 0; padding: 14px 16px 6px; font-family: ${mono}; font-size: 12px; line-height: 19px; color: ${t.fg}; white-space: ${wrap ? "pre-wrap; word-break: break-all" : "pre; overflow-x: auto"}">${text}</pre><div style="display: flex; justify-content: flex-end; padding: 4px 10px 10px">${btn("コピー", { id: copyId, kind: "soft", height: 32, iconName: "copy", grow: false })}</div></div>`;
  const nav = ({ back = "", title = "", large = "", trailing = "" }) =>
    `<div style="height: 54px; flex-shrink: 0"></div>
<div style="display: flex; align-items: center; justify-content: space-between; height: 44px; padding: 0 8px; flex-shrink: 0">
<span style="width: 112px; display: flex; align-items: center; color: ${t.accentText}; font-size: 17px">${back ? `${icon("back", 22, t.accentText, 2)}${back}` : ""}</span>
<span style="font-size: 17px; font-weight: 600">${title}</span>
<span style="width: 112px; display: flex; justify-content: flex-end; color: ${t.accentText}">${trailing}</span>
</div>${large ? `<div style="padding: 2px 24px 8px; font-size: 32px; line-height: 40px; font-weight: 700; letter-spacing: -0.02em">${large}</div>` : ""}`;
  return {
    label, section, card, divider, chev, iconTile, row, btn, chip, code, nav,
    footnote: (text, color = t.fg3, align = "left") =>
      `<div style="padding: 8px 24px 0; font-size: 13px; line-height: 19px; color: ${color}; text-align: ${align}">${text}</div>`,
  };
};

// 1 枚のアートボードの .dc.html の全文。高さは heights.json の実測値 (無ければ iPhone の 844px 以上) にする
const page = (t, title, body, file) => {
  const h = heights[file];
  return `<!doctype html>
<html lang="ja">
<head>
<meta charset="utf-8">
<title>${title}</title>
<script src="./support.js"></script>
</head>
<body>
<x-dc>
<helmet>
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700&amp;family=JetBrains+Mono:wght@400;500;600&amp;family=Noto+Sans+JP:wght@400;500;600;700&amp;display=swap">
<style>
body{margin:0;background:${t.bg};-webkit-font-smoothing:antialiased;color-scheme:${t.scheme}}
*{box-sizing:border-box}
a{color:${t.accentText};text-decoration:none}a:hover{color:${t.accentText}}
</style>
</helmet>
<div data-root style="width: 390px; ${h ? `height: ${h}px` : "min-height: 844px"}; background: ${t.bg}; color: ${t.fg}; font-family: ${sans}; display: flex; flex-direction: column; padding-bottom: 40px; overflow: hidden">
${body}
</div>
</x-dc>
<script type="text/x-dc" data-dc-script data-props='{"$preview":{"width":390,"height":${h || 844}}}'>
class Component extends DCLogic {
renderVals() { return {}; }
}
</script>
</body>
</html>
`;
};

// ---- オンボーディング共通 ----
const onboarding = (t, step, { eyebrow, title, lead, visual, buttons }) => {
  const c = C(t);
  const seg = [0, 1, 2, 3].map((i) => `<span style="flex: 1; height: 4px; border-radius: 2px; background: ${i <= step ? t.accent : t.hair2}"></span>`).join("");
  return `<div style="height: 54px; flex-shrink: 0"></div>
<div style="display: flex; align-items: center; gap: 12px; height: 44px; padding: 0 24px; flex-shrink: 0"><span style="display: flex; gap: 6px; flex: 1">${seg}</span><span style="font-family: ${mono}; font-size: 11px; color: ${t.fg3}; letter-spacing: 0.08em">0${step + 1} / 04</span></div>
<div style="padding: 28px 24px 0; display: flex; flex-direction: column; gap: 12px">
${c.label(eyebrow, t.accentText)}
<h1 style="margin: 0; font-size: 30px; line-height: 40px; font-weight: 700; letter-spacing: -0.02em">${title}</h1>
<p style="margin: 0; font-size: 16px; line-height: 26px; color: ${t.fg2}">${lead}</p>
</div>
<div style="flex-grow: 1; min-height: 24px"></div>
${visual}
<div style="flex-grow: 1; min-height: 24px"></div>
<div style="padding: 0 24px; display: flex; flex-direction: column; gap: 4px">${buttons}</div>`;
};

// オンボーディングの権限の説明カード。rows は許可すると何ができるかの文の配列
const permissionCard = (t, iconName, header, rows) => {
  const c = C(t);
  return c.card(`<div style="display: flex; align-items: center; gap: 12px; padding: 18px 18px 6px">${c.iconTile(iconName, { accent: true, size: 44 })}<span style="font-size: 17px; font-weight: 600">${header}</span></div>
${rows.map((r) => `<div style="display: flex; gap: 12px; align-items: flex-start; padding: 10px 18px"><span style="width: 22px; height: 22px; border-radius: 11px; background: ${t.accentSoft}; display: flex; align-items: center; justify-content: center; flex-shrink: 0; margin-top: 1px">${icon("check", 13, t.accentText, 2.4)}</span><span style="font-size: 15px; line-height: 23px">${r}</span></div>`).join("")}
<div style="height: 10px"></div>`);
};

const curl = `curl -X POST https://api.signalarm.app/v1/alarms -H 'Authorization: Bearer alm_9f2c4e1b7a03d8f6c2b19e5a4d7f0c3e8b6a2d' -H 'Content-Type: application/json' -d '{"fire_in":60,"title":"Signalarm test"}'`;
const secret = "alm_9f2c4e1b7a03d8f6c2b19e5a4d7f0c3e8b6a2d";
const fireNote = "このコマンドを送ると、1 分後にこの iPhone のアラームが鳴ります。今送ると 9:42:10 に鳴ります。";

const screens = {
  OnboardingConcept: (t, c) => {
    const node = (iconName, title, sub, { hot = false, subMono = false, last = false } = {}) =>
      `<div style="display: flex; gap: 16px; align-items: stretch">
<div style="display: flex; flex-direction: column; align-items: center; width: 52px; flex-shrink: 0">
<span style="width: 52px; height: 52px; border-radius: 26px; display: flex; align-items: center; justify-content: center; ${hot ? `background: ${t.accent}; box-shadow: 0 0 0 6px ${t.accentSoft}` : `background: ${t.panel}; box-shadow: inset 0 0 0 1px ${t.hair2}`}">${icon(iconName, 22, hot ? t.onAccent : t.fg2)}</span>
${last ? "" : `<span style="flex: 1; min-height: 22px; width: 0; border-left: 2px dashed ${t.hair2}; margin: 6px 0"></span>`}
</div>
<div style="padding-top: 6px; padding-bottom: ${last ? 0 : 18}px; display: flex; flex-direction: column; gap: 3px"><span style="font-size: 17px; font-weight: 600; color: ${hot ? t.accentText : t.fg}">${title}</span><span style="font-size: 13px; line-height: 19px; color: ${t.fg3}${subMono ? `; font-family: ${mono}` : ""}">${sub}</span></div>
</div>`;
    return onboarding(t, 0, {
      eyebrow: "Signalarm",
      title: "HTTP リクエストで本物のアラームを",
      lead: "サービスから HTTP リクエストを 1 つ送るだけで、この iPhone が鳴ります。通知ではなくアラームなので、サイレントモードや集中モードでも、アプリを閉じていても鳴ります。",
      visual: `<div style="padding: 0 32px">${node("server", "あなたのサービス", "GitHub Actions · Home Assistant · cron")}${node("terminal", "Signalarm API", "POST /v1/alarms", { subMono: true })}${node("bell", "この iPhone が鳴る", "ロック画面に AlarmKit のアラーム", { hot: true, last: true })}</div>`,
      buttons: c.btn("はじめる", { id: "onboarding_get_started" }) + `<div style="height: 44px"></div>`,
    });
  },
  OnboardingAlarms: (t, c) => {
    return onboarding(t, 1, {
      eyebrow: "ステップ 1 / 3",
      title: "アラームを許可",
      lead: "Signalarm は標準の時計と同じ AlarmKit で鳴ります。この許可が無いと何も鳴りません。",
      visual: permissionCard(t, "bell", "アラームにできること", ["サイレントモードと集中モードでも鳴る", "ロック画面に全画面で表示", "止めるまで鳴り続ける"]),
      buttons: c.btn("アラームを許可", { id: "onboarding_allow_alarms" }) + c.btn("あとで", { id: "onboarding_not_now", kind: "text", height: 44 }),
    });
  },
  OnboardingPush: (t, c) => {
    return onboarding(t, 2, {
      eyebrow: "ステップ 2 / 3",
      title: "通知を許可",
      lead: "サービスからのアラームの依頼は、通知としてこの iPhone に届きます。通知を許可しないと、サービスからのアラームは鳴りません。",
      visual: permissionCard(t, "phone", "push の用途", ["サービスからのアラーム依頼を届ける", "バックグラウンドでアラームを登録する", "宣伝や無関係なバナーは送らない"]),
      buttons: c.btn("通知を許可", { id: "onboarding_allow_notifications" }) + c.btn("あとで", { id: "onboarding_not_now", kind: "text", height: 44 }),
    });
  },
  OnboardingToken: (t, c) => {
    const tokenCard = `<div style="background: ${t.tint}; box-shadow: inset 0 0 0 1px ${t.accentSoft}; border-radius: 20px; padding: 16px; display: flex; flex-direction: column; gap: 10px">
<div style="display: flex; justify-content: space-between; align-items: center">${c.label("トークン", t.accentText)}<span style="font-size: 12px; color: ${t.fg3}; display: flex; align-items: center; gap: 4px">${icon("check", 13, t.fg3, 2.2)}この iPhone に保存済み</span></div>
<div data-a11y="onboarding_token_secret" style="font-family: ${mono}; font-size: 14px; line-height: 22px; word-break: break-all">${secret}</div>
<div style="display: flex">${c.btn("コピー", { id: "onboarding_token_copy", kind: "soft", height: 36, iconName: "copy", grow: false })}</div>
</div>`;
    return onboarding(t, 3, {
      eyebrow: "ステップ 3 / 3",
      title: "最初の API トークン",
      lead: "下記の curl コマンドで iPhone のアラームが鳴ります",
      visual: `<div style="padding: 0 16px; display: flex; flex-direction: column; gap: 12px">${tokenCard}${c.code(curl, { copyId: "onboarding_curl_copy" })}<div data-a11y="curl_example_fire_time" style="padding: 0 8px; font-size: 13px; line-height: 20px; color: ${t.fg3}">${fireNote}</div></div>`,
      buttons: c.btn("この iPhone から同じリクエストを送る", { id: "onboarding_send_usage_example", iconName: "waves" }) + c.btn("ホームへ", { id: "onboarding_go_home", kind: "text", height: 44 }),
    });
  },
  OnboardingTokenSent: (t, c) => {
    return onboarding(t, 3, {
      eyebrow: "ステップ 3 / 3",
      title: "最初の API トークン",
      lead: "下記の curl コマンドで iPhone のアラームが鳴ります",
      visual: `<div style="padding: 0 16px; display: flex; flex-direction: column; gap: 12px">
<div style="background: ${t.tint}; box-shadow: inset 0 0 0 1px ${t.accentSoft}; border-radius: 24px; padding: 28px 20px; display: flex; flex-direction: column; align-items: center; gap: 12px">
${c.label("リクエストを送りました", t.accentText)}
<div data-a11y="onboarding_usage_example_time" style="font-family: ${mono}; font-size: 72px; line-height: 80px; font-weight: 500; letter-spacing: -0.03em; color: ${t.accentText}">0:48</div>
<div style="font-size: 14px; color: ${t.fg2}; text-align: center">0:00 になるとこの iPhone のアラームが鳴ります</div>
</div>
${c.code(curl, { copyId: "onboarding_curl_copy" })}</div>`,
      buttons: c.btn("ホームへ", { id: "onboarding_go_home" }) + `<div style="height: 44px"></div>`,
    });
  },
  Home: (t, c) => {
    const status = (kind) => ({ rang: t.accent, scheduled: t.info, skipped: t.fg4, failed: t.danger }[kind]);
    const histRows = [
      ["Deploy finished", "12月24日 9:12", "alm_9f2c", "鳴りました", "rang"],
      ["Release window opens in 1 hour", "12月24日 8:30", "alm_9f2c", "この iPhone に登録済み", "scheduled"],
      ["Front door opened", "12月23日 23:47", "alm_c31a", "鳴らさない時間帯のためスキップ", "skipped"],
    ].map(([title, date, prefix, st, k], i, hist) => `<div data-a11y="home_history_&lt;id&gt;" style="display: flex; gap: 14px; padding: 0 16px">
<div style="display: flex; flex-direction: column; align-items: center; width: 10px; padding-top: 21px"><span style="width: 10px; height: 10px; border-radius: 5px; background: ${status(k)}; flex-shrink: 0"></span>${i < hist.length - 1 ? `<span style="flex: 1; width: 2px; background: ${t.hair}; margin-top: 6px"></span>` : ""}</div>
<div style="flex: 1; min-width: 0; padding: 14px 0; ${i < hist.length - 1 ? `border-bottom: 1px solid ${t.hair}` : ""}; display: flex; flex-direction: column; gap: 4px">
<span style="font-size: 16px; font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis">${title}</span>
<div style="display: flex; gap: 10px; align-items: center; font-size: 12px; color: ${t.fg3}"><span>${date}</span><span style="font-family: ${mono}">${prefix}</span></div>
<div style="font-size: 13px; color: ${t.fg2}; font-weight: 500">${st}</div>
</div></div>`).join("");
    const tile = (iconName, title, value, id) => `<a href="#" data-a11y="${id}" style="flex: 1; background: ${t.panel}; border-radius: 20px; padding: 16px; display: flex; flex-direction: column; gap: 18px; color: ${t.fg}; text-decoration: none"><div style="display: flex; justify-content: space-between; align-items: flex-start">${c.iconTile(iconName, { accent: true, size: 40 })}${c.chev()}</div><div style="display: flex; flex-direction: column; gap: 2px"><span style="font-size: 16px; font-weight: 600">${title}</span>${value ? `<span style="font-family: ${mono}; font-size: 12px; color: ${t.fg3}">${value}</span>` : `<span style="height: 18px"></span>`}</div></a>`;
    return `${c.nav({ large: "Signalarm", trailing: `<span data-a11y="open_settings" aria-label="設定" style="width: 44px; height: 44px; display: flex; align-items: center; justify-content: center">${icon("gear", 22, t.accentText)}</span>` })}
<div data-a11y="home_attention_notification_permission" style="margin: 8px 16px 0; background: ${t.panel}; border-radius: 20px; padding: 14px 14px 14px 16px; display: flex; gap: 12px; align-items: center; box-shadow: inset 0 0 0 1px ${t.accentSoft}">
${icon("alert", 20, t.accentText)}<span style="flex: 1; font-size: 14px; line-height: 20px">通知が許可されていないため、サービスからのアラームが鳴りません</span>${c.btn("設定を開く", { id: "home_attention_action_notification_permission", kind: "secondary", height: 36, grow: false })}
</div>
<div data-a11y="home_next_alarm" style="margin: 12px 16px 0; background: ${t.tint}; border-radius: 28px; padding: 22px 22px 20px; display: flex; flex-direction: column; gap: 6px; box-shadow: inset 0 0 0 1px ${t.accentSoft}">
<div style="display: flex; justify-content: space-between; align-items: center">${c.label("次に鳴るアラーム", t.accentText)}<span style="font-size: 13px; color: ${t.fg2}">2 時間後に鳴ります</span></div>
<div style="display: flex; align-items: baseline; gap: 10px; margin-top: 6px"><span style="font-family: ${mono}; font-size: 72px; line-height: 80px; font-weight: 500; letter-spacing: -0.04em">11:30</span><span style="font-size: 17px; color: ${t.fg2}">午前 · 今日</span></div>
<div style="font-size: 19px; line-height: 26px; font-weight: 600">Release window opens in 1 hour</div>
<div style="margin-top: 6px; display: flex">${c.chip("alm_9f2c")}</div>
</div>
<div style="margin-top: 12px">${c.card(c.row({ title: "登録済みのアラーム", value: "2", id: "home_scheduled_alarms", lead: c.iconTile("alarm", { size: 32 }) }))}</div>
${c.section("直近のアラーム")}
${c.card(`<div style="padding: 2px 0">${histRows}</div>${c.divider(0)}${c.row({ title: "それより前の履歴は Pro で見られます", id: "home_history_upgrade", titleColor: t.accentText })}`)}
${c.section("連携")}
<div style="display: flex; gap: 12px; padding: 0 16px">${tile("key", "API トークン", "1", "account_api_tokens")}${tile("plug", "連携レシピ", "", "open_recipes")}</div>`;
  },
  Tokens: (t, c) => {
    return `${c.nav({ back: "Signalarm", title: "API トークン" })}
<div style="height: 8px"></div>
${c.card(`<div style="display: flex; justify-content: space-between; align-items: center">${c.label("新しいトークン", t.accentText)}<span style="font-size: 12px; color: ${t.fg3}; display: flex; gap: 4px; align-items: center">${icon("check", 13, t.fg3, 2.2)}この iPhone に保存済み</span></div>
<div data-a11y="api_token_secret" style="font-family: ${mono}; font-size: 14px; line-height: 22px; word-break: break-all">${secret}</div>
<div style="display: flex; gap: 10px">${c.btn("トークンをコピー", { id: "api_token_copy", height: 44, iconName: "copy" })}${c.btn("完了", { id: "api_token_dismiss_issued", kind: "secondary", height: 44, grow: false })}</div>`, { tint: true, pad: "16px", gap: 12 })}
${c.section("トークン")}
${c.card(`<div style="padding: 16px 16px 4px; display: flex; gap: 12px; align-items: flex-start">
<div style="flex: 1; display: flex; flex-direction: column; gap: 4px"><span data-a11y="api_token_name_&lt;id&gt;" style="font-size: 17px; font-weight: 600">GitHub Actions</span><span data-a11y="api_token_&lt;id&gt;" style="font-family: ${mono}; font-size: 13px; color: ${t.fg2}">alm_9f2c</span></div>
${c.btn("失効する", { id: "api_token_revoke_&lt;id&gt;", kind: "danger", height: 32, grow: false })}
</div>
<div style="display: flex; flex-wrap: wrap; gap: 4px 16px; padding: 4px 16px 14px; font-size: 12px; color: ${t.fg3}"><span>12月20日に発行</span><span data-a11y="api_token_last_used_&lt;id&gt;">最後に使われた日時: 12月24日</span></div>
${c.divider(0)}
${c.row({ title: `<span style="font-size: 15px">23:00〜7:00 は鳴らさない (Asia/Tokyo)</span>`, id: "api_token_quiet_hours_&lt;id&gt;", lead: c.iconTile("moon", { size: 32 }) })}
${c.divider(0)}
<div style="padding: 14px 16px; display: flex; flex-direction: column; gap: 10px">${c.code(curl, { copyId: "api_token_curl_copy_&lt;id&gt;" })}<div data-a11y="curl_example_fire_time" style="font-size: 13px; line-height: 20px; color: ${t.fg3}">${fireNote}</div></div>
${c.divider(0)}
<div style="padding: 14px 16px 16px; display: flex; flex-wrap: wrap; gap: 8px; align-items: center"><span style="font-size: 13px; color: ${t.fg3}; margin-right: 4px">レシピ</span>${["GitHub Actions", "Home Assistant", "Shortcuts"].map((n) => c.chip(n, { id: "api_token_recipe_&lt;rawValue&gt;" })).join("")}</div>`)}
<div style="height: 24px"></div>
<div style="padding: 0 16px; display: flex; flex-direction: column; gap: 10px">
<input data-a11y="api_token_name" aria-label="名前" placeholder="名前 (任意。例: GitHub Actions)" style="height: 52px; border: 0; border-radius: 16px; background: ${t.panel}; box-shadow: inset 0 0 0 1px ${t.hair2}; padding: 0 16px; font-family: ${sans}; font-size: 16px; color: ${t.fg}">
${c.btn("トークンを発行", { id: "api_token_issue", kind: "secondary" })}
</div>
${c.footnote("無料プランはトークン 1 つと月 50 回のアラームまで", t.fg3, "center")}`;
  },
  Recipes: (t, c) => {
    const recipes = [
      ["cron / shell", "スクリプト・crontab・CI から 1 行の curl で鳴らす", "sh", "shell"],
      ["GitHub Actions", "workflow の完了・失敗時に鳴らす", "GH", "githubActions"],
      ["Home Assistant", "任意のオートメーションから呼べる rest_command", "HA", "homeAssistant"],
      ["Shortcuts", "「URL の内容を取得」アクションで鳴らす", "SC", "shortcuts"],
      ["Grafana", "アラートの発火時に鳴らす Webhook 通知先", "GF", "grafana"],
      ["Uptime Kuma", "モニターがダウンした時に鳴らす Webhook 通知", "UK", "uptimeKuma"],
    ];
    const mono2 = (s) => `<span style="width: 40px; height: 40px; border-radius: 12px; background: ${t.inset}; display: flex; align-items: center; justify-content: center; font-family: ${mono}; font-size: 13px; font-weight: 600; color: ${t.fg2}; flex-shrink: 0">${s}</span>`;
    return `${c.nav({ back: "Signalarm", title: "連携レシピ" })}
<p style="margin: 12px 24px 18px; font-size: 15px; line-height: 26px; color: ${t.fg2}">どのレシピも最後は <span style="font-family: ${mono}; font-size: 13px; color: ${t.accentText}; background: ${t.accentSoft}; padding: 2px 6px; border-radius: 6px">POST /v1/alarms</span> への 1 リクエストです。スニペットにはトークンが埋め込まれています。</p>
${c.card(recipes.map(([n, s, m, id], i) => (i ? c.divider(68) : "") + c.row({ title: `<span style="font-weight: 600">${n}</span>`, sub: s, lead: mono2(m), id: `recipe_${id}` })).join(""))}
${c.section("リファレンス")}
${c.card(c.row({ title: "API リファレンス", id: "recipes_api_reference", lead: c.iconTile("book", { size: 32 }), chevron: false, trail: `<span style="display: flex">${icon("external", 16, t.fg4, 2)}</span>` }))}`;
  },
  RecipeDetail: (t, c) => {
    const steps = [
      "トークンをリポジトリの secret「SIGNALARM_TOKEN」に登録します。「gh secret set」はプロンプトでトークンを貼り付けるため、シェルの履歴に残りません",
      "job の末尾にステップを追加します。「if: always()」で失敗時にも鳴り、「if: failure()」なら失敗時だけ鳴ります",
    ];
    const yml = `      - name: Ring my iPhone
        if: always()
        env:
          SIGNALARM_TOKEN: \${{ secrets.SIGNALARM_TOKEN }}
          WORKFLOW: \${{ github.workflow }}
          STATUS: \${{ job.status }}
        run: |
          curl -sS --fail-with-body -X POST https://api.signalarm.app/v1/alarms \\
            -H "Authorization: Bearer $SIGNALARM_TOKEN" \\
            -H "Content-Type: application/json" \\
            -d "$(jq -cn --arg title "$WORKFLOW: $STATUS" '{fire_in: 0, title: $title}')"`;
    const snippet = (lbl, body, i, wrap = true) => `<div style="padding: 20px 24px 8px; font-family: ${mono}; font-size: 12px; color: ${t.fg2}">${lbl}</div><div style="padding: 0 16px">${c.code(body, { copyId: `recipe_copy_githubActions_${i}`, wrap })}</div>`;
    return `${c.nav({ back: "連携レシピ", title: "GitHub Actions", trailing: `<span data-a11y="recipe_open_web" aria-label="Web でこのレシピを見る" style="width: 44px; height: 44px; display: flex; align-items: center; justify-content: center">${icon("external", 20, t.accentText)}</span>` })}
${c.section("手順")}
${c.card(steps.map((s, i) => `${i ? c.divider(56) : ""}<div style="display: flex; gap: 14px; padding: 14px 16px"><span style="width: 26px; height: 26px; border-radius: 13px; background: ${t.accent}; color: ${t.onAccent}; font-family: ${mono}; font-size: 12px; font-weight: 600; display: flex; align-items: center; justify-content: center; flex-shrink: 0">${i + 1}</span><span style="font-size: 15px; line-height: 24px">${s}</span></div>`).join(""))}
${snippet("gh secret set", "gh secret set SIGNALARM_TOKEN", 0)}
${snippet("API token (paste at the prompt)", secret, 1)}
${snippet(".github/workflows/deploy.yml", yml, 2, false)}`;
  },
  Settings: (t, c) => {
    const line = (title, value, id) => `<div data-a11y="${id}" style="display: flex; align-items: center; gap: 12px; min-height: 52px; padding: 10px 16px"><span style="flex: 1; font-size: 16px">${title}</span>${value}</div>`;
    return `${c.nav({ back: "Signalarm", title: "設定" })}
${c.section("プラン")}
${c.card(`${line("プラン", `<span style="display: inline-flex; height: 26px; align-items: center; padding: 0 12px; border-radius: 999px; background: ${t.inset}; font-size: 13px; font-weight: 600">無料</span>`, "settings_plan")}
${c.divider()}
<div data-a11y="settings_monthly_usage" style="padding: 12px 16px 16px; display: flex; flex-direction: column; gap: 10px"><div style="display: flex; justify-content: space-between; align-items: baseline"><span style="font-size: 16px">今月のアラームの登録</span><span style="font-family: ${mono}; font-size: 15px; color: ${t.fg2}">12 / 50 件</span></div><div style="height: 8px; border-radius: 4px; background: ${t.inset}; overflow: hidden"><div style="width: 24%; height: 100%; background: ${t.accent}; border-radius: 4px"></div></div></div>
<div style="padding: 0 16px 16px">${c.btn("Pro にアップグレード", { id: "settings_upgrade_button", height: 50 })}</div>`)}
${c.section("権限")}
${c.card(`${c.row({ title: "アラーム", value: "許可済み", id: "settings_permission_alarms", lead: c.iconTile("bell", { size: 32 }) })}${c.divider(60)}${c.row({ title: "通知", value: `<span style="color: ${t.danger}">拒否</span>`, id: "settings_permission_notifications", lead: c.iconTile("phone", { size: 32 }) })}`)}
${c.section("アカウント")}
${c.card(`${line("アカウント ID", `<span style="font-family: ${mono}; font-size: 13px; color: ${t.fg3}">x8KqT2…Vn4P2mZ</span>`, "settings_account_id")}
${c.divider()}
<div style="padding: 12px 16px; display: flex; flex-direction: column; gap: 10px"><button data-a11y="settings_sign_in_with_apple" style="height: 48px; border: 0; border-radius: 999px; background: ${t.appleBg}; color: ${t.appleFg}; font-family: ${sans}; font-size: 16px; font-weight: 600; display: flex; align-items: center; justify-content: center; gap: 8px">${appleLogo(t.appleFg)}Appleでサインイン</button><div style="font-size: 13px; line-height: 19px; color: ${t.fg3}">複数の iPhone で同じ API トークンを使う時や機種変更で引き継ぐ時にサインインします。無料プランでは、このアカウントに最後に追加した iPhone でだけアラームが鳴ります。</div></div>
${c.divider()}
${c.row({ title: "お問い合わせ", id: "settings_contact_us" })}`)}
${c.section("法務情報")}
${c.card(["利用規約", "プライバシーポリシー", "特定商取引法に基づく表記", "OSS ライセンス"].map((x, i) => (i ? c.divider() : "") + c.row({ title: x, id: i === 3 ? "settings_oss_licenses" : "" })).join(""))}
<div style="height: 28px"></div>
<div style="padding: 0 16px">${c.btn("アカウントを削除", { id: "settings_delete_account", kind: "danger", height: 52 })}</div>`;
  },
  ContactUs: (t, c) => {
    const pill = (x, on, id) => `<button data-a11y="contact_us_type_${id}" style="flex: 1; height: 44px; padding: 0 6px; border: 0; border-radius: 999px; font-family: ${sans}; font-size: 13px; font-weight: ${on ? 600 : 500}; display: flex; align-items: center; justify-content: center; gap: 4px; white-space: nowrap; ${on ? `background: ${t.accent}; color: ${t.onAccent}` : `background: ${t.panel}; color: ${t.fg2}; box-shadow: inset 0 0 0 1px ${t.hair2}`}">${on ? icon("check", 13, t.onAccent, 2.4) : ""}${x}</button>`;
    return `${c.nav({ back: "設定", title: "お問い合わせ" })}
${c.section("種別")}
<div style="display: flex; gap: 8px; padding: 0 16px">${pill("バグ・不具合", true, "bug")}${pill("ご意見・ご要望", false, "feedback")}${pill("その他", false, "other")}</div>
${c.section("内容")}
<div style="padding: 0 16px"><textarea data-a11y="contact_us_content" aria-label="内容" style="display: block; width: 100%; height: 160px; border: 0; border-radius: 20px; background: ${t.panel}; box-shadow: inset 0 0 0 1px ${t.hair2}; padding: 14px 16px; font-family: ${sans}; font-size: 16px; color: ${t.fg}; resize: none"></textarea></div>
${c.footnote("不具合の場合はどの画面で何が起きたかを教えてください")}
${c.section("返信先のメールアドレス")}
<div style="padding: 0 16px"><input data-a11y="contact_us_email" aria-label="返信先のメールアドレス" placeholder="you@example.com" style="width: 100%; height: 52px; border: 0; border-radius: 16px; background: ${t.panel}; box-shadow: inset 0 0 0 1px ${t.hair2}; padding: 0 16px; font-family: ${sans}; font-size: 16px; color: ${t.fg}"></div>
${c.footnote("bannzai.app@gmail.com から返信します")}
<div style="height: 24px"></div>
<div style="padding: 0 16px">${c.btn("送信", { id: "contact_us_submit" })}</div>
${c.section("メールで問い合わせる")}
${c.card(c.row({ title: "bannzai.app@gmail.com", id: "contact_us_email_link", lead: c.iconTile("mail", { size: 32 }) }))}`;
  },
  Paywall: (t, c) => {
    const benefit = (iconName, text) => `<div style="background: ${t.panel}; border-radius: 18px; padding: 14px; display: flex; flex-direction: column; gap: 12px">${c.iconTile(iconName, { accent: true, size: 36 })}<span style="font-size: 14px; line-height: 20px; font-weight: 600">${text}</span></div>`;
    const plan = ({ name, chipText = "", note, price, period, selected, id }) => `<button data-a11y="${id}" style="width: 100%; border: 0; border-radius: 20px; padding: 16px; text-align: left; font-family: ${sans}; color: ${t.fg}; display: flex; align-items: center; gap: 14px; ${selected ? `background: ${t.tint}; box-shadow: inset 0 0 0 2px ${t.accent}` : `background: ${t.panel}; box-shadow: inset 0 0 0 1px ${t.hair2}`}">
<span style="width: 24px; height: 24px; border-radius: 12px; flex-shrink: 0; display: flex; align-items: center; justify-content: center; ${selected ? `background: ${t.accent}` : `box-shadow: inset 0 0 0 2px ${t.hair2}`}">${selected ? icon("check", 14, t.onAccent, 2.6) : ""}</span>
<span style="flex: 1; min-width: 0; display: flex; flex-direction: column; gap: 4px"><span style="display: flex; gap: 8px; align-items: center"><span style="font-size: 17px; font-weight: 600">${name}</span>${chipText ? c.chip(chipText, { filled: true }) : ""}</span><span style="font-size: 12px; line-height: 17px; color: ${t.fg3}">${note}</span></span>
<span style="display: flex; flex-direction: column; align-items: flex-end; flex-shrink: 0"><span style="font-family: ${mono}; font-size: 14px; font-weight: 600">${price}</span><span style="font-size: 12px; color: ${t.fg3}">${period}</span></span>
</button>`;
    return `<div style="height: 54px; flex-shrink: 0"></div>
<div style="display: flex; justify-content: flex-end; padding: 0 16px; height: 44px; align-items: center"><button data-a11y="paywall_close_button" aria-label="閉じる" style="width: 32px; height: 32px; border: 0; border-radius: 16px; background: ${t.inset}; display: flex; align-items: center; justify-content: center">${icon("close", 16, t.fg2, 2)}</button></div>
<div style="padding: 4px 24px 0; display: flex; flex-direction: column; gap: 12px">
${c.label("Signalarm Pro", t.accentText)}
<h1 style="margin: 0; font-size: 28px; line-height: 38px; font-weight: 700; letter-spacing: -0.02em">もっと多くのサービスと すべてのアラームの記録を</h1>
<p style="margin: 0; font-size: 15px; line-height: 24px; color: ${t.fg2}">無料プランではトークン 1 つ・月 50 回までアラームを登録できます。Pro では月 1000 件のアラームを登録でき トークン数と履歴件数の上限がなくなります。</p>
</div>
<div style="display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 10px; padding: 22px 16px 0">${benefit("key", "サービスごとのトークン")}${benefit("alarm", "月 1000 件のアラーム")}${benefit("history", "すべてのアラーム履歴")}${benefit("devices", "すべての iPhone で鳴る")}</div>
<div style="padding: 28px 16px 0; display: flex; flex-direction: column; gap: 10px">
${plan({ name: "年額", chipText: "おすすめ", note: "月あたり [月額換算の価格] (年払い)", price: "[年額の価格]", period: "年", selected: true, id: "paywall_yearly_button" })}
${plan({ name: "月額", note: "いつでも解約できます", price: "[月額の価格]", period: "月", selected: false, id: "paywall_monthly_button" })}
</div>
<div style="padding: 18px 16px 0">${c.btn("年額で続ける", { id: "paywall_continue_button" })}</div>
<div data-a11y="paywall_sign_in_with_apple_required" style="padding: 12px 28px 0; font-size: 12px; line-height: 18px; color: ${t.fg2}; text-align: center">Pro の購入には Sign in with Apple が必要です。メールアドレスと氏名は求めません。</div>
<div style="padding: 10px 28px 0; font-size: 11px; line-height: 17px; color: ${t.fg3}; text-align: center">iPhone の「設定」アプリの自分の名前 →「サブスクリプション」で解約するまで自動更新されます。価格はお住まいの地域の通貨で表示されます。</div>
<div style="padding: 16px 16px 0; display: flex; flex-wrap: wrap; justify-content: center; gap: 4px 18px; font-size: 13px"><a href="#" data-a11y="paywall_restore" style="color: ${t.fg2}">購入を復元</a><a href="#" style="color: ${t.fg2}">利用規約</a><a href="#" style="color: ${t.fg2}">プライバシー</a><a href="#" data-a11y="paywall_specified_commercial_transaction_act_link" style="color: ${t.fg2}">特定商取引法に基づく表記</a></div>`;
  },
};

// ---- 表紙 (Main) : 案の名前とトークン ----
const mainBoard = () => {
  const d = themes.dark, l = themes.light;
  const sw = (name, hex, t) => `<div style="display: flex; flex-direction: column; gap: 6px"><span style="width: 100%; height: 56px; border-radius: 14px; background: ${hex}; box-shadow: inset 0 0 0 1px ${t.hair2}"></span><span style="font-family: ${mono}; font-size: 11px; color: ${d.fg2}">${name}</span><span style="font-family: ${mono}; font-size: 11px; color: ${d.fg3}">${hex}</span></div>`;
  const rowOf = (t, label) => `<div style="display: flex; flex-direction: column; gap: 10px"><span style="font-family: ${mono}; font-size: 11px; letter-spacing: 0.12em; color: ${d.fg3}">${label}</span><div style="display: grid; grid-template-columns: repeat(8, minmax(0, 1fr)); gap: 12px">${sw("bg", t.bg, t)}${sw("panel", t.panel, t)}${sw("inset", t.inset, t)}${sw("tint", t.tint, t)}${sw("accent", t.accent, t)}${sw("accentText", t.accentText, t)}${sw("info", t.info, t)}${sw("danger", t.danger, t)}</div></div>`;
  return `<!doctype html>
<html lang="ja">
<head>
<meta charset="utf-8">
<title>Signalarm 再デザイン案 Signal Console</title>
<script src="./support.js"></script>
</head>
<body>
<x-dc>
<helmet>
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700&amp;family=JetBrains+Mono:wght@400;500;600&amp;family=Noto+Sans+JP:wght@400;500;600;700&amp;display=swap">
<style>
body{margin:0}
*{box-sizing:border-box}
</style>
</helmet>
<div data-root style="width: 1120px; height: 640px; background: ${d.bg}; color: ${d.fg}; font-family: ${sans}; padding: 56px 64px; display: flex; flex-direction: column; gap: 28px">
<div style="display: flex; justify-content: space-between; align-items: flex-end">
<div style="display: flex; flex-direction: column; gap: 10px"><span style="font-family: ${mono}; font-size: 12px; letter-spacing: 0.16em; color: ${d.accentText}">SIGNALARM · REDESIGN · OPUS 5.5</span><h1 style="margin: 0; font-size: 56px; line-height: 64px; font-weight: 700; letter-spacing: -0.03em">Signal Console</h1><p style="margin: 0; font-size: 17px; line-height: 27px; color: ${d.fg2}; max-width: 640px">情報・操作・文言は今のアプリのまま。枠線をやめて面の明暗で区切り、数字と記号を等幅で揃え、ボタンをカプセル形にした案です。</p></div>
<div style="display: flex; align-items: baseline; gap: 10px"><span style="font-family: ${mono}; font-size: 64px; font-weight: 500; letter-spacing: -0.04em; color: ${d.accentText}">11:30</span><span style="color: ${d.fg2}">午前 · 今日</span></div>
</div>
${rowOf(d, "DARK")}
${rowOf(l, "LIGHT")}
<div style="display: flex; gap: 32px; font-size: 13px; color: ${d.fg2}"><span>本文 Inter / Noto Sans JP (アプリでは SF Pro とヒラギノ)</span><span style="font-family: ${mono}">数字・ラベル JetBrains Mono (アプリでは SF Mono)</span><span>角丸 カード 20 / ボタン カプセル</span></div>
</div>
</x-dc>
<script type="text/x-dc" data-dc-script data-props='{"$preview":{"width":1120,"height":640}}'>
class Component extends DCLogic {
renderVals() { return {}; }
}
</script>
</body>
</html>
`;
};

const titles = {
  OnboardingConcept: "オンボーディング コンセプト",
  OnboardingAlarms: "オンボーディング アラームの許可",
  OnboardingPush: "オンボーディング 通知の許可",
  OnboardingToken: "オンボーディング 最初の API トークン",
  OnboardingTokenSent: "オンボーディング リクエスト送信後",
  Home: "ホーム",
  Tokens: "API トークン",
  Recipes: "連携レシピ",
  RecipeDetail: "レシピ詳細 GitHub Actions",
  Settings: "設定",
  ContactUs: "お問い合わせ",
  Paywall: "ペイウォール",
};
const rows = [
  ["オンボーディング", ["OnboardingConcept", "OnboardingAlarms", "OnboardingPush", "OnboardingToken", "OnboardingTokenSent"]],
  ["ホームと API トークン", ["Home", "Tokens"]],
  ["連携レシピ", ["Recipes", "RecipeDetail"]],
  ["設定・お問い合わせ・ペイウォール", ["Settings", "ContactUs", "Paywall"]],
];

const files = ["Main.dc.html"];
writeFileSync(join(outDir, "Main.dc.html"), mainBoard());
for (const t of Object.values(themes)) {
  for (const [name, fn] of Object.entries(screens)) {
    const file = `${name}${t.id}.dc.html`;
    writeFileSync(join(outDir, file), page(t, `${titles[name]} (${t.id === "Dark" ? "ダーク" : "ライト"})`, fn(t, C(t)), file));
    files.push(file);
  }
}
writeFileSync(join(outDir, "files.txt"), files.join("\n") + "\n");

// ---- canvas.json : ページ「ダーク」「ライト」に、行ごとの見出しを付けて並べる ----
const boards = { "Main.dc.html": { x: 0, y: 0, w: 1120, h: 640, title: "表紙: 案の名前とトークン", page: "dark" } };
const notes = {};
const order = ["Main.dc.html"];
for (const t of Object.values(themes)) {
  let y = t.page === "dark" ? 640 + 360 : 300;
  rows.forEach(([rowTitle, names], ri) => {
    notes[`${t.page}_row${ri}`] = { x: 0, y: y - 240, text: rowTitle, kind: "title1", maxW: 2310, page: t.page };
    let x = 0, rowH = 0;
    for (const n of names) {
      const file = `${n}${t.id}.dc.html`;
      const h = heights[file] || 844;
      boards[file] = { x, y, w: 390, h, title: `${titles[n]} (${t.id === "Dark" ? "ダーク" : "ライト"})`, page: t.page };
      order.push(file);
      x += 390 + 80;
      rowH = Math.max(rowH, h);
    }
    y += rowH + 120 + 240;
  });
}
const canvas = {
  v: 3,
  createdOnFiles: { v: 1, at: "2026-12-24T08:30:00Z" },
  title: "Signalarm Redesign (Opus 5.5)",
  launch: { view: "canvas", page: "dark" },
  pages: [{ id: "dark", name: "ダーク" }, { id: "light", name: "ライト" }],
  boards,
  order,
  notes,
  designSystems: [],
};
writeFileSync(join(outDir, "canvas.json"), JSON.stringify(canvas, null, 2) + "\n");
console.log(`wrote ${files.length} artboards`);
