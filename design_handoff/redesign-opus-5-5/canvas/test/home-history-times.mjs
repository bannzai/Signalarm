// ホームのアートボードの履歴の行に書かれた時刻を、上から順に「 / 」でつないで出す。
// 使い方: node home-history-times.mjs <Home*.dc.html のパス>
import { readFileSync } from "node:fs";

console.log(
  readFileSync(process.argv[2], "utf8")
    .split('data-a11y="home_history_&lt;id&gt;"')
    .slice(1)
    .map((row) => row.match(/<span>(\d+月\d+日 [^<]+)<\/span>/)[1])
    .join(" / "),
);
