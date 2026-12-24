// 設定のアートボードの権限の行 (アラーム・通知) にシェブロンの図形があるかを、行ごとに true / false で空白でつないで出す。
// 使い方: node settings-permission-chevrons.mjs <Settings*.dc.html のパス>
import { readFileSync } from "node:fs";

const html = readFileSync(process.argv[2], "utf8");
console.log(["settings_permission_alarms", "settings_permission_notifications"].map((id) => html.split(`data-a11y="${id}"`)[1].split("</a>")[0].includes("m9 6 6 6-6 6")).join(" "));
