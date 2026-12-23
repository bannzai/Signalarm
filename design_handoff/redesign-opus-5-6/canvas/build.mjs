// Signalarm の画面デザイン案 (Opus 5.6) のアートボード (.dc.html) と canvas.json を生成する。
// 画面の構成はここが正で、ダーク / ライト / 英語は同じ構成に色と文言を当てて出力する。同じ入力から同じファイルを上書きする (冪等)。
//
// 実行: node design_handoff/redesign-opus-5-6/canvas/build.mjs
import { mkdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const outDir = join(dirname(fileURLToPath(import.meta.url)), "project");
mkdirSync(outDir, { recursive: true });

// 色の意味と使う場所は ../tokens.md
const ORANGE = "#F97316";
const INK = "#0A0A0B";
const themes = {
  Dark: { bg: INK, band: "#17181B", raised: "#26272B", fg: "#F4F4F1", fg2: "rgba(244,244,241,0.80)", fg3: "rgba(244,244,241,0.62)", rule: "rgba(244,244,241,0.14)", edge: "rgba(244,244,241,0.34)", danger: "#FF6B61" },
  Light: { bg: "#FFFFFF", band: "#F2F2EF", raised: "#E4E4E0", fg: INK, fg2: "rgba(10,10,11,0.78)", fg3: "rgba(10,10,11,0.64)", rule: "rgba(10,10,11,0.14)", edge: "rgba(10,10,11,0.40)", danger: "#C4221A" },
};
const SANS = "-apple-system, 'SF Pro Text', 'Hiragino Sans', 'Noto Sans JP', system-ui, sans-serif";
const MONO = "ui-monospace, 'SF Mono', Menlo, monospace";
const DIGITS = "'Barlow Condensed', 'Hiragino Sans', sans-serif";
const SECRET = "alm_9f2cEXAMPLEtoken0000000000000000";
const API = "https://api.signalarm.app/v1/alarms";

const iconPaths = {
  gear: `<circle cx="12" cy="12" r="3.2"/><path d="M12 2.8v3M12 18.2v3M2.8 12h3M18.2 12h3M5.5 5.5l2.1 2.1M16.4 16.4l2.1 2.1M18.5 5.5l-2.1 2.1M7.6 16.4l-2.1 2.1"/><circle cx="12" cy="12" r="6.6"/>`,
  chevron: `<path d="m9.5 6 6 6-6 6"/>`,
  back: `<path d="m15 5-7 7 7 7"/>`,
  close: `<path d="M6 6l12 12M18 6 6 18"/>`,
  copy: `<rect x="8.5" y="8.5" width="12" height="12" rx="2.5"/><path d="M4.5 15.5v-9a2 2 0 0 1 2-2h9"/>`,
  key: `<circle cx="7.5" cy="12" r="4"/><path d="M11.5 12H21v3.5M17 12v3"/>`,
  plug: `<path d="M9 2.5V8M15 2.5V8M6 8h12v3.5a6 6 0 0 1-12 0V8ZM12 17.5v4"/>`,
  alarm: `<circle cx="12" cy="13" r="7.5"/><path d="M12 9v4l2.8 1.8M3.5 6.5l3-2.6M20.5 6.5l-3-2.6"/>`,
  bell: `<path d="M6 16.5V11a6 6 0 0 1 12 0v5.5l2 1.8H4l2-1.8ZM10 21h4"/>`,
  bellWaves: `<path d="M7.5 16V11.5a4.5 4.5 0 0 1 9 0V16l1.6 1.6H5.9L7.5 16ZM10.5 20.5h3M4.6 13a8 8 0 0 1 2.2-6.8M19.4 13a8 8 0 0 0-2.2-6.8"/>`,
  phone: `<rect x="7" y="2.5" width="10" height="19" rx="2.6"/><path d="M10.6 18.6h2.8"/>`,
  phones: `<rect x="8" y="3" width="8" height="18" rx="2.2"/><path d="M4.8 8.5a6 6 0 0 0 0 7M19.2 8.5a6 6 0 0 1 0 7"/>`,
  server: `<rect x="3.5" y="4" width="17" height="7" rx="2"/><rect x="3.5" y="13" width="17" height="7" rx="2"/><path d="M7 7.5h.01M7 16.5h.01"/>`,
  terminal: `<rect x="3" y="4.5" width="18" height="15" rx="2.5"/><path d="m7 9.5 3 2.5-3 2.5M12.5 15H17"/>`,
  moon: `<path d="M19.5 14.5A8 8 0 0 1 9.5 4.5a8 8 0 1 0 10 10Z"/>`,
  history: `<path d="M4 12a8 8 0 1 0 2.6-5.9L4 8.5M4 4v4.5h4.5M12 8v4.3l3 1.8"/>`,
  book: `<path d="M12 6.5C10 5 7 4.6 3.500 5v13.500c3.500-.4 6.500 0 8.500 1.500 2-1.500 5-1.900 8.500-1.500V5C17 4.600 14 5 12 6.500ZM12 6.500V20"/>`,
  web: `<path d="M8 8h8v8M16 8 6 18"/>`,
  check: `<path d="m5 12.500 4.500 4.500L19 7.500"/>`,
};
// アイコンの SVG を返す。name は iconPaths のキー、色は周りの文字色
// 既定の線の太さ 1.8 は、22 の大きさで 17pt の本文の線と並べて見て決めた
// 既定の 22 は 17pt の本文の行に並べた時に文字の高さと揃う大きさ
const icon = (name, size = 22, width = 1.8) =>
  `<svg aria-hidden="true" width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="${width}" stroke-linecap="round" stroke-linejoin="round" style="flex: none; display: block">${iconPaths[name]}</svg>`;

// アプリアイコンの 4 本の弧。オレンジの面の右上に敷く
const arcs = (size) =>
  `<svg aria-hidden="true" width="${size}" height="${size}" viewBox="0 0 200 200" fill="none" stroke="${INK}" stroke-opacity="0.08" stroke-width="17" style="position: absolute; top: 0; right: 0">${[62, 100, 138, 176].map((r) => `<circle cx="200" cy="0" r="${r}"/>`).join("")}</svg>`;

// {{ }} は .dc.html の埋め込みとして読まれるため、間に要素を挟んで文字のまま出す
const esc = (s) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/\{\{/g, "{<span>{</span>").replace(/\}\}/g, "}<span>}</span>");

// theme (themes のキー) と lang (ja / en) から、画面の名前 → アートボードの中身の HTML を作って返す
function screens(theme, lang) {
  const colors = themes[theme];
  // 画面の言語に合う方の文言を返す
  const localized = (ja, en) => (lang === "en" ? en : ja);
  // 画面の名前から、同じテーマのアートボードへのリンク先を返す。英語は 3 画面だけでつながらないため "#"
  const to = (name) => (lang === "en" ? "#" : theme === "Dark" && name === "OnboardingConcept" ? "Main.dc.html" : `${name}${theme}.dc.html`);

  // 補足の小さい文を返す
  const note = (s, style = "") => `<div style="font-size: 13px; line-height: 1.55; color: ${colors.fg3}; word-break: auto-phrase; ${style}">${s}</div>`;
  // 大きな数字を Barlow Condensed で返す。size は px
  const digits = (s, size, style = "") => `<div style="font-family: ${DIGITS}; font-weight: 600; font-size: ${size}px; line-height: 0.8; letter-spacing: -0.01em; font-variant-numeric: tabular-nums; ${style}">${s}</div>`;
  // 画面の中の区切りの見出しを返す
  const section = (title, padding = "34px 20px 10px", size = 20) => `<h2 style="margin: 0; padding: ${padding}; font-size: ${size}px; line-height: 1.3; font-weight: 700">${title}</h2>`;
  // カプセル形のボタンの style を返す。bg は塗り、fg は文字色、extra は後ろに足す CSS
  const buttonStyle = (bg, fg, extra = "") => `box-sizing: border-box; width: 100%; min-height: 56px; padding: 10px 20px; border: 0; border-radius: 28px; background: ${bg}; color: ${fg}; font-family: inherit; font-size: 17px; line-height: 1.3; font-weight: 700; display: flex; align-items: center; justify-content: center; gap: 10px; text-align: center; text-decoration: none; ${extra}`;
  // label と style のボタンを返す。href がほかのアートボードを指す時はリンクにする
  const action = (label, style, href) => (href && href !== "#" ? `<a href="${href}" style="${style}">${label}</a>` : `<button type="button" style="${style}">${label}</button>`);
  // 押すとアラームに直接つながる操作 (許可・送信・Pro) のオレンジのボタン
  const ringButton = (label, href) => action(label, buttonStyle(ORANGE, INK), href);
  // 画面の主なボタン (文字色の塗り)
  const mainButton = (label, href) => action(label, buttonStyle(colors.fg, colors.bg), href);
  // 主でない操作のボタン (薄い面の塗り)
  const quietButton = (label, href, extra = "") => action(label, buttonStyle(colors.raised, colors.fg, `min-height: 48px; font-weight: 600; font-size: 16px; ${extra}`), href);
  // 塗りの無いボタン
  const plainButton = (label, href) => action(label, buttonStyle("transparent", colors.fg2, "min-height: 48px; font-weight: 500"), href);
  // コピーのボタン
  const copyButton = (label = localized("コピー", "Copy")) => `<button type="button" style="min-height: 44px; padding: 0 0 0 12px; border: 0; background: transparent; color: ${colors.fg}; font-family: inherit; font-size: 15px; font-weight: 600; display: flex; align-items: center; gap: 6px; flex: none; white-space: nowrap">${icon("copy", 17)}${label}</button>`;
  const rowBase = `box-sizing: border-box; min-height: 56px; margin: 0 20px; padding: 14px 0; border-top: 1px solid ${colors.rule}; display: flex; align-items: center; gap: 14px; color: ${colors.fg}; text-decoration: none`;
  // 一覧の 1 行を返す。lead は iconPaths のキー、first は上の罫線を消す、danger / muted は文字色を変える
  const row = ({ label, value = "", lead = "", href, chevron = false, first = false, danger = false, muted = false }) => {
    const style = `${rowBase}${first ? "; border-top: 0" : ""}${danger ? `; color: ${colors.danger}` : ""}${muted ? `; color: ${colors.fg3}` : ""}`;
    const inner = `${lead ? `<span style="color: ${colors.fg3}">${icon(lead)}</span>` : ""}<span style="flex: 1; min-width: 0; font-size: 17px; line-height: 1.35">${label}</span>${value !== "" ? `<span style="font-size: 17px; color: ${colors.fg3}; flex: none">${value}</span>` : ""}${chevron ? `<span style="color: ${colors.fg3}">${icon("chevron", 18, 2.2)}</span>` : ""}`;
    return href ? `<a href="${href}" style="${style}">${inner}</a>` : `<div style="${style}">${inner}</div>`;
  };
  // 戻るボタンと題の上端の帯を返す。back は戻り先、trailing は右端に置く HTML
  const nav = (title, back, trailing = "") => `<div style="height: 54px"></div>
<div style="height: 48px; padding: 0 8px; display: grid; grid-template-columns: 48px minmax(0, 1fr) 48px; align-items: center">
<a href="${back}" aria-label="${localized("戻る", "Back")}" style="width: 48px; height: 48px; color: ${colors.fg}; display: flex; align-items: center; justify-content: center">${icon("back", 24, 2.2)}</a>
<h1 style="margin: 0; font-size: 17px; font-weight: 700; text-align: center">${title}</h1>${trailing || "<span></span>"}
</div>`;
  // コピーできるコードの面を返す。wrap が true の時は折り返し、false の時は右を切る
  const code = (body, label = "", wrap = false) => `<div style="background: ${colors.band}; padding: 4px 20px 18px">
<div style="min-height: 44px; display: flex; align-items: center; justify-content: space-between; gap: 12px"><span style="font-size: 13px; line-height: 1.4; font-weight: 600; color: ${colors.fg2}">${label}</span>${copyButton()}</div>
<div style="font-family: ${MONO}; font-size: 12px; line-height: 1.65; color: ${colors.fg2}; ${wrap ? "white-space: pre-wrap; overflow-wrap: anywhere" : "white-space: pre; overflow: hidden; margin-right: -20px"}">${esc(body)}</div>
</div>`;
  const curl = `curl -X POST ${API} -H 'Authorization: Bearer ${SECRET}' -H 'Content-Type: application/json' -d '{"fire_in":60,"title":"Signalarm test"}'`;
  const fireNote = note("このコマンドを送ると、1分後にこの iPhone のアラームが鳴ります。今送ると 22:19:30 に鳴ります。");

  // ---- オンボーディング ----
  // オンボーディングの進み具合の帯を返す。n は今の画面 (1〜4)
  const progress = (n) => `<div style="height: 54px"></div><div role="img" aria-label="${n} / 4" style="height: 44px; padding: 0 20px; display: flex; align-items: center; gap: 4px">${[1, 2, 3, 4].map((i) => `<span style="flex: 1; height: 4px; background: ${i <= n ? colors.fg : colors.raised}"></span>`).join("")}</div>`;
  // 既定の 36 は、390pt の幅で日本語の見出しが 2 行に収まる最大の大きさ (40 では 3 行になった)
  const heading = (eyebrow, title, lead, size = 36) => `<div style="padding: 24px 20px 0">
<div style="font-size: 15px; font-weight: 600; color: ${colors.fg3}">${eyebrow}</div>
<h1 style="margin: 10px 0 0; font-size: ${size}px; line-height: 1.18; font-weight: 800; letter-spacing: -0.01em; word-break: auto-phrase; text-wrap: balance">${title}</h1>
<p style="margin: 14px 0 0; font-size: 16px; line-height: 1.6; color: ${colors.fg2}; word-break: auto-phrase">${lead}</p></div>`;
  // オンボーディングの 1 画面を、進み具合・見出し・図・ボタンから組み立てて返す
  const onboarding = (n, head, visual, buttons) => `${progress(n)}${head}<div style="flex: 1; min-height: 20px"></div>${visual}<div style="flex: 1; min-height: 20px; max-height: 36px"></div><div style="padding: 0 20px 42px; display: flex; flex-direction: column; gap: 4px">${buttons}</div>`;
  // リクエストの流れの図の 1 段を返す。pad は上下の余白、mono は副題を等幅にする
  const band = (iconName, title, subtitle, pad, bg, mono) => `<div style="background: ${bg}; padding: ${pad}px 20px; display: flex; align-items: center; gap: 18px"><span style="color: ${colors.fg3}">${icon(iconName, 26)}</span><div><div style="font-size: 17px; line-height: 1.35; font-weight: 700">${title}</div><div style="margin-top: 2px; font-size: 13px; line-height: 1.4; color: ${colors.fg3}; ${mono ? `font-family: ${MONO}` : ""}">${subtitle}</div></div></div>`;
  const concept = onboarding(1,
    heading("Signalarm", localized("HTTP リクエストで本物のアラームを", "Ring a real alarm with an HTTP request"), localized("サービスから HTTP リクエストを<span style=\"white-space: nowrap\"> 1 つ送る</span>だけで、この iPhone が鳴ります。通知ではなくアラームなので、サイレントモードや集中モードでも、アプリを閉じていても鳴ります。", "Send one HTTP request from your service and this iPhone rings. Not a notification but an alarm that cuts through Silent mode and Focus even when the app is closed.")),
    `<div>${band("server", localized("あなたのサービス", "Your service"), "GitHub Actions · Home Assistant · cron", 11, colors.band)}${band("terminal", "Signalarm API", "POST /v1/alarms", 17, colors.raised, true)}
<div style="position: relative; overflow: hidden; background: ${ORANGE}; color: ${INK}; padding: 34px 20px 32px">${arcs(170)}<div style="position: relative; display: flex; align-items: center; gap: 18px">${icon("bellWaves", 48, 1.9)}<div><div style="font-size: 26px; line-height: 1.25; font-weight: 800">${localized("この iPhone が鳴る", "This iPhone rings")}</div><div style="margin-top: 4px; font-size: 14px; line-height: 1.4; font-weight: 500">${localized("ロック画面に AlarmKit のアラーム", "AlarmKit alarm on the Lock Screen")}</div></div></div></div></div>`,
    mainButton(localized("はじめる", "Get started"), to("OnboardingAlarms")));
  // 許可の画面の図を返す。lines は許可するとできることの文
  const permission = (iconName, title, lines) => `<div style="padding: 0 20px"><div style="display: flex; align-items: center; gap: 12px; padding-bottom: 14px; color: ${colors.fg3}">${icon(iconName, 26)}<span style="font-size: 15px; font-weight: 600">${title}</span></div>${lines.map((l) => `<div style="border-top: 1px solid ${colors.edge}; padding: 18px 0; display: flex; align-items: center; gap: 14px"><span style="flex: 1; font-size: 21px; line-height: 1.35; font-weight: 700; word-break: auto-phrase">${l}</span>${icon("check", 22, 2.4)}</div>`).join("")}</div>`;
  const alarmsStep = onboarding(2,
    heading("ステップ 1 / 3", "アラームを許可", "Signalarm は標準の時計と同じ AlarmKit で鳴ります。この許可が無いと何も鳴りません。"),
    permission("bell", "アラームにできること", ["サイレントモードと集中モードでも鳴る", "ロック画面に全画面で表示", "止めるまで鳴り続ける"]),
    ringButton("アラームを許可", to("OnboardingPush")) + plainButton("あとで", to("OnboardingPush")));
  const pushStep = onboarding(3,
    heading("ステップ 2 / 3", "通知を許可", "サービスからのアラームの依頼は、通知としてこの iPhone に届きます。通知を許可しないと、サービスからのアラームは鳴りません。"),
    permission("phone", "push の用途", ["サービスからのアラーム依頼を届ける", "バックグラウンドでアラームを登録する", "宣伝や無関係なバナーは送らない"]),
    ringButton("通知を許可", to("OnboardingToken")) + plainButton("あとで", to("OnboardingToken")));
  // トークンの全文の面を返す。onOrange は発行した直後のオレンジの面にする
  const secretBlock = (label, buttons, onOrange) => `<div style="${onOrange ? `background: ${ORANGE}; color: ${INK}` : `border-top: 1px solid ${colors.edge}`}; ${onOrange ? "padding: 20px" : "margin: 0 20px; padding: 10px 0 18px"}">${label}
<div style="font-family: ${MONO}; font-size: 19px; line-height: 1.45; font-weight: 600; overflow-wrap: anywhere">${SECRET}</div>${buttons}</div>`;
  const tokenHead = heading("ステップ 3 / 3", "最初の API トークン", "下記の curl コマンドで iPhone のアラームが鳴ります", 34);
  const tokenBody = `${secretBlock(`<div style="min-height: 44px; display: flex; align-items: center; justify-content: space-between"><span style="font-size: 15px; font-weight: 600; color: ${colors.fg2}">トークン</span>${copyButton()}</div>`, note("この iPhone に保存済み", "margin-top: 8px"), false)}${code(curl, "curl", true)}<div style="padding: 12px 20px 0">${fireNote}</div>`;
  const tokenStep = onboarding(4, tokenHead, `<div>${tokenBody}</div>`,
    ringButton("この iPhone から同じリクエストを送る", to("OnboardingTokenSent").replace("Light.", "Dark.")) + plainButton("ホームへ", to("Home")));
  const tokenSent = onboarding(4, tokenHead, `<div>${tokenBody}
<div style="position: relative; overflow: hidden; margin-top: 20px; background: ${ORANGE}; color: ${INK}; padding: 24px 20px 22px">${arcs(180)}<div style="position: relative"><div style="font-size: 15px; font-weight: 700">リクエストを送りました</div>${digits("0:42", 132, "margin: 20px 0 18px")}<div style="font-size: 15px; line-height: 1.45; font-weight: 500">0:00 になるとこの iPhone のアラームが鳴ります</div></div></div></div>`,
    mainButton("ホームへ", to("Home")));

  // ---- ホーム ----
  // ホームの上端の帯を、文字色 color で返す
  const homeBar = (color) => `<div style="height: 54px"></div><div style="position: relative; height: 52px; padding: 0 8px 0 20px; display: flex; align-items: center; justify-content: space-between; color: ${color}"><h1 style="margin: 0; font-size: 22px; font-weight: 800; letter-spacing: -0.01em">Signalarm</h1><a href="${lang === "en" ? "#" : to("Settings")}" aria-label="${localized("設定", "Settings")}" style="width: 48px; height: 48px; color: ${color}; display: flex; align-items: center; justify-content: center">${icon("gear", 25)}</a></div>`;
  // 直近のアラームの 1 行を返す
  // 時刻の列の幅は、英語だけ後ろに AM / PM が付く分を広げる
  const historyRow = (time, date, title, status, first) => `<div style="margin: 0 20px; padding: 14px 0; ${first ? "" : `border-top: 1px solid ${colors.rule};`} display: grid; grid-template-columns: ${lang === "en" ? 98 : 80}px minmax(0, 1fr); column-gap: 12px"><div>${digits(time.replace(/ (AM|PM)$/, `<span style="font-size: 19px"> $1</span>`), 34, "line-height: 1; letter-spacing: 0; white-space: nowrap")}<div style="margin-top: 3px; font-size: 13px; color: ${colors.fg3}">${date}</div></div><div style="min-width: 0"><div style="font-size: 17px; line-height: 1.4; font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis">${title}</div><div style="margin-top: 5px; display: flex; flex-wrap: wrap; gap: 2px 10px; font-size: 13px; line-height: 1.45; color: ${colors.fg3}"><span style="font-weight: 600; color: ${colors.fg2}">${status}</span><span style="font-family: ${MONO}; font-size: 12px; line-height: 19px">alm_9f2c</span></div></div></div>`;
  // ホームの連携の区画を返す。n はトークンの数
  const connect = (n) => section(localized("連携", "Connect")) + row({ label: localized("API トークン", "API tokens"), value: String(n), lead: "key", chevron: true, first: true, href: to("Tokens") }) + row({ label: localized("連携レシピ", "Integration recipes"), lead: "plug", chevron: true, href: to("Recipes") }) + `<div style="height: 48px"></div>`;
  // 登録済みのアラームへの行を返す。n は登録済みの数
  const scheduledRow = (n) => row({ label: localized("登録済みのアラーム", "Scheduled alarms"), value: String(n), lead: "alarm", chevron: true, first: true, href: lang === "en" ? "#" : "ScheduledDark.dc.html" });
  const home = `<div style="position: relative; overflow: hidden; background: ${ORANGE}; color: ${INK}">${arcs(250)}${homeBar(INK)}
<div style="position: relative; padding: 22px 20px 24px">
<div style="display: flex; justify-content: space-between; align-items: baseline; gap: 12px; font-size: 15px; line-height: 1.4"><span style="font-weight: 700">${localized("次に鳴るアラーム", "Next alarm")}</span><span style="font-weight: 500">${localized("9時間 12分後に鳴ります", "Rings in 9 hr, 12 min")}</span></div>
${lang === "en" ? digits(`07:30<span style="font-size: 50px; letter-spacing: 0"> AM</span>`, 138, "margin: 28px 0 24px -4px; white-space: nowrap") : digits("07:30", 168, "margin: 28px 0 26px -5px; white-space: nowrap")}
<div style="font-size: 17px; line-height: 1.4; font-weight: 500">${localized("明日", "Tomorrow")}</div>
<div style="font-size: 23px; line-height: 1.35; font-weight: 800; word-break: auto-phrase">${localized("リリース作業を始める時間です", "Time to start the release")}</div>
<div style="margin-top: 8px; font-family: ${MONO}; font-size: 13px; font-weight: 600">alm_9f2c</div>
</div></div>${scheduledRow(2)}<div style="height: 6px; background: ${colors.band}"></div>${section(localized("直近のアラーム", "Recent alarms")) + (lang === "en"
    ? historyRow("6:42 PM", "Dec 24", "Deploy finished", "Rang", true) + historyRow("7:15 AM", "Dec 24", "Nightly backup failed", "Rang") + historyRow("10:00 PM", "Dec 23", "Release window opens in 1 hour", "Canceled")
    : historyRow("18:42", "12月24日", "本番デプロイが完了しました", "鳴りました", true) + historyRow("7:15", "12月24日", "夜間バックアップが失敗しました", "鳴りました") + historyRow("22:00", "12月23日", "リリースまで 1 時間です", "取り消し済み"))
    + row({ label: `<span style="font-size: 15px">${localized("それより前の履歴は Pro で見られます", "Older alarms are kept in Pro")}</span>`, chevron: true, muted: true, href: to("Paywall") })}${connect(1)}`;
  const homeEmpty = `<div style="background: ${colors.band}">${homeBar(colors.fg)}
<div style="margin: 8px 20px 0; padding: 18px 0 20px; border-top: 2px solid ${colors.fg}; border-bottom: 1px solid ${colors.edge}"><div style="font-size: 17px; line-height: 1.5; font-weight: 700; word-break: auto-phrase">通知が許可されていないため、サービスからのアラームが鳴りません</div><div style="margin-top: 14px">${mainButton("設定を開く").replace("min-height: 56px", "min-height: 48px")}</div></div>
<div style="padding: 44px 20px 28px"><div style="font-size: 26px; line-height: 1.35; font-weight: 800; word-break: auto-phrase">次に鳴るアラームはありません</div><div style="margin-top: 22px">${ringButton("1 分後にテストアラームを鳴らす")}</div></div></div>
${scheduledRow(0)}<div style="height: 6px; background: ${colors.band}"></div>${section("直近のアラーム")}${row({ label: "履歴はまだありません", first: true, muted: true })}${row({ label: `<span style="font-size: 15px">それより前の履歴は Pro で見られます</span>`, chevron: true, muted: true, href: to("Paywall") })}${connect(1)}`;
  // 登録済みのアラーム 1 件を返す
  const scheduledItem = (time, date, title, first) => `<div style="margin: 0 20px; padding: 20px 0 10px; ${first ? "" : `border-top: 1px solid ${colors.rule};`}"><div style="display: flex; align-items: flex-end; gap: 12px">${digits(time, 76)}<span style="font-size: 17px; line-height: 1; font-weight: 600; color: ${colors.fg2}">${date}</span></div><div style="margin-top: 14px; display: flex; align-items: center; justify-content: space-between; gap: 12px"><span style="font-size: 16px; line-height: 1.4; flex: 1; word-break: auto-phrase">${title}</span><button type="button" style="min-height: 44px; border: 0; padding: 0; background: transparent; color: ${colors.danger}; font-family: inherit; font-size: 15px; font-weight: 600; flex: none">アラームを取り消す</button></div></div>`;
  const scheduled = `${nav("登録済みのアラーム", to("Home"))}${scheduledItem("7:30", "12月25日", "リリース作業を始める時間です", true)}${scheduledItem("9:00", "12月26日", "定期メンテナンスを始めます")}`;

  // ---- API トークン ----
  // レシピへの小さいボタンを返す
  const chip = (recipeName) => `<button type="button" style="min-height: 44px; padding: 0 16px; border: 0; border-radius: 22px; background: ${colors.raised}; color: ${colors.fg}; font-family: inherit; font-size: 15px; font-weight: 600; white-space: nowrap">${recipeName}</button>`;
  // トークン 1 件の表示を返す。showsCopy は「トークンをコピー」を出すか (発行した直後は画面の先頭に同じボタンがあるため出さない)、used は使われたことがあるか
  const tokenCard = (showsCopy, used) => `<div style="padding: 6px 20px 0"><div style="display: flex; align-items: flex-start; justify-content: space-between; gap: 12px"><div style="font-size: 28px; line-height: 1.25; font-weight: 800">GitHub Actions</div><button type="button" style="min-height: 44px; margin-top: -4px; padding: 0 16px; border: 1px solid ${colors.danger}; border-radius: 22px; background: transparent; color: ${colors.danger}; font-family: inherit; font-size: 15px; font-weight: 600; flex: none">失効する</button></div>
<div style="margin-top: 2px; font-family: ${MONO}; font-size: 15px; color: ${colors.fg2}">alm_9f2c</div>
<div style="margin-top: 10px; font-size: 13px; line-height: 1.6; color: ${colors.fg3}">${used ? "12月20日に発行<br>最後に使われた日時: 12月24日 18:42" : "12月24日に発行<br>まだ使われていません"}</div></div>
<div style="margin-top: 8px">${row({ label: used ? "23:00〜7:00 は鳴らさない (Asia/Tokyo)" : "いつでも鳴らす", lead: "moon", chevron: true, href: "QuietHoursDark.dc.html" })}</div>
${showsCopy ? `<div style="padding: 0 20px 16px">${quietButton(`${icon("copy", 18)}トークンをコピー`)}</div>` : ""}${code(curl, "curl", true)}<div style="padding: 12px 20px 0">${fireNote}</div>
<div style="padding: 20px 20px 0; font-size: 15px; font-weight: 600; color: ${colors.fg3}">レシピ</div><div style="padding: 10px 20px 0; display: flex; flex-wrap: wrap; gap: 8px">${["GitHub Actions", "Home Assistant", "Shortcuts"].map(chip).join("")}</div>`;
  // 下線だけの入力欄を返す
  const field = (id, label, placeholder, value = "") => `<div style="padding: 0 20px"><input id="${id}" aria-label="${label}" placeholder="${placeholder}" value="${value}" style="box-sizing: border-box; width: 100%; height: 56px; padding: 0; border: 0; border-bottom: 2px solid ${colors.edge}; border-radius: 0; background: transparent; color: ${colors.fg}; font-family: inherit; font-size: 17px"></div>`;
  const issueForm = `<div style="height: 32px"></div><div style="background: ${colors.band}; height: 6px"></div><div style="height: 16px"></div>${field("token-name", "名前 (任意。例: GitHub Actions)", "名前 (任意。例: GitHub Actions)")}<div style="padding: 20px 20px 0">${mainButton("トークンを発行")}</div>${note("無料プランはトークン 1 つと月 50 回のアラームまで", "padding: 14px 20px 48px")}`;
  const tokens = `${nav("API トークン", to("Home"))}${section("トークン", "14px 20px 8px", 15)}${tokenCard(true, true)}${issueForm}`;
  const tokensIssued = `${nav("API トークン", to("Home"))}${secretBlock(`<div style="padding-bottom: 12px; display: flex; justify-content: space-between; font-size: 15px"><span style="font-weight: 700">新しいトークン</span><span style="font-weight: 500">この iPhone に保存済み</span></div>`, `<div style="margin-top: 18px; display: flex; gap: 8px"><button type="button" style="${buttonStyle(INK, themes.Dark.fg, "min-height: 48px; font-size: 16px; flex: 1; width: auto")}">${icon("copy", 18)}トークンをコピー</button><button type="button" style="${buttonStyle(`${INK}1F`, INK, "min-height: 48px; font-size: 16px; width: auto")}">完了</button></div>`, true)}${section("トークン", "24px 20px 8px", 15)}${tokenCard(false, false)}${issueForm}`;
  // 鳴らさない時間帯の開始・終了の 1 つを返す
  const timeCell = (label, value) => `<div style="flex: 1"><div style="font-size: 15px; font-weight: 600; color: ${colors.fg3}">${label}</div><button type="button" aria-label="${label} ${value}" style="margin-top: 14px; padding: 0; border: 0; background: transparent; color: ${colors.fg}">${digits(value, 72)}</button></div>`;
  const quiet = `${nav("鳴らさない時間帯", to("Tokens"))}<div style="margin: 12px 20px 0; min-height: 56px; display: flex; align-items: center; justify-content: space-between"><span style="font-size: 17px; font-weight: 700">鳴らさない時間帯を設ける</span><button type="button" role="switch" aria-checked="true" aria-label="鳴らさない時間帯を設ける" style="width: 64px; height: 44px; padding: 8px 0; border: 0; background: transparent; flex: none"><span style="display: block; box-sizing: border-box; width: 64px; height: 28px; padding: 2px; border-radius: 14px; background: ${colors.fg}"><span style="display: block; margin-left: auto; width: 38px; height: 24px; border-radius: 12px; background: ${colors.bg}"></span></span></button></div>
<div style="margin: 8px 20px 0; padding: 20px 0 26px; border-top: 1px solid ${colors.rule}; display: flex; gap: 16px">${timeCell("開始", "23:00")}${timeCell("終了", "7:00")}</div>${row({ label: "タイムゾーン", value: "Asia/Tokyo", chevron: true })}
${note("アラームの時刻がこの時間帯に入るリクエストは受け付けますが、この iPhone では鳴らしません。履歴には「鳴らさない時間帯のためスキップ」と残ります。", `margin: 0 20px; padding-top: 16px; border-top: 1px solid ${colors.rule}`)}<div style="padding: 28px 20px 48px">${mainButton("保存", to("Tokens"))}</div>`;

  // ---- 連携レシピ ----
  // レシピの一覧の 1 行を返す
  const recipe = (name, summary, first, href) => `<a href="${href}" style="margin: 0 20px; padding: 17px 0; ${first ? "" : `border-top: 1px solid ${colors.rule};`} display: flex; align-items: center; gap: 12px; color: ${colors.fg}; text-decoration: none"><span style="flex: 1; min-width: 0"><span style="display: block; font-size: 22px; line-height: 1.3; font-weight: 800">${name}</span><span style="display: block; margin-top: 3px; font-size: 14px; line-height: 1.5; color: ${colors.fg3}; word-break: auto-phrase">${summary}</span></span><span style="color: ${colors.fg3}">${icon("chevron", 18, 2.2)}</span></a>`;
  const detail = to("RecipeDetail");
  const recipes = `${nav("連携レシピ", to("Home"))}<div style="margin-top: 8px; background: ${colors.band}; padding: 18px 20px 20px; font-size: 15px; line-height: 1.7; color: ${colors.fg2}">どのレシピも最後は <span style="font-family: ${MONO}; font-size: 14px; font-weight: 600; color: ${colors.fg}">POST /v1/alarms</span> への 1 リクエストです。スニペットにはトークンが埋め込まれています。</div><div style="height: 6px"></div>
${[["cron / shell", "スクリプト・crontab・CI から 1 行の curl で鳴らす"], ["GitHub Actions", "workflow の完了・失敗時に鳴らす"], ["Home Assistant", "任意のオートメーションから呼べる rest_command"], ["Shortcuts", "「URL の内容を取得」アクションで鳴らす"], ["Grafana", "アラートの発火時に鳴らす Webhook 通知先"], ["Uptime Kuma", "モニターがダウンした時に鳴らす Webhook 通知"]].map(([recipeName, summary], index) => recipe(recipeName, summary, index === 0, detail)).join("")}
${section("リファレンス")}${row({ label: "API リファレンス", lead: "book", chevron: true, first: true, href: "https://signalarm.app/api" })}<div style="height: 48px"></div>`;
  const recipeDetail = `${nav("GitHub Actions", to("Recipes"), `<a href="https://signalarm.app/recipes/github-actions" aria-label="Web でこのレシピを見る" style="width: 48px; height: 48px; color: ${colors.fg}; display: flex; align-items: center; justify-content: center">${icon("web", 26, 2)}</a>`)}${section("手順", "20px 20px 10px")}
${["トークンをリポジトリの secret「SIGNALARM_TOKEN」に登録します。「gh secret set」はプロンプトでトークンを貼り付けるため、シェルの履歴に残りません", "job の末尾にステップを追加します。「if: always()」で失敗時にも鳴り、「if: failure()」なら失敗時だけ鳴ります"].map((s, i) => `<div style="margin: 0 20px; padding: 16px 0 18px; border-top: 1px solid ${colors.rule}; display: grid; grid-template-columns: 34px minmax(0, 1fr); column-gap: 10px">${digits(i + 1, 54, "line-height: 0.86")}<div style="font-size: 16px; line-height: 1.6; color: ${colors.fg2}">${s}</div></div>`).join("")}
<div style="display: flex; flex-direction: column; gap: 2px; padding-bottom: 48px">${code("gh secret set SIGNALARM_TOKEN", "gh secret set")}${code(SECRET, "API token (paste at the prompt)")}${code(`      - name: Ring my iPhone
        if: always()
        env:
          SIGNALARM_TOKEN: \${{ secrets.SIGNALARM_TOKEN }}
          WORKFLOW: \${{ github.workflow }}
          STATUS: \${{ job.status }}
        run: |
          curl -sS --fail-with-body -X POST ${API} \\
            -H "Authorization: Bearer $SIGNALARM_TOKEN" \\
            -H "Content-Type: application/json" \\
            -d "$(jq -cn --arg title "$WORKFLOW: $STATUS" '{fire_in: 0, title: $title}')"`, ".github/workflows/deploy.yml")}</div>`;

  // ---- 設定 ----
  const settings = `${nav("設定", to("Home"))}
<div style="margin-top: 8px; background: ${colors.band}; padding: 22px 20px 24px"><h2 style="margin: 0; font-size: 15px; font-weight: 600; color: ${colors.fg3}">プラン</h2><div style="margin-top: 4px; font-size: 34px; line-height: 1.25; font-weight: 800">無料</div>
<div style="margin: 18px 0 22px; padding-top: 16px; border-top: 1px solid ${colors.rule}; display: flex; align-items: flex-end; justify-content: space-between; gap: 12px"><span style="font-size: 16px; line-height: 1.4">今月のアラームの登録</span>${digits(`12 / 50 <span style="font-family: ${SANS}; font-size: 17px; font-weight: 600; letter-spacing: 0">件</span>`, 46, "white-space: nowrap")}</div>${ringButton("Pro にアップグレード", to("Paywall"))}</div>
${section("権限")}${row({ label: "アラーム", value: "許可済み", first: true })}${row({ label: "通知", value: "許可済み" })}
${section("アカウント")}${row({ label: "アカウント ID", value: `<span style="font-family: ${MONO}; font-size: 13px">k3Xq9vTb…LmP2wRz7</span>`, first: true })}
<div style="margin: 0 20px; padding: 16px 0 18px; border-top: 1px solid ${colors.rule}"><button type="button" style="${buttonStyle(theme === "Dark" ? "#FFFFFF" : "#000000", theme === "Dark" ? "#000000" : "#FFFFFF", "min-height: 48px; font-weight: 600; gap: 6px")}"><span aria-hidden="true" style="font-family: -apple-system; font-size: 19px">&#xF8FF;</span>Apple でサインイン</button>${note("複数の iPhone で同じ API トークンを使う時や機種変更で引き継ぐ時にサインインします。無料プランでは、このアカウントに最後に追加した iPhone でだけアラームが鳴ります。", "margin-top: 12px")}</div>${row({ label: "お問い合わせ", chevron: true, href: "ContactUsDark.dc.html" })}
${section("法務情報")}${["利用規約", "プライバシーポリシー", "特定商取引法に基づく表記", "OSS ライセンス"].map((l, i) => row({ label: l, chevron: true, first: i === 0 })).join("")}
<div style="height: 28px"></div><div style="height: 6px; background: ${colors.band}"></div><div style="padding: 8px 20px 44px"><button type="button" style="min-height: 56px; padding: 0; border: 0; background: transparent; color: ${colors.danger}; font-family: inherit; font-size: 17px; font-weight: 600">アカウントを削除</button></div>`;
  // お問い合わせの種別の 1 行を返す
  const choice = (label, selected, first) => `<button type="button" aria-pressed="${selected}" style="box-sizing: border-box; width: calc(100% - 40px); margin: 0 20px; min-height: 56px; padding: 0; border: 0; ${first ? "" : `border-top: 1px solid ${colors.rule};`} background: transparent; color: ${selected ? colors.fg : colors.fg2}; font-family: inherit; font-size: 17px; font-weight: ${selected ? 700 : 400}; display: flex; align-items: center; justify-content: space-between; text-align: left">${label}${selected ? icon("check", 22, 2.6) : ""}</button>`;
  const contact = `${nav("お問い合わせ", to("Settings"))}${section("種別", "18px 20px 10px")}${choice("バグ・不具合", true, true)}${choice("ご意見・ご要望", false)}${choice("その他", false)}
${section("内容")}<div style="padding: 0 20px"><textarea aria-label="内容" style="box-sizing: border-box; width: 100%; height: 160px; padding: 14px; border: 0; border-bottom: 2px solid ${colors.edge}; border-radius: 0; background: ${colors.band}; color: ${colors.fg}; font-family: inherit; font-size: 17px; resize: none"></textarea>${note("不具合の場合はどの画面で何が起きたかを教えてください", "margin-top: 10px")}</div>
${section("返信先のメールアドレス")}${field("email", "返信先のメールアドレス", "you@example.com")}${note("bannzai.app@gmail.com から返信します", "padding: 10px 20px 0")}<div style="padding: 24px 20px 0"><button type="button" disabled style="${buttonStyle(colors.fg, colors.bg, "opacity: 0.4")}">送信</button></div>
${section("メールで問い合わせる")}${row({ label: "bannzai.app@gmail.com", chevron: true, first: true })}<div style="height: 48px"></div>`;

  // ---- ペイウォール ----
  // ペイウォールのプランの枠を返す。best は「おすすめ」の札の文言 (空なら出さない)
  // 価格の大きさは、2 つ並べた枠の幅に収まる値 (字数の多い英語を小さくする)
  const plan = (name, best, price, period, planNote, selected) => `<button type="button" aria-pressed="${selected}" style="box-sizing: border-box; flex: 1; min-width: 0; padding: ${selected ? 13 : 14}px; border: ${selected ? `2px solid ${colors.fg}` : `1px solid ${colors.edge}`}; border-radius: 16px; background: ${selected ? colors.raised : "transparent"}; color: ${colors.fg}; font-family: inherit; text-align: left; display: flex; flex-direction: column; align-items: stretch"><span style="min-height: 26px; display: flex; align-items: center; gap: 8px; font-size: 16px; font-weight: 700">${name}${best ? `<span style="padding: 3px 8px; border-radius: 11px; background: ${colors.fg}; color: ${colors.bg}; font-size: 11px; font-weight: 700; white-space: nowrap">${best}</span>` : ""}</span><span style="margin-top: 14px; display: flex; align-items: flex-end; gap: 5px">${digits(price, localized(46, 42)).replace("<div", "<span").replace("</div>", "</span>")}<span style="font-size: 13px; line-height: 1; color: ${colors.fg2}">${period}</span></span><span style="margin-top: 12px; font-size: 12px; line-height: 1.45; color: ${colors.fg2}">${planNote}</span></button>`;
  // Pro の特典の 1 行を返す。iconName は iconPaths のキー
  const benefit = (iconName, label) => `<div style="padding: 9px 0; border-top: 1px solid ${colors.rule}; display: flex; align-items: center; gap: 14px"><span style="color: ${colors.fg2}">${icon(iconName)}</span><span style="font-size: 16px; line-height: 1.4; font-weight: 600">${label}</span></div>`;
  // ペイウォールの下端の小さいリンクを返す
  const link = (label) => `<button type="button" style="min-height: 44px; border: 0; padding: 0; background: transparent; color: ${colors.fg2}; font-family: inherit; font-size: 12px; white-space: nowrap">${label}</button>`;
  // 見出しの大きさは、日本語 29・英語 34 で、画面の全長 844 に全体が収まる
  const paywall = `<div style="position: relative; overflow: hidden; background: ${ORANGE}; color: ${INK}; padding: 14px 20px 24px">${arcs(230)}<div style="position: relative"><div style="display: flex; align-items: center; justify-content: space-between"><span style="font-size: 16px; font-weight: 700">Signalarm Pro</span><a href="${to("Settings")}" aria-label="${localized("閉じる", "Close")}" style="width: 48px; height: 48px; color: ${INK}; display: flex; align-items: center; justify-content: flex-end">${icon("close", 24, 2.4)}</a></div>
<h1 style="margin: 10px 0 0; font-size: ${localized(29, 34)}px; line-height: 1.25; font-weight: 800; letter-spacing: -0.01em; word-break: auto-phrase; text-wrap: balance">${localized("もっと多くのサービスと すべてのアラームの記録を", "More services and every alarm kept")}</h1><p style="margin: 12px 0 0; font-size: 14px; line-height: 1.6; font-weight: 500">${localized("無料プランではトークン 1 つ・月 50 回までアラームを登録できます。Pro では月 1000 件のアラームを登録でき トークン数と履歴件数の上限がなくなります。", "The free plan includes one token and 50 alarms a month. Pro includes 1000 alarms a month with unlimited tokens and history.")}</p></div></div>
<div style="padding: 10px 20px 0"><div style="margin-top: -1px">${benefit("key", localized("サービスごとのトークン", "A token for every service")).replace(`border-top: 1px solid ${colors.rule}; `, "")}${benefit("alarm", localized("月 1000 件のアラーム", "1000 alarms a month"))}${benefit("history", localized("すべてのアラーム履歴", "Full alarm history"))}${benefit("phones", localized("すべての iPhone で鳴る", "Rings on all your iPhones"))}</div></div>
<div style="flex: 1; min-height: 10px"></div><div style="padding: 0 20px; display: flex; gap: 8px">${plan(localized("年額", "Yearly"), localized("おすすめ", "Best value"), localized("¥2,300", "$14.99"), localized("年", "per year"), localized("月あたり ¥191 (年払い)", "$1.24 a month billed yearly"), true)}${plan(localized("月額", "Monthly"), "", localized("¥450", "$1.99"), localized("月", "per month"), localized("いつでも解約できます", "Cancel anytime"), false)}</div>
<div style="padding: 14px 20px 0">${mainButton(localized("年額で続ける", "Continue with Yearly"))}</div>
<div style="padding: 12px 20px 0; font-size: 12px; line-height: 1.5; color: ${colors.fg2}">${localized("Pro の購入には Sign in with Apple が必要です。メールアドレスと氏名は求めません。", "Pro requires Sign in with Apple. Your email and name aren't requested.")}</div><div style="padding: 6px 20px 0; font-size: 11px; line-height: 1.5; color: ${colors.fg3}">${localized("iPhone の「設定」アプリの自分の名前 →「サブスクリプション」で解約するまで自動更新されます。価格はお住まいの地域の通貨で表示されます。", "Renews automatically until you cancel it in the iPhone Settings app under your name > Subscriptions. Prices shown in your local currency.")}</div>
<div style="padding: 0 20px 22px; display: flex; flex-wrap: wrap; justify-content: space-between">${[localized("購入を復元", "Restore"), localized("利用規約", "Terms"), localized("プライバシー", "Privacy"), localized("特定商取引法に基づく表記", "Legal notice")].map(link).join("")}</div>`;

  return { suffix: lang === "en" ? "English" : theme, colors, map: { OnboardingConcept: concept, OnboardingAlarms: alarmsStep, OnboardingPush: pushStep, OnboardingToken: tokenStep, OnboardingTokenSent: tokenSent, Home: home, HomeEmpty: homeEmpty, Scheduled: scheduled, Tokens: tokens, TokensIssued: tokensIssued, QuietHours: quiet, Recipes: recipes, RecipeDetail: recipeDetail, Settings: settings, ContactUs: contact, Paywall: paywall } };
}

// h はスクロールする画面の全長。中身を変えたら shoot-artboards.sh の実測に合わせる
const specs = {
  OnboardingConcept: ["オンボーディング 1: コンセプト", 844],
  OnboardingAlarms: ["オンボーディング 2: アラームの許可", 844],
  OnboardingPush: ["オンボーディング 3: 通知の許可", 844],
  OnboardingToken: ["オンボーディング 4: 最初の API トークン", 844],
  Home: ["ホーム", 1114],
  Tokens: ["API トークン", 1042],
  Recipes: ["連携レシピ", 971],
  RecipeDetail: ["連携レシピ: GitHub Actions", 940],
  Settings: ["設定", 1352],
  Paywall: ["ペイウォール", 844],
  OnboardingTokenSent: ["オンボーディング 4: リクエストを送った後", 1026],
  HomeEmpty: ["ホーム: アラームなし・通知が未許可", 962],
  Scheduled: ["登録済みのアラーム", 844],
  TokensIssued: ["API トークン: 発行した直後", 1166],
  QuietHours: ["鳴らさない時間帯", 844],
  ContactUs: ["お問い合わせ", 1000],
};
const mainScreens = Object.keys(specs).slice(0, 10);
const pages = [
  { id: "dark", name: "ダーク (全画面)", theme: "Dark", lang: "ja", names: mainScreens },
  { id: "light", name: "ライト (全画面)", theme: "Light", lang: "ja", names: mainScreens },
  { id: "states", name: "下の階層と状態", theme: "Dark", lang: "ja", names: Object.keys(specs).slice(10) },
  { id: "english", name: "英語", theme: "Dark", lang: "en", names: ["OnboardingConcept", "Home", "Paywall"] },
];
// 英語は履歴の行などの折り返しが変わり、全長が specs と違う画面だけを持つ。値は shoot-artboards.sh の実測
const englishHeights = { Home: 1073 };

const boards = {};
const order = [];
for (const page of pages) {
  const { suffix, colors, map } = screens(page.theme, page.lang);
  page.names.forEach((name, index) => {
    const file = suffix === "Dark" && name === "OnboardingConcept" ? "Main.dc.html" : `${name}${suffix}.dc.html`;
    const [title, baseHeight] = specs[name];
    const h = (page.lang === "en" && englishHeights[name]) || baseHeight;
    writeFileSync(join(outDir, file), `<!doctype html>
<html lang="${page.lang}">
<head>
<meta charset="utf-8">
<title>${title}</title>
<script src="./support.js"></script>
</head>
<body>
<x-dc>
<helmet>
<link href="https://fonts.googleapis.com/css2?family=Barlow+Condensed:wght@600&amp;display=swap" rel="stylesheet">
<style>
body{margin:0}
a{color:inherit}a:hover{opacity:.8}
[data-root]>*{flex-shrink:0}
</style>
</helmet>
<div data-root style="position: relative; width: 390px; height: ${h}px; box-sizing: border-box; overflow: hidden; display: flex; flex-direction: column; background: ${colors.bg}; color: ${colors.fg}; font-family: ${SANS}; -webkit-font-smoothing: antialiased">
${map[name]}
</div>
</x-dc>
<script type="text/x-dc" data-dc-script data-props='{"$preview":{"width":390,"height":${h}}}'>
class Component extends DCLogic {
renderVals() { return {}; }
}
</script>
</body>
</html>
`);
    // 470 は幅 390 のアートボードの間に 80 の余白を空ける間隔
    boards[file] = { x: index * 470, y: 0, w: 390, h, title, page: page.id, ...(/<a href="[A-Z]/.test(map[name]) ? { is_interactive: true } : {}) };
    order.push(file);
  });
}
writeFileSync(join(outDir, "canvas.json"), `${JSON.stringify({ v: 3, createdOnFiles: { v: 1, at: "2026-12-24T00:00:00Z" }, title: "Signalarm 画面デザイン案 (Opus 5.6)", launch: { view: "canvas", page: "dark" }, pages: pages.map(({ id, name }) => ({ id, name })), boards, order, notes: {}, designSystems: [] }, null, 2)}\n`);
console.log(`${order.length} artboards`);
