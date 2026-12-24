// Signalarm の再デザイン案 (Opus 5.5、issue #285) のアートボード (.dc.html) と canvas.json を生成する。
// 画面に出す情報・操作・文言は今のアプリ (Alarmify/ と Localizable.xcstrings の ja) のままで、見た目だけを変えた案。
// 色の値はこのファイルの themes が正で、../tokens.md の色の表は生成のたびにここから書き直す。生成は冪等 (同じ入力から同じファイルを上書きする)。
// heights.json (shoot-artboards.sh が実測して書く) があれば、各アートボードの高さをその値に固定する。
//
// 実行: node design_handoff/redesign-opus-5-5/canvas/build.mjs
import { writeFileSync, readFileSync, existsSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const outDir = dirname(fileURLToPath(import.meta.url));
const heightsPath = join(outDir, "heights.json");
const heights = existsSync(heightsPath) ? JSON.parse(readFileSync(heightsPath, "utf8")) : {};

// テーマ (ダーク・ライト) ごとの、アートボードを描く値。
// id はアートボードのファイル名の末尾 (HomeDark.dc.html の Dark)、page はキャンバスのページの id、pageName はページとアートボードの題に出す名前、
// scheme は HTML の color-scheme、appleBg・appleFg は Sign in with Apple のボタンの背景と文字の色 (Apple の決まりで白か黒)。
// それ以外のキーは色で、キーは ../tokens.md の色の表の「この案の名前」
const themes = {
  dark: {
    id: "Dark", page: "dark", pageName: "ダーク",
    bg: "#0B0D10", panel: "#14171C", inset: "#1B1F26", tint: "#21170F",
    fg: "#EEF0F3", fg2: "rgba(238,240,243,0.76)", fg3: "rgba(238,240,243,0.60)", fg4: "rgba(238,240,243,0.36)",
    hair: "rgba(238,240,243,0.08)", hair2: "rgba(238,240,243,0.16)",
    accent: "#F97316", accentText: "#FF8A3D", accentSoft: "rgba(249,115,22,0.16)", onAccent: "#14161A",
    info: "#6AB4FF", danger: "#FF5A4E", scheme: "dark", appleBg: "#FFFFFF", appleFg: "#000000",
  },
  light: {
    id: "Light", page: "light", pageName: "ライト",
    bg: "#F3F1ED", panel: "#FFFFFF", inset: "#ECE9E3", tint: "#FFF1E6",
    fg: "#14161A", fg2: "rgba(20,22,26,0.74)", fg3: "rgba(20,22,26,0.60)", fg4: "rgba(20,22,26,0.36)",
    hair: "rgba(20,22,26,0.08)", hair2: "rgba(20,22,26,0.16)",
    accent: "#F97316", accentText: "#AD3808", accentSoft: "rgba(249,115,22,0.14)", onAccent: "#14161A",
    info: "#1D6FD1", danger: "#D92D20", scheme: "light", appleBg: "#000000", appleFg: "#FFFFFF",
  },
};

// 本文の書体 (アプリでは SF Pro とヒラギノに当たる)
const sans = `Inter, 'Noto Sans JP', -apple-system, system-ui, sans-serif`;
// 数字・ラベル・コードの等幅の書体 (アプリでは SF Mono に当たる)
const mono = `'JetBrains Mono', ui-monospace, 'SF Mono', Menlo, monospace`;

// ベルの形の 2 本の path。bell と、ベルに波を足した waves の両方が使う
const bellPaths = `<path d="M6 16V11a6 6 0 0 1 12 0v5l2 2H4l2-2Z"/><path d="M10 20a2 2 0 0 0 4 0"/>`;
// 24×24 の線画アイコンの SVG。size の既定 20 は、一覧の行と nav の文字 (17px) の横に並べた時に文字の高さと揃う大きさ。
// strokeWidth の既定 1.75 は、20px の時に隣の本文 (16〜17px・太さ 400〜500) の文字の線と近い太さになる値で、出力の PNG を目で見て決めた。
// color の既定 currentColor は、ボタンの中のアイコンを色の指定なしでボタンの文字色に合わせるため
const icon = (name, size = 20, color = "currentColor", strokeWidth = 1.75) =>
  `<svg width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="${color}" stroke-width="${strokeWidth}" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${{
    bell: bellPaths,
    waves: `${bellPaths}<path d="M1.5 10a10 10 0 0 1 2.5-6"/><path d="M22.5 10a10 10 0 0 0-2.5-6"/>`,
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
// Sign in with Apple のボタンに置く Apple のロゴの SVG。color はロゴの塗りの色
const appleLogo = (color) => `<svg width="16" height="18" viewBox="0 0 16 18" aria-hidden="true"><path fill="${color}" d="M13.2 9.6c0-2 1.6-2.9 1.7-3-1-1.4-2.4-1.6-2.9-1.6-1.2-.1-2.4.7-3 .7s-1.6-.7-2.6-.7C4.9 5 3.6 5.8 2.9 7c-1.5 2.6-.4 6.4 1.1 8.5.7 1 1.5 2.2 2.6 2.1 1-.1 1.4-.7 2.7-.7 1.2 0 1.6.7 2.6.6 1.1 0 1.8-1 2.5-2.1.8-1.2 1.100-2.3 1.1-2.4 0 0-2.3-.9-2.3-3.4ZM11.2 3.5c.6-.7 1-1.7.9-2.7-.8 0-1.9.6-2.5 1.3-.5.6-1 1.6-.9 2.6.9.1 1.900-.5 2.5-1.2Z"/></svg>`;

// 1 つのテーマで描く画面の部品 (見出しラベル・カード・行・ボタン・コードブロック・ナビゲーションなど) の関数の集まり
const components = (theme) => {
  // 等幅・大文字の見出しラベルの HTML。color の既定 fg3 は、見出しを本文 (fg・fg2) より一段弱くするため
  const label = (text, color = theme.fg3) =>
    `<div style="font-family: ${mono}; font-size: 11px; line-height: 16px; letter-spacing: 0.12em; text-transform: uppercase; font-weight: 500; color: ${color}">${text}</div>`;
  // カードの上に置くセクション見出しの HTML
  const section = (text) =>
    `<div style="padding: 0 24px; margin: 28px 0 10px; display: flex; justify-content: space-between; align-items: center">${label(text)}</div>`;
  // 角丸 20 の面の HTML。inner は中身の HTML、tint で目立たせる色の面にし、id は accessibilityIdentifier。
  // 既定は tint なし (目立たせるのは一部のカードだけ)・pad "0" と gap 0 (中の行が自分で余白を持つ)・id なし
  const card = (inner, { tint = false, pad = "0", gap = 0, id = "" } = {}) =>
    `<div${id ? ` data-a11y="${id}"` : ""} style="margin: 0 16px; background: ${tint ? theme.tint : theme.panel}; border-radius: 20px; padding: ${pad}; display: flex; flex-direction: column; gap: ${gap}px; overflow: hidden${tint ? `; box-shadow: inset 0 0 0 1px ${theme.accentSoft}` : ""}">${inner}</div>`;
  // カードの中の区切り線の HTML。inset は線の左端の字下げ (px)。inset の既定 16 は、カードの行の左の余白 (row の padding 16px) に区切り線の始まりを揃えるため
  const divider = (inset = 16) => `<div style="height: 1px; background: ${theme.hair}; margin-left: ${inset}px"></div>`;
  // 行の右端のシェブロンの HTML
  const chevronIcon = () => `<span style="display: flex; color: ${theme.fg4}">${icon("chevron", 16, theme.fg4, 2)}</span>`;
  // 行の先頭のアイコンの台の HTML。name は icon() のアイコンの名前、accent でオレンジの台にし、size は一辺 (px)。
  // accent の既定 false は、オレンジの台を主な行だけに使うため。size の既定 36 は、行の最小の高さ 52px の中で上下に 8px の余白が残る大きさ
  const iconTile = (name, { accent = false, size = 36 } = {}) =>
    `<span style="width: ${size}px; height: ${size}px; border-radius: ${Math.round(size * 0.32)}px; background: ${accent ? theme.accentSoft : theme.inset}; display: flex; align-items: center; justify-content: center; flex-shrink: 0">${icon(name, Math.round(size * 0.5), accent ? theme.accentText : theme.fg2)}</span>`;
  // カードの中の 1 行 (先頭のアイコン・題・値・シェブロン) の HTML。id は accessibilityIdentifier。
  // chevron の既定 true は、行の多くが押すと別の画面へ進むため。titleColor の既定 fg は通常の題の色で、danger の行だけが変える。ほかの既定 "" は出さないことを表す
  const row = ({ title, value = "", lead = "", chevron = true, id = "", sub = "", titleColor = theme.fg, trail = "" }) =>
    `<a href="#" data-a11y="${id}" style="display: flex; align-items: center; gap: 12px; min-height: 52px; padding: 10px 16px; text-decoration: none; color: ${titleColor}">${lead}<span style="flex: 1; min-width: 0; display: flex; flex-direction: column; gap: 2px"><span style="font-size: 16px; line-height: 22px">${title}</span>${sub ? `<span style="font-size: 13px; line-height: 18px; color: ${theme.fg3}">${sub}</span>` : ""}</span>${value ? `<span style="font-size: 15px; color: ${theme.fg3}">${value}</span>` : ""}${trail}${chevron ? chevronIcon() : ""}</a>`;
  // カプセル形のボタンの HTML。kind は見た目の種類 (primary・secondary・soft・text・danger)、grow で横幅いっぱいにし、id は accessibilityIdentifier。
  // kind の既定 primary と grow の既定 true は、ボタンの多くが画面の下端に置く全幅の主操作だから。height の既定 54 は tokens.md の「主ボタンの高さ」。現行の 52pt より 2pt 高くし、全幅のカプセルを画面の主操作として目立たせる
  // 高さ 50 以上は画面の下端の主ボタン (54) として本文の 17px とアイコン 20px にし、それ未満の行内の小さなボタン (32〜44) は注記に近い 14px とアイコン 15px にして行の文字より目立たせない
  // disabled の既定 false は、押せない状態を描くのが入力の足りないフォームの送信ボタンだけのため。押せない時の opacity 0.4 はアプリの PrimaryButtonStyle に合わせる
  const button = (text, { id = "", kind = "primary", height = 54, iconName = "", grow = true, disabled = false } = {}) =>
    `<button data-a11y="${id}"${disabled ? " disabled" : ""} style="${disabled ? "opacity: 0.4; " : ""}${grow ? "width: 100%; flex: 1 1 auto; " : "padding: 0 16px; flex-shrink: 0; "}height: ${height}px; border: 0; border-radius: 999px; ${{
      primary: `background: ${theme.accent}; color: ${theme.onAccent}; font-weight: 600`,
      secondary: `background: ${theme.panel}; color: ${theme.fg}; box-shadow: inset 0 0 0 1px ${theme.hair2}; font-weight: 500`,
      soft: `background: ${theme.accentSoft}; color: ${theme.accentText}; font-weight: 600`,
      text: `background: transparent; color: ${theme.fg2}; font-weight: 500`,
      danger: `background: transparent; color: ${theme.danger}; box-shadow: inset 0 0 0 1px color-mix(in srgb, ${theme.danger} 40%, transparent); font-weight: 500`,
    }[kind]}; font-family: ${sans}; font-size: ${height >= 50 ? 17 : 14}px; display: flex; align-items: center; justify-content: center; gap: 8px; white-space: nowrap">${iconName ? icon(iconName, height >= 50 ? 20 : 15) : ""}${text}</button>`;
  // 等幅の小さなカプセルのラベルの HTML。filled でオレンジの面にし、id は accessibilityIdentifier。filled の既定 false は、オレンジの面を「おすすめ」のような強調だけに使うため
  const chip = (text, { filled = false, id = "" } = {}) =>
    `<span data-a11y="${id}" style="display: inline-flex; align-items: center; height: 24px; padding: 0 10px; border-radius: 999px; font-family: ${mono}; font-size: 11px; white-space: nowrap; ${filled ? `background: ${theme.accent}; color: ${theme.onAccent}` : `background: ${theme.inset}; color: ${theme.fg2}`}">${text}</span>`;
  // コマンド・スニペットのコードブロックと、その下のコピーボタンの HTML。copyID はコピーボタンの accessibilityIdentifier。
  // wrap の既定 true は、短いコマンドを画面の幅で折り返して横スクロールを出さないため
  const code = (text, { copyID = "", wrap = true } = {}) =>
    `<div style="background: ${theme.inset}; border-radius: 14px; overflow: hidden"><pre style="margin: 0; padding: 14px 16px 6px; font-family: ${mono}; font-size: 12px; line-height: 19px; color: ${theme.fg}; white-space: ${wrap ? "pre-wrap; word-break: break-all" : "pre; overflow-x: auto"}">${text}</pre><div style="display: flex; justify-content: flex-end; padding: 4px 10px 10px">${button("コピー", { id: copyID, kind: "soft", height: 32, iconName: "copy", grow: false })}</div></div>`;
  // 画面上端のステータスバーの余白とナビゲーションバーの HTML。back は戻るボタンの文言、title は中央の題、large は大きな題、trailing は右端の要素で、どれも "" の時は出さない
  const nav = ({ back = "", title = "", large = "", trailing = "" }) =>
    `<div style="height: 54px; flex-shrink: 0"></div>
<div style="display: flex; align-items: center; justify-content: space-between; height: 44px; padding: 0 8px; flex-shrink: 0">
<span style="width: 112px; display: flex; align-items: center; color: ${theme.accentText}; font-size: 17px">${back ? `${icon("back", 22, theme.accentText, 2)}${back}` : ""}</span>
<span style="font-size: 17px; font-weight: 600">${title}</span>
<span style="width: 112px; display: flex; justify-content: flex-end; color: ${theme.accentText}">${trailing}</span>
</div>${large ? `<div style="padding: 2px 24px 8px; font-size: 32px; line-height: 40px; font-weight: 700; letter-spacing: -0.02em">${large}</div>` : ""}`;
  return {
    label, section, card, divider, chevronIcon, iconTile, row, button, chip, code, nav,
    // カードの下の注記の HTML。color の既定 fg3 は注記を本文より弱くするため、align の既定 left は本文の行頭に揃えるため (中央に置くのは API トークン画面の無料プランの注記だけ)
    footnote: (text, color = theme.fg3, align = "left") =>
      `<div style="padding: 8px 24px 0; font-size: 13px; line-height: 19px; color: ${color}; text-align: ${align}">${text}</div>`,
  };
};

// 高さを実測していないアートボードの最小の高さ (px)。screenWidth と同じ iPhone 14 の画面 (390×844pt) の高さに揃え、1 画面に収まる画面は端末の画面と同じ大きさで見せる
const minHeight = 844;

// 画面のアートボードの幅 (px)。iPhone 14 の画面の幅 390pt に揃える
const screenWidth = 390;

// アートボードの .dc.html の全文。title は題、css は <style> の中身、rootStyle は [data-root] の style、body は [data-root] の中身の HTML、
// width と height はデザインキャンバスでの見本の大きさ (px)。Web フォントと data-dc-script の雛形はすべてのアートボードで同じ
const artboardDocument = ({ title, css, rootStyle, body, width, height }) => `<!doctype html>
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
${css}
</style>
</helmet>
<div data-root style="${rootStyle}">
${body}</div>
</x-dc>
<script type="text/x-dc" data-dc-script data-props='{"$preview":{"width":${width},"height":${height}}}'>
class Component extends DCLogic {
renderVals() { return {}; }
}
</script>
</body>
</html>
`;

// 1 枚のアートボードの .dc.html の全文。高さは heights.json の実測値 (無ければ minHeight 以上) にする
const page = (theme, title, body, file) =>
  artboardDocument({
    title,
    css: `body{margin:0;background:${theme.bg};-webkit-font-smoothing:antialiased;color-scheme:${theme.scheme}}
*{box-sizing:border-box}
a{color:${theme.accentText};text-decoration:none}a:hover{color:${theme.accentText}}`,
    rootStyle: `width: ${screenWidth}px; ${heights[file] ? `height: ${heights[file]}px` : `min-height: ${minHeight}px`}; background: ${theme.bg}; color: ${theme.fg}; font-family: ${sans}; display: flex; flex-direction: column; padding-bottom: 40px; overflow: hidden`,
    body: `${body}\n`,
    width: screenWidth,
    height: heights[file] || minHeight,
  });

// ---- オンボーディング共通 ----
// オンボーディングの 1 ページの本文の HTML。step は 0 から 3 のページの番号で、上端の進み具合のバー 4 本と `01 / 04` の表示に使う。
// eyebrow・title・lead は見出しの文言、visual はページの中ほどに置く図の HTML、buttons は下端に並べるボタンの HTML
const onboarding = (theme, step, { eyebrow, title, lead, visual, buttons }) =>
  `<div style="height: 54px; flex-shrink: 0"></div>
<div style="display: flex; align-items: center; gap: 12px; height: 44px; padding: 0 24px; flex-shrink: 0"><span style="display: flex; gap: 6px; flex: 1">${([0, 1, 2, 3].map((i) => `<span style="flex: 1; height: 4px; border-radius: 2px; background: ${i <= step ? theme.accent : theme.hair2}"></span>`).join(""))}</span><span style="font-family: ${mono}; font-size: 11px; color: ${theme.fg3}; letter-spacing: 0.08em">0${step + 1} / 04</span></div>
<div style="padding: 28px 24px 0; display: flex; flex-direction: column; gap: 12px">
${components(theme).label(eyebrow, theme.accentText)}
<h1 style="margin: 0; font-size: 30px; line-height: 40px; font-weight: 700; letter-spacing: -0.02em">${title}</h1>
<p style="margin: 0; font-size: 16px; line-height: 26px; color: ${theme.fg2}">${lead}</p>
</div>
<div style="flex-grow: 1; min-height: 24px"></div>
${visual}
<div style="flex-grow: 1; min-height: 24px"></div>
<div style="padding: 0 24px; display: flex; flex-direction: column; gap: 4px">${buttons}</div>`;

// オンボーディングの権限の説明カード。permissionTexts は許可すると何ができるかの文の配列
const permissionCard = (theme, iconName, header, permissionTexts) => {
  const ui = components(theme);
  return ui.card(`<div style="display: flex; align-items: center; gap: 12px; padding: 18px 18px 6px">${ui.iconTile(iconName, { accent: true, size: 44 })}<span style="font-size: 17px; font-weight: 600">${header}</span></div>
${permissionTexts.map((permissionText) => `<div style="display: flex; gap: 12px; align-items: flex-start; padding: 10px 18px"><span style="width: 22px; height: 22px; border-radius: 11px; background: ${theme.accentSoft}; display: flex; align-items: center; justify-content: center; flex-shrink: 0; margin-top: 1px">${icon("check", 13, theme.accentText, 2.4)}</span><span style="font-size: 15px; line-height: 23px">${permissionText}</span></div>`).join("")}
<div style="height: 10px"></div>`);
};

// 画面の見本に出す API トークン (実在しない見本の値)
const secret = "alm_9f2c4e1b7a03d8f6c2b19e5a4d7f0c3e8b6a2d";
// 一覧・履歴に出す見本のトークンの先頭部分。長さはサーバーが表示用に保存する先頭部分 (firebase/functions/src/lib/apiToken.ts の DISPLAY_PREFIX_LENGTH: 接頭辞 alm_ と 8 文字) に合わせる
const tokenDisplayPrefix = secret.slice(0, "alm_".length + 8);
// 画面の見本に出す、1 分後にアラームを鳴らす curl コマンド (トークンは見本の値)
const curl = `curl -X POST https://api.signalarm.app/v1/alarms -H 'Authorization: Bearer ${secret}' -H 'Content-Type: application/json' -d '{"fire_in":60,"title":"Signalarm test"}'`;
// curl コマンドの下に出す、送るといつ鳴るかの説明
const fireNote = "このコマンドを送ると、1 分後にこの iPhone のアラームが鳴ります。今送ると 9:42:10 に鳴ります。";

// オンボーディングのステップ 3 で、送る前も送った後も出すトークンのカード・curl のコードブロック・発火時刻の注記の HTML (アプリの tokenVisual と同じ並び)
const onboardingTokenCard = (theme, ui) => `<div style="${tintPanelStyle(theme)}; border-radius: 20px; padding: 16px; display: flex; flex-direction: column; gap: 10px">
<div style="display: flex; justify-content: space-between; align-items: center">${ui.label("トークン", theme.accentText)}${savedBadge(theme)}</div>
<div data-a11y="onboarding_token_secret" style="font-family: ${mono}; font-size: 14px; line-height: 22px; word-break: break-all">${secret}</div>
<div style="display: flex">${ui.button("コピー", { id: "onboarding_token_copy", kind: "soft", height: 36, iconName: "copy", grow: false })}</div>
</div>${ui.code(curl, { copyID: "onboarding_curl_copy" })}<div data-a11y="curl_example_fire_time" style="padding: 0 8px; font-size: 13px; line-height: 20px; color: ${theme.fg3}">${fireNote}</div>`;

// オンボーディングのステップ 3 (最初の API トークン) の画面。送る前と送った後で、段・題・説明の文を同じにして visual と buttons だけを変える
const onboardingTokenStep = (theme, { visual, buttons }) =>
  onboarding(theme, 3, {
    eyebrow: "ステップ 3 / 3",
    title: "最初の API トークン",
    lead: "下記の curl コマンドで iPhone のアラームが鳴ります",
    visual,
    buttons,
  });
// 発行したトークンを置く、アクセント色を薄く敷いて縁取った面の style (背景と縁)
const tintPanelStyle = (theme) => `background: ${theme.tint}; box-shadow: inset 0 0 0 1px ${theme.accentSoft}`;
// 発行したトークンの右上に出す「この iPhone に保存済み」の札
const savedBadge = (theme) =>
  `<span style="font-size: 12px; color: ${theme.fg3}; display: flex; align-items: center; gap: 4px">${icon("check", 13, theme.fg3, 2.2)}この iPhone に保存済み</span>`;
// 画面の名前から、その画面の本文の HTML を返す関数への対応
const screens = {
  OnboardingConcept: (theme, ui) => {
    // 仕組みの図の 1 段 (アイコンの台・題・補足)。hot は強調する段、subMono は補足を等幅にする、last は下へ伸ばす線を描かない。
    // 既定をすべて false にしたのは、3 段のうち強調・等幅・線なしの段がそれぞれ 1 段だけで、残りの段を指定なしで書けるため
    const node = (iconName, title, sub, { hot = false, subMono = false, last = false } = {}) =>
      `<div style="display: flex; gap: 16px; align-items: stretch">
<div style="display: flex; flex-direction: column; align-items: center; width: 52px; flex-shrink: 0">
<span style="width: 52px; height: 52px; border-radius: 26px; display: flex; align-items: center; justify-content: center; ${hot ? `background: ${theme.accent}; box-shadow: 0 0 0 6px ${theme.accentSoft}` : `background: ${theme.panel}; box-shadow: inset 0 0 0 1px ${theme.hair2}`}">${icon(iconName, 22, hot ? theme.onAccent : theme.fg2)}</span>
${last ? "" : `<span style="flex: 1; min-height: 22px; width: 0; border-left: 2px dashed ${theme.hair2}; margin: 6px 0"></span>`}
</div>
<div style="padding-top: 6px; padding-bottom: ${last ? 0 : 18}px; display: flex; flex-direction: column; gap: 3px"><span style="font-size: 17px; font-weight: 600; color: ${hot ? theme.accentText : theme.fg}">${title}</span><span style="font-size: 13px; line-height: 19px; color: ${theme.fg3}${subMono ? `; font-family: ${mono}` : ""}">${sub}</span></div>
</div>`;
    return onboarding(theme, 0, {
      eyebrow: "Signalarm",
      title: "HTTP リクエストで本物のアラームを",
      lead: "サービスから HTTP リクエストを 1 つ送るだけで、この iPhone が鳴ります。通知ではなくアラームなので、サイレントモードや集中モードでも、アプリを閉じていても鳴ります。",
      visual: `<div style="padding: 0 32px">${node("server", "あなたのサービス", "GitHub Actions · Home Assistant · cron")}${node("terminal", "Signalarm API", "POST /v1/alarms", { subMono: true })}${node("bell", "この iPhone が鳴る", "ロック画面に AlarmKit のアラーム", { hot: true, last: true })}</div>`,
      buttons: ui.button("はじめる", { id: "onboarding_get_started" }) + `<div style="height: 44px"></div>`,
    });
  },
  OnboardingAlarms: (theme, ui) => {
    return onboarding(theme, 1, {
      eyebrow: "ステップ 1 / 3",
      title: "アラームを許可",
      lead: "Signalarm は標準の時計と同じ AlarmKit で鳴ります。この許可が無いと何も鳴りません。",
      visual: permissionCard(theme, "bell", "アラームにできること", ["サイレントモードと集中モードでも鳴る", "ロック画面に全画面で表示", "止めるまで鳴り続ける"]),
      buttons: ui.button("アラームを許可", { id: "onboarding_allow_alarms" }) + ui.button("あとで", { id: "onboarding_not_now", kind: "text", height: 44 }),
    });
  },
  OnboardingPush: (theme, ui) => {
    return onboarding(theme, 2, {
      eyebrow: "ステップ 2 / 3",
      title: "通知を許可",
      lead: "サービスからのアラームの依頼は、通知としてこの iPhone に届きます。通知を許可しないと、サービスからのアラームは鳴りません。",
      visual: permissionCard(theme, "phone", "push の用途", ["サービスからのアラーム依頼を届ける", "バックグラウンドでアラームを登録する", "宣伝や無関係なバナーは送らない"]),
      buttons: ui.button("通知を許可", { id: "onboarding_allow_notifications" }) + ui.button("あとで", { id: "onboarding_not_now", kind: "text", height: 44 }),
    });
  },
  OnboardingToken: (theme, ui) => {
    return onboardingTokenStep(theme, {
      visual: `<div style="padding: 0 16px; display: flex; flex-direction: column; gap: 12px">${onboardingTokenCard(theme, ui)}</div>`,
      buttons: ui.button("この iPhone から同じリクエストを送る", { id: "onboarding_send_usage_example", iconName: "waves" }) + ui.button("ホームへ", { id: "onboarding_go_home", kind: "text", height: 44 }),
    });
  },
  OnboardingTokenSent: (theme, ui) => {
    return onboardingTokenStep(theme, {
      visual: `<div style="padding: 0 16px; display: flex; flex-direction: column; gap: 12px">${onboardingTokenCard(theme, ui)}
<div style="${tintPanelStyle(theme)}; border-radius: 24px; padding: 28px 20px; display: flex; flex-direction: column; align-items: center; gap: 12px">
${ui.label("リクエストを送りました", theme.accentText)}
<div data-a11y="onboarding_usage_example_time" style="font-family: ${mono}; font-size: 72px; line-height: 80px; font-weight: 500; letter-spacing: -0.04em; color: ${theme.accentText}">0:48</div>
<div style="font-size: 14px; color: ${theme.fg2}; text-align: center">0:00 になるとこの iPhone のアラームが鳴ります</div>
</div></div>`,
      buttons: ui.button("ホームへ", { id: "onboarding_go_home" }) + `<div style="height: 44px"></div>`,
    });
  },
  Home: (theme, ui) => {
    // 履歴の状態の種類から、状態の点の色
    const statusDotColor = (kind) => ({ rang: theme.accent, scheduled: theme.info, skipped: theme.fg4, failed: theme.danger }[kind]);
    // 連携の 2 枚のタイルの 1 枚 (アイコン・題・値)。id は accessibilityIdentifier
    const tile = (iconName, title, value, id) => `<a href="#" data-a11y="${id}" style="flex: 1; background: ${theme.panel}; border-radius: 20px; padding: 16px; display: flex; flex-direction: column; gap: 18px; color: ${theme.fg}; text-decoration: none"><div style="display: flex; justify-content: space-between; align-items: flex-start">${ui.iconTile(iconName, { accent: true, size: 40 })}${ui.chevronIcon()}</div><div style="display: flex; flex-direction: column; gap: 2px"><span style="font-size: 16px; font-weight: 600">${title}</span>${value ? `<span style="font-family: ${mono}; font-size: 12px; color: ${theme.fg3}">${value}</span>` : `<span style="height: 18px"></span>`}</div></a>`;
    return `${ui.nav({ large: "Signalarm", trailing: `<span data-a11y="open_settings" aria-label="設定" style="width: 44px; height: 44px; display: flex; align-items: center; justify-content: center">${icon("gear", 22, theme.accentText)}</span>` })}
<div data-a11y="home_attention_notification_permission" style="margin: 8px 16px 0; background: ${theme.panel}; border-radius: 20px; padding: 14px 14px 14px 16px; display: flex; gap: 12px; align-items: center; box-shadow: inset 0 0 0 1px ${theme.accentSoft}">
${icon("alert", 20, theme.accentText)}<span style="flex: 1; font-size: 14px; line-height: 20px">通知が許可されていないため、サービスからのアラームが鳴りません</span>${ui.button("設定を開く", { id: "home_attention_action_notification_permission", kind: "secondary", height: 36, grow: false })}
</div>
<div data-a11y="home_next_alarm" style="margin: 12px 16px 0; background: ${theme.tint}; border-radius: 28px; padding: 22px 22px 20px; display: flex; flex-direction: column; gap: 6px; box-shadow: inset 0 0 0 1px ${theme.accentSoft}">
<div style="display: flex; justify-content: space-between; align-items: center">${ui.label("次に鳴るアラーム", theme.accentText)}<span style="font-size: 13px; color: ${theme.fg2}">2 時間後に鳴ります</span></div>
<div style="display: flex; align-items: baseline; gap: 10px; margin-top: 6px"><span style="font-family: ${mono}; font-size: 72px; line-height: 80px; font-weight: 500; letter-spacing: -0.04em">11:30</span><span style="font-size: 17px; color: ${theme.fg2}">午前 · 今日</span></div>
<div style="font-size: 19px; line-height: 26px; font-weight: 600">Release window opens in 1 hour</div>
<div style="margin-top: 6px; display: flex">${ui.chip(tokenDisplayPrefix)}</div>
</div>
<div style="margin-top: 12px">${ui.card(ui.row({ title: "登録済みのアラーム", value: "2", id: "home_scheduled_alarms", lead: ui.iconTile("alarm", { size: 32 }) }))}</div>
${ui.section("直近のアラーム")}
${ui.card(`<div style="padding: 2px 0">${([
      ["Deploy finished", "12月24日 9:12", tokenDisplayPrefix, "鳴りました", "rang"],
      ["Release window opens in 1 hour", "12月24日 8:30", tokenDisplayPrefix, "この iPhone に登録済み", "scheduled"],
      ["Front door opened", "12月23日 23:47", "alm_c31a7e05", "鳴らさない時間帯のためスキップ", "skipped"],
    ].map(([title, date, prefix, statusText, statusKind], i, histories) => `<div data-a11y="home_history_&lt;id&gt;" style="display: flex; gap: 14px; padding: 0 16px">
<div style="display: flex; flex-direction: column; align-items: center; width: 10px; padding-top: 21px"><span style="width: 10px; height: 10px; border-radius: 5px; background: ${statusDotColor(statusKind)}; flex-shrink: 0"></span>${i < histories.length - 1 ? `<span style="flex: 1; width: 2px; background: ${theme.hair}; margin-top: 6px"></span>` : ""}</div>
<div style="flex: 1; min-width: 0; padding: 14px 0; ${i < histories.length - 1 ? `border-bottom: 1px solid ${theme.hair}` : ""}; display: flex; flex-direction: column; gap: 4px">
<span style="font-size: 16px; font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis">${title}</span>
<div style="display: flex; gap: 10px; align-items: center; font-size: 12px; color: ${theme.fg3}"><span>${date}</span><span style="font-family: ${mono}">${prefix}</span></div>
<div style="font-size: 13px; color: ${theme.fg2}; font-weight: 500">${statusText}</div>
</div></div>`).join(""))}</div>${ui.divider(0)}${ui.row({ title: "それより前の履歴は Pro で見られます", id: "home_history_upgrade", titleColor: theme.accentText })}`)}
${ui.section("連携")}
<div style="display: flex; gap: 12px; padding: 0 16px">${tile("key", "API トークン", "1", "account_api_tokens")}${tile("plug", "連携レシピ", "", "open_recipes")}</div>`;
  },
  Tokens: (theme, ui) => {
    return `${ui.nav({ back: "Signalarm", title: "API トークン" })}
<div style="height: 8px"></div>
${ui.card(`<div style="display: flex; justify-content: space-between; align-items: center">${ui.label("新しいトークン", theme.accentText)}${savedBadge(theme)}</div>
<div data-a11y="api_token_secret" style="font-family: ${mono}; font-size: 14px; line-height: 22px; word-break: break-all">${secret}</div>
<div style="display: flex; gap: 10px">${ui.button("トークンをコピー", { id: "api_token_copy", height: 44, iconName: "copy" })}${ui.button("完了", { id: "api_token_dismiss_issued", kind: "secondary", height: 44, grow: false })}</div>`, { tint: true, pad: "16px", gap: 12 })}
${ui.section("トークン")}
${ui.card(`<div style="padding: 16px 16px 4px; display: flex; gap: 12px; align-items: flex-start">
<div style="flex: 1; display: flex; flex-direction: column; gap: 4px"><span data-a11y="api_token_name_&lt;id&gt;" style="font-size: 17px; font-weight: 600">GitHub Actions</span><span data-a11y="api_token_&lt;id&gt;" style="font-family: ${mono}; font-size: 13px; color: ${theme.fg2}">${tokenDisplayPrefix}</span></div>
${ui.button("失効する", { id: "api_token_revoke_&lt;id&gt;", kind: "danger", height: 32, grow: false })}
</div>
<div style="display: flex; flex-wrap: wrap; gap: 4px 16px; padding: 4px 16px 14px; font-size: 12px; color: ${theme.fg3}"><span>12月20日に発行</span><span data-a11y="api_token_last_used_&lt;id&gt;">最後に使われた日時: 12月24日 9:41</span></div>
${ui.divider(0)}
${ui.row({ title: `<span style="font-size: 15px">23:00〜7:00 は鳴らさない (Asia/Tokyo)</span>`, id: "api_token_quiet_hours_&lt;id&gt;", lead: ui.iconTile("moon", { size: 32 }) })}
${ui.divider(0)}
<div style="padding: 14px 16px; display: flex; flex-direction: column; gap: 10px">${ui.code(curl, { copyID: "api_token_curl_copy_&lt;id&gt;" })}<div data-a11y="curl_example_fire_time" style="font-size: 13px; line-height: 20px; color: ${theme.fg3}">${fireNote}</div></div>
${ui.divider(0)}
<div style="padding: 14px 16px 16px; display: flex; flex-wrap: wrap; gap: 8px; align-items: center"><span style="font-size: 13px; color: ${theme.fg3}; margin-right: 4px">レシピ</span>${["GitHub Actions", "Home Assistant", "Shortcuts"].map((recipeName) => ui.chip(recipeName, { id: "api_token_recipe_&lt;rawValue&gt;" })).join("")}</div>`)}
<div style="height: 24px"></div>
<div style="padding: 0 16px; display: flex; flex-direction: column; gap: 10px">
<input data-a11y="api_token_name" aria-label="名前" placeholder="名前 (任意。例: GitHub Actions)" style="height: 52px; border: 0; border-radius: 16px; background: ${theme.panel}; box-shadow: inset 0 0 0 1px ${theme.hair2}; padding: 0 16px; font-family: ${sans}; font-size: 16px; color: ${theme.fg}">
${ui.button("トークンを発行", { id: "api_token_issue", kind: "secondary" })}
</div>
${ui.footnote("無料プランはトークン 1 つと月 50 回のアラームまで", theme.fg3, "center")}`;
  },
  Recipes: (theme, ui) => {
    // レシピの連携先の 2 文字の頭文字の台
    const monogram = (letters) => `<span style="width: 40px; height: 40px; border-radius: 12px; background: ${theme.inset}; display: flex; align-items: center; justify-content: center; font-family: ${mono}; font-size: 13px; font-weight: 600; color: ${theme.fg2}; flex-shrink: 0">${letters}</span>`;
    return `${ui.nav({ back: "Signalarm", title: "連携レシピ" })}
<p style="margin: 12px 24px 18px; font-size: 15px; line-height: 26px; color: ${theme.fg2}">どのレシピも最後は <span style="font-family: ${mono}; font-size: 13px; color: ${theme.accentText}; background: ${theme.accentSoft}; padding: 2px 6px; border-radius: 6px">POST /v1/alarms</span> への 1 リクエストです。スニペットにはトークンが埋め込まれています。</p>
${ui.card(([
      ["cron / shell", "スクリプト・crontab・CI から 1 行の curl で鳴らす", "sh", "shell"],
      ["GitHub Actions", "workflow の完了・失敗時に鳴らす", "GH", "githubActions"],
      ["Home Assistant", "任意のオートメーションから呼べる rest_command", "HA", "homeAssistant"],
      ["Shortcuts", "「URL の内容を取得」アクションで鳴らす", "SC", "shortcuts"],
      ["Grafana", "アラートの発火時に鳴らす Webhook 通知先", "GF", "grafana"],
      ["Uptime Kuma", "モニターがダウンした時に鳴らす Webhook 通知", "UK", "uptimeKuma"],
    ]).map(([recipeName, recipeDescription, recipeMonogram, id], i) => (i ? ui.divider(68) : "") + ui.row({ title: `<span style="font-weight: 600">${recipeName}</span>`, sub: recipeDescription, lead: monogram(recipeMonogram), id: `recipe_${id}` })).join(""))}
${ui.section("リファレンス")}
${ui.card(ui.row({ title: "API リファレンス", id: "recipes_api_reference", lead: ui.iconTile("book", { size: 32 }), chevron: false, trail: `<span style="display: flex">${icon("external", 16, theme.fg4, 2)}</span>` }))}`;
  },
  RecipeDetail: (theme, ui) => {
    // 手順の 1 つのスニペット (ラベルとコードブロック)。index はコピーボタンの accessibilityIdentifier の番号。
    // wrap の既定 true は、短いコマンドを画面の幅で折り返して横スクロールを出さないため (YAML だけは字下げを保つため false で渡す)
    const snippet = (snippetLabel, body, index, wrap = true) => `<div style="padding: 20px 24px 8px; font-family: ${mono}; font-size: 12px; color: ${theme.fg2}">${snippetLabel}</div><div style="padding: 0 16px">${ui.code(body, { copyID: `recipe_copy_githubActions_${index}`, wrap })}</div>`;
    return `${ui.nav({ back: "連携レシピ", title: "GitHub Actions", trailing: `<span data-a11y="recipe_open_web" aria-label="Web でこのレシピを見る" style="width: 44px; height: 44px; display: flex; align-items: center; justify-content: center">${icon("external", 20, theme.accentText)}</span>` })}
${ui.section("手順")}
${ui.card(([
      "トークンをリポジトリの secret「SIGNALARM_TOKEN」に登録します。「gh secret set」はプロンプトでトークンを貼り付けるため、シェルの履歴に残りません",
      "job の末尾にステップを追加します。「if: always()」で失敗時にも鳴り、「if: failure()」なら失敗時だけ鳴ります",
    ]).map((stepText, i) => `${i ? ui.divider(56) : ""}<div style="display: flex; gap: 14px; padding: 14px 16px"><span style="width: 26px; height: 26px; border-radius: 13px; background: ${theme.accent}; color: ${theme.onAccent}; font-family: ${mono}; font-size: 12px; font-weight: 600; display: flex; align-items: center; justify-content: center; flex-shrink: 0">${i + 1}</span><span style="font-size: 15px; line-height: 24px">${stepText}</span></div>`).join(""))}
${snippet("gh secret set", "gh secret set SIGNALARM_TOKEN", 0)}
${snippet("API token (paste at the prompt)", secret, 1)}
${snippet(".github/workflows/deploy.yml", `      - name: Ring my iPhone
        if: always()
        env:
          SIGNALARM_TOKEN: \${{ secrets.SIGNALARM_TOKEN }}
          WORKFLOW: \${{ github.workflow }}
          STATUS: \${{ job.status }}
        run: |
          curl -sS --fail-with-body -X POST https://api.signalarm.app/v1/alarms \\
            -H "Authorization: Bearer $SIGNALARM_TOKEN" \\
            -H "Content-Type: application/json" \\
            -d "$(jq -cn --arg title "$WORKFLOW: $STATUS" '{fire_in: 0, title: $title}')"`, 2, false)}`;
  },
  Settings: (theme, ui) => {
    // 設定の 1 行 (題と右端の値)。id は accessibilityIdentifier
    const line = (title, value, id) => `<div data-a11y="${id}" style="display: flex; align-items: center; gap: 12px; min-height: 52px; padding: 10px 16px"><span style="flex: 1; font-size: 16px">${title}</span>${value}</div>`;
    return `${ui.nav({ back: "Signalarm", title: "設定" })}
${ui.section("プラン")}
${ui.card(`${line("プラン", `<span style="display: inline-flex; height: 26px; align-items: center; padding: 0 12px; border-radius: 999px; background: ${theme.inset}; font-size: 13px; font-weight: 600">無料</span>`, "settings_plan")}
${ui.divider()}
<div data-a11y="settings_monthly_usage" style="padding: 12px 16px 16px; display: flex; flex-direction: column; gap: 10px"><div style="display: flex; justify-content: space-between; align-items: baseline"><span style="font-size: 16px">今月のアラームの登録</span><span style="font-family: ${mono}; font-size: 15px; color: ${theme.fg2}">12 / 50 件</span></div><div style="height: 8px; border-radius: 4px; background: ${theme.inset}; overflow: hidden"><div style="width: 24%; height: 100%; background: ${theme.accent}; border-radius: 4px"></div></div></div>
<div style="padding: 0 16px 16px">${ui.button("Pro にアップグレード", { id: "settings_upgrade_button", height: 50 })}</div>`)}
${ui.section("権限")}
${ui.card(`${ui.row({ title: "アラーム", value: "許可済み", id: "settings_permission_alarms", lead: ui.iconTile("bell", { size: 32 }) })}${ui.divider(60)}${ui.row({ title: "通知", value: `<span style="color: ${theme.danger}">拒否</span>`, id: "settings_permission_notifications", lead: ui.iconTile("phone", { size: 32 }) })}`)}
${ui.section("アカウント")}
${ui.card(`${line("アカウント ID", `<span style="font-family: ${mono}; font-size: 13px; color: ${theme.fg3}">x8KqT2…Vn4P2mZ</span>`, "settings_account_id")}
${ui.divider()}
<div style="padding: 12px 16px; display: flex; flex-direction: column; gap: 10px"><button data-a11y="settings_sign_in_with_apple" style="height: 48px; border: 0; border-radius: 999px; background: ${theme.appleBg}; color: ${theme.appleFg}; font-family: ${sans}; font-size: 16px; font-weight: 600; display: flex; align-items: center; justify-content: center; gap: 8px">${appleLogo(theme.appleFg)}Appleでサインイン</button><div style="font-size: 13px; line-height: 19px; color: ${theme.fg3}">複数の iPhone で同じ API トークンを使う時や機種変更で引き継ぐ時にサインインします。無料プランでは、このアカウントに最後に追加した iPhone でだけアラームが鳴ります。</div></div>
${ui.divider()}
${ui.row({ title: "お問い合わせ", id: "settings_contact_us" })}`)}
${ui.section("法務情報")}
${ui.card([["利用規約", ""], ["プライバシーポリシー", ""], ["特定商取引法に基づく表記", ""], ["OSS ライセンス", "settings_oss_licenses"]].map(([legalTitle, legalID], i) => (i ? ui.divider() : "") + ui.row({ title: legalTitle, id: legalID })).join(""))}
<div style="height: 28px"></div>
<div style="padding: 0 16px">${ui.button("アカウントを削除", { id: "settings_delete_account", kind: "danger", height: 52 })}</div>`;
  },
  ContactUs: (theme, ui) => {
    // お問い合わせの種別の 1 つのカプセル。selected で選んだ見た目にし、id は種別の rawValue
    const pill = (typeLabel, selected, id) => `<button data-a11y="contact_us_type_${id}" style="flex: 1; height: 44px; padding: 0 6px; border: 0; border-radius: 999px; font-family: ${sans}; font-size: 13px; font-weight: ${selected ? 600 : 500}; display: flex; align-items: center; justify-content: center; gap: 4px; white-space: nowrap; ${selected ? `background: ${theme.accent}; color: ${theme.onAccent}` : `background: ${theme.panel}; color: ${theme.fg2}; box-shadow: inset 0 0 0 1px ${theme.hair2}`}">${selected ? icon("check", 13, theme.onAccent, 2.4) : ""}${typeLabel}</button>`;
    return `${ui.nav({ back: "設定", title: "お問い合わせ" })}
${ui.section("種別")}
<div style="display: flex; gap: 8px; padding: 0 16px">${pill("バグ・不具合", true, "bug")}${pill("ご意見・ご要望", false, "feedback")}${pill("その他", false, "other")}</div>
${ui.section("内容")}
<div style="padding: 0 16px"><textarea data-a11y="contact_us_content" aria-label="内容" style="display: block; width: 100%; height: 160px; border: 0; border-radius: 20px; background: ${theme.panel}; box-shadow: inset 0 0 0 1px ${theme.hair2}; padding: 14px 16px; font-family: ${sans}; font-size: 16px; color: ${theme.fg}; resize: none"></textarea></div>
${ui.footnote("不具合の場合はどの画面で何が起きたかを教えてください")}
${ui.section("返信先のメールアドレス")}
<div style="padding: 0 16px"><input data-a11y="contact_us_email" aria-label="返信先のメールアドレス" placeholder="you@example.com" style="width: 100%; height: 52px; border: 0; border-radius: 16px; background: ${theme.panel}; box-shadow: inset 0 0 0 1px ${theme.hair2}; padding: 0 16px; font-family: ${sans}; font-size: 16px; color: ${theme.fg}"></div>
${ui.footnote("bannzai.app@gmail.com から返信します")}
<div style="height: 24px"></div>
<div style="padding: 0 16px">${ui.button("送信", { id: "contact_us_submit", disabled: true })}</div>
${ui.section("メールで問い合わせる")}
${ui.card(ui.row({ title: "bannzai.app@gmail.com", id: "contact_us_email_link", lead: ui.iconTile("mail", { size: 32 }) }))}`;
  },
  Paywall: (theme, ui) => {
    // ペイウォールの特典の 2×2 のタイルの 1 枚
    const benefit = (iconName, text) => `<div style="background: ${theme.panel}; border-radius: 18px; padding: 14px; display: flex; flex-direction: column; gap: 12px">${ui.iconTile(iconName, { accent: true, size: 36 })}<span style="font-size: 14px; line-height: 20px; font-weight: 600">${text}</span></div>`;
    // ペイウォールのプランの 1 枚。chipText の既定 "" はチップを出さない (年額のプランだけが「おすすめ」のチップを持つ)
    const plan = ({ name, chipText = "", note, price, period, selected, id }) => `<button data-a11y="${id}" style="width: 100%; border: 0; border-radius: 20px; padding: 16px; text-align: left; font-family: ${sans}; color: ${theme.fg}; display: flex; align-items: center; gap: 14px; ${selected ? `background: ${theme.tint}; box-shadow: inset 0 0 0 2px ${theme.accent}` : `background: ${theme.panel}; box-shadow: inset 0 0 0 1px ${theme.hair2}`}">
<span style="width: 24px; height: 24px; border-radius: 12px; flex-shrink: 0; display: flex; align-items: center; justify-content: center; ${selected ? `background: ${theme.accent}` : `box-shadow: inset 0 0 0 2px ${theme.hair2}`}">${selected ? icon("check", 14, theme.onAccent, 2.6) : ""}</span>
<span style="flex: 1; min-width: 0; display: flex; flex-direction: column; gap: 4px"><span style="display: flex; gap: 8px; align-items: center"><span style="font-size: 17px; font-weight: 600">${name}</span>${chipText ? ui.chip(chipText, { filled: true }) : ""}</span><span style="font-size: 12px; line-height: 17px; color: ${theme.fg3}">${note}</span></span>
<span style="display: flex; flex-direction: column; align-items: flex-end; flex-shrink: 0"><span style="font-family: ${mono}; font-size: 14px; font-weight: 600">${price}</span><span style="font-size: 12px; color: ${theme.fg3}">${period}</span></span>
</button>`;
    return `<div style="height: 54px; flex-shrink: 0"></div>
<div style="display: flex; justify-content: flex-end; padding: 0 16px; height: 44px; align-items: center"><button data-a11y="paywall_close_button" aria-label="閉じる" style="width: 32px; height: 32px; border: 0; border-radius: 16px; background: ${theme.inset}; display: flex; align-items: center; justify-content: center">${icon("close", 16, theme.fg2, 2)}</button></div>
<div style="padding: 4px 24px 0; display: flex; flex-direction: column; gap: 12px">
${ui.label("Signalarm Pro", theme.accentText)}
<h1 style="margin: 0; font-size: 28px; line-height: 38px; font-weight: 700; letter-spacing: -0.02em">もっと多くのサービスと すべてのアラームの記録を</h1>
<p style="margin: 0; font-size: 15px; line-height: 24px; color: ${theme.fg2}">無料プランではトークン 1 つ・月 50 回までアラームを登録できます。Pro では月 1000 件のアラームを登録でき トークン数と履歴件数の上限がなくなります。</p>
</div>
<div style="display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 10px; padding: 22px 16px 0">${benefit("key", "サービスごとのトークン")}${benefit("alarm", "月 1000 件のアラーム")}${benefit("history", "すべてのアラーム履歴")}${benefit("devices", "すべての iPhone で鳴る")}</div>
<div style="padding: 28px 16px 0; display: flex; flex-direction: column; gap: 10px">
${plan({ name: "年額", chipText: "おすすめ", note: "月あたり [月額換算の価格] (年払い)", price: "[年額の価格]", period: "年", selected: true, id: "paywall_yearly_button" })}
${plan({ name: "月額", note: "いつでも解約できます", price: "[月額の価格]", period: "月", selected: false, id: "paywall_monthly_button" })}
</div>
<div style="padding: 18px 16px 0">${ui.button("年額で続ける", { id: "paywall_continue_button" })}</div>
<div data-a11y="paywall_sign_in_with_apple_required" style="padding: 12px 28px 0; font-size: 12px; line-height: 18px; color: ${theme.fg2}; text-align: center">Pro の購入には Sign in with Apple が必要です。メールアドレスと氏名は求めません。</div>
<div style="padding: 10px 28px 0; font-size: 11px; line-height: 17px; color: ${theme.fg3}; text-align: center">iPhone の「設定」アプリの自分の名前 →「サブスクリプション」で解約するまで自動更新されます。価格はお住まいの地域の通貨で表示されます。</div>
<div style="padding: 16px 16px 0; display: flex; flex-wrap: wrap; justify-content: center; gap: 4px 18px; font-size: 13px"><a href="#" data-a11y="paywall_restore" style="color: ${theme.fg2}">購入を復元</a><a href="#" style="color: ${theme.fg2}">利用規約</a><a href="#" style="color: ${theme.fg2}">プライバシー</a><a href="#" data-a11y="paywall_specified_commercial_transaction_act_link" style="color: ${theme.fg2}">特定商取引法に基づく表記</a></div>`;
  },
};

// ---- 表紙 (Main) : 案の名前とトークン ----
// 表紙のアートボードの大きさ。横 1120 は色見本 8 色を 1 行に並べられる幅、縦 640 は案の名前・説明・色見本 2 行が収まる高さ (PNG で確かめた)
const mainSize = { w: 1120, h: 640 };

// 表紙のアートボードの .dc.html の全文 (案の名前・説明と、ダーク・ライトの色見本)
const mainBoard = () => {
  const dark = themes.dark;
  // 色見本 1 つ (色の面と、役割の名前と値)
  const swatch = (name, hex, theme) => `<div style="display: flex; flex-direction: column; gap: 6px"><span style="width: 100%; height: 56px; border-radius: 14px; background: ${hex}; box-shadow: inset 0 0 0 1px ${theme.hair2}"></span><span style="font-family: ${mono}; font-size: 11px; color: ${dark.fg2}">${name}</span><span style="font-family: ${mono}; font-size: 11px; color: ${dark.fg3}">${hex}</span></div>`;
  // 1 つのテーマの色見本を横に並べた行
  const rowOf = (theme, label) => `<div style="display: flex; flex-direction: column; gap: 10px"><span style="font-family: ${mono}; font-size: 11px; letter-spacing: 0.12em; color: ${dark.fg3}">${label}</span><div style="display: grid; grid-template-columns: repeat(8, minmax(0, 1fr)); gap: 12px">${swatch("bg", theme.bg, theme)}${swatch("panel", theme.panel, theme)}${swatch("inset", theme.inset, theme)}${swatch("tint", theme.tint, theme)}${swatch("accent", theme.accent, theme)}${swatch("accentText", theme.accentText, theme)}${swatch("info", theme.info, theme)}${swatch("danger", theme.danger, theme)}</div></div>`;
  return artboardDocument({
    title: "Signalarm 再デザイン案 Signal Console",
    css: "body{margin:0}\n*{box-sizing:border-box}",
    rootStyle: `width: ${mainSize.w}px; height: ${mainSize.h}px; background: ${dark.bg}; color: ${dark.fg}; font-family: ${sans}; padding: 56px 64px; display: flex; flex-direction: column; gap: 28px`,
    body: `<div style="display: flex; justify-content: space-between; align-items: flex-end">
<div style="display: flex; flex-direction: column; gap: 10px"><span style="font-family: ${mono}; font-size: 12px; letter-spacing: 0.16em; color: ${dark.accentText}">SIGNALARM · REDESIGN · OPUS 5.5</span><h1 style="margin: 0; font-size: 56px; line-height: 64px; font-weight: 700; letter-spacing: -0.03em">Signal Console</h1><p style="margin: 0; font-size: 17px; line-height: 27px; color: ${dark.fg2}; max-width: 640px">情報・操作・文言は今のアプリのまま。枠線をやめて面の明暗で区切り、数字と記号を等幅で揃え、ボタンをカプセル形にした案です。</p></div>
<div style="display: flex; align-items: baseline; gap: 10px"><span style="font-family: ${mono}; font-size: 64px; font-weight: 500; letter-spacing: -0.04em; color: ${dark.accentText}">11:30</span><span style="color: ${dark.fg2}">午前 · 今日</span></div>
</div>
${rowOf(dark, "DARK")}
${rowOf(themes.light, "LIGHT")}
<div style="display: flex; gap: 32px; font-size: 13px; color: ${dark.fg2}"><span>本文 Inter / Noto Sans JP (アプリでは SF Pro とヒラギノ)</span><span style="font-family: ${mono}">数字・ラベル JetBrains Mono (アプリでは SF Mono)</span><span>角丸 カード 20 / ボタン カプセル</span></div>
`,
    width: mainSize.w,
    height: mainSize.h,
  });
};

// キャンバスの 1 行に並べる画面の組と、行の見出し。画面は名前からアートボードの題への対応
const rows = [
  ["オンボーディング", {
    OnboardingConcept: "オンボーディング コンセプト",
    OnboardingAlarms: "オンボーディング アラームの許可",
    OnboardingPush: "オンボーディング 通知の許可",
    OnboardingToken: "オンボーディング 最初の API トークン",
    OnboardingTokenSent: "オンボーディング リクエスト送信後",
  }],
  ["ホームと API トークン", { Home: "ホーム", Tokens: "API トークン" }],
  ["連携レシピ", { Recipes: "連携レシピ", RecipeDetail: "レシピ詳細 GitHub Actions" }],
  ["設定・お問い合わせ・ペイウォール", { Settings: "設定", ContactUs: "お問い合わせ", Paywall: "ペイウォール" }],
];
// 画面の名前から、アートボードの題への対応
const titles = Object.assign({}, ...rows.map(([, rowScreens]) => rowScreens));
if (Object.keys(titles).sort().join() !== Object.keys(screens).sort().join()) {
  throw new Error(`rows の画面 (${Object.keys(titles).join(", ")}) と screens の画面 (${Object.keys(screens).join(", ")}) が一致しない`);
}

// ---- アートボードと canvas.json : ページ「ダーク」「ライト」に、行ごとの見出しを付けて並べる ----
writeFileSync(join(outDir, "Main.dc.html"), mainBoard());
const boards = { "Main.dc.html": { x: 0, y: 0, ...mainSize, title: "表紙: 案の名前とトークン", page: "dark" } };
const notes = {};
const order = ["Main.dc.html"];
for (const theme of Object.values(themes)) {
  // ダークのページは表紙の下に、行の間と同じ余白 120 と見出しの 240 を空けて最初の行を置く。
  // 表紙の無いライトのページは、見出しの 240 にページの上端からの余白 60 を足した位置から始める
  let y = theme.page === "dark" ? mainSize.h + 120 + 240 : 240 + 60;
  rows.forEach(([rowTitle, rowScreens], rowIndex) => {
    // 見出しは行の 240 上に置く。maxW の 2310 は、最も長い 5 枚の行の幅 (390 × 5 + 80 × 4 = 2270) に余白を足した幅
    notes[`${theme.page}_row${rowIndex}`] = { x: 0, y: y - 240, text: rowTitle, kind: "title1", maxW: 2310, page: theme.page };
    let x = 0, rowHeight = 0;
    for (const screenName of Object.keys(rowScreens)) {
      const file = `${screenName}${theme.id}.dc.html`;
      const boardHeight = heights[file] || minHeight;
      boards[file] = { x, y, w: screenWidth, h: boardHeight, title: `${titles[screenName]} (${theme.pageName})`, page: theme.page };
      writeFileSync(join(outDir, file), page(theme, boards[file].title, screens[screenName](theme, components(theme)), file));
      order.push(file);
      // アートボードの幅に、隣との間の 80 を足す
      x += screenWidth + 80;
      rowHeight = Math.max(rowHeight, boardHeight);
    }
    // 行の下に 120 空け、次の行の見出しの 240 を足す
    y += rowHeight + 120 + 240;
  });
}
// shoot-artboards.sh が撮るアートボードの一覧は、キャンバスに並べる順と同じにする
writeFileSync(join(outDir, "files.txt"), order.join("\n") + "\n");
writeFileSync(join(outDir, "canvas.json"), JSON.stringify({
  // デザインキャンバスの型が読む canvas.json の形式の版 (型の説明書が書く版 3)
  v: 3,
  // 作った時刻は、生成し直しても canvas.json が変わらないよう (冪等) 最初に生成した時刻に固定する
  createdOnFiles: { v: 1, at: "2026-12-24T08:30:00Z" },
  title: "Signalarm Redesign (Opus 5.5)",
  launch: { view: "canvas", page: "dark" },
  pages: Object.values(themes).map((theme) => ({ id: theme.page, name: theme.pageName })),
  boards,
  order,
  notes,
  designSystems: [],
}, null, 2) + "\n");
// ---- ../tokens.md の色の表 : themes の値から、印の間の行を書き直す ----
// 役割ごとの [この案の名前, 今のトークン, 使う場所]。名前は themes のキー
const colorRoles = [
  ["bg", "`night`", "画面の背景"],
  ["panel", "`panel`", "カード・行・入力欄"],
  ["inset", "`nightInset`", "コードブロック・アイコンの台・チップ・進捗バーの溝"],
  ["tint", "(新規)", "次に鳴るアラーム・発行したトークン・選んだプランなど、目立たせるカードの面"],
  ["fg", "`paper`", "主な文字"],
  ["fg2", "`paperSecondary`", "リード文・本文"],
  ["fg3", "`paperTertiary`", "注記・セクション見出し・日時"],
  ["fg4", "`paperQuaternary`", "シェブロン・時間帯スキップの点"],
  ["hair", "`hairline`", "カードの中の区切り線"],
  ["hair2", "`hairlineStrong`", "入力欄・副ボタン・選んでいないプランの縁"],
  ["accent", "`signal`", "主ボタン・番号の丸・進捗・選択"],
  ["accentText", "`signalText`", "見出しラベル・戻るボタン・リンク"],
  ["accentSoft", "`signalSoft`", "アイコンの台・コピーボタン・tint のカードの縁"],
  ["onAccent", "`onSignal`", "オレンジの上の文字 (Light も黒にして、白より読みやすくした)"],
  ["info", "(新規)", "履歴の「この iPhone に登録済み」の点"],
  ["danger", "`destructive`", "失効・アカウント削除・拒否"],
];
// rgba の値を「fg の 76%」「#F97316 の 16%」の形にする。hex はそのまま返す
const describeColor = (value, theme) => {
  const match = value.match(/^rgba\((\d+),(\d+),(\d+),([\d.]+)\)$/);
  if (!match) return value;
  const hex = `#${match.slice(1, 4).map((n) => Number(n).toString(16).padStart(2, "0")).join("").toUpperCase()}`;
  return `${hex === theme.fg.toUpperCase() ? "fg" : hex} の ${Math.round(Number(match[4]) * 100)}%`;
};
const tokensPath = join(outDir, "..", "tokens.md");
const [beforeTable, rest] = readFileSync(tokensPath, "utf8").split("<!-- colors:begin -->\n");
if (rest === undefined || !rest.includes("<!-- colors:end -->")) throw new Error(`${tokensPath} に <!-- colors:begin --> と <!-- colors:end --> の行が無い`);
writeFileSync(tokensPath, [
  beforeTable,
  "<!-- colors:begin -->\n",
  "| この案の名前 | 今のトークン | Dark | Light | 使う場所 |\n| --- | --- | --- | --- | --- |\n",
  ...colorRoles.map(([key, current, usage]) => `| ${key} | ${current} | ${describeColor(themes.dark[key], themes.dark)} | ${describeColor(themes.light[key], themes.light)} | ${usage} |\n`),
  rest.slice(rest.indexOf("<!-- colors:end -->")),
].join(""));
console.log(`wrote ${order.length} artboards`);
