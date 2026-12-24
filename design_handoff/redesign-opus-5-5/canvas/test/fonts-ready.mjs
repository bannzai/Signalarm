// shoot-artboards.sh がブラウザで評価する document.fonts の式を取り出し、偽の document.fonts に当てた結果 (true / false) を出す。
// 使い方: node fonts-ready.mjs <shoot-artboards.sh のパス> <face の状態をコンマでつないだもの> <document.fonts.status>
import { readFileSync } from "node:fs";
import { runInNewContext } from "node:vm";

const [scriptPath, faceStatuses, status] = process.argv.slice(2);
const expression = readFileSync(scriptPath, "utf8").match(/eval "(document\.fonts.*)" 2>>/)[1];
const faces = faceStatuses.split(",").filter(Boolean).map((faceStatus) => ({ status: faceStatus }));
console.log(runInNewContext(expression, { document: { fonts: Object.assign(faces, { status, size: faces.length }) } }));
