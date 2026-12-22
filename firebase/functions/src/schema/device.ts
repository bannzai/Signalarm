import { z } from "zod";
import { timestampSchema } from "./firestore.js";

export const devicePlatformSchema = z.enum(["ios"]);
export type DevicePlatform = z.infer<typeof devicePlatformSchema>;

/** users/{uid}/devices/{deviceId}。deviceId はアプリが送る端末識別子 (identifierForVendor) */
export const deviceSchema = z.object({
  /**
   * push の送り先の FCM トークン。FCM が登録されていないと返したら null にし、アプリが登録し直すまで送り先から外す。
   * 文書は消さずに残し、登録し直した時に createdAt (無料プランの配送先を決める登録順) を変えない
   */
  fcmToken: z.string().min(1).nullable(),
  platform: devicePlatformSchema,
  createdAt: timestampSchema,
  updatedAt: timestampSchema,
});
export type Device = z.infer<typeof deviceSchema>;
