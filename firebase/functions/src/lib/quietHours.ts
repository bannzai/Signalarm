import type { QuietHours } from "../schema/index.js";

/** date を timeZone の壁時計で見た時の、0 時からの経過分 */
function minuteOfDay(date: Date, timeZone: string): number {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone,
    hour: "2-digit",
    minute: "2-digit",
    // h23 を指定しないと 0 時が "24" と出る実装があるため、0〜23 に固定する
    hourCycle: "h23",
  }).formatToParts(date);
  const value = (type: "hour" | "minute") => Number(parts.find((part) => part.type === type)?.value);
  return value("hour") * 60 + value("minute");
}

/**
 * 発火時刻 fireAt が、API トークンに設定した鳴らさない時間帯に入るか。
 * quietHours が無い (未設定・null) 時は常に false
 */
export function isInQuietHours(fireAt: Date, quietHours: QuietHours | null | undefined): boolean {
  if (!quietHours) {
    return false;
  }
  const minute = minuteOfDay(fireAt, quietHours.timeZone);
  const { startMinute, endMinute } = quietHours;
  return startMinute < endMinute
    ? minute >= startMinute && minute < endMinute
    : minute >= startMinute || minute < endMinute;
}
