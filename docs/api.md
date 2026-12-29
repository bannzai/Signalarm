# Signalarm API reference

Signalarm exposes one HTTPS API. Any system that can send an HTTP request with an `Authorization` header and a JSON body can schedule or cancel a real AlarmKit alarm on your iPhone, or send a silent notification to it.

> The in-app "Integration recipes" screen fills in the host and your token for you.

- Base URL: `https://api.signalarm.app`
- Format: JSON request and response bodies, UTF-8
- Time: ISO 8601 with a time zone (`2026-09-03T07:00:00Z` or `2026-09-03T16:00:00+09:00`)
- Recipes for GitHub Actions, Home Assistant, Shortcuts, Grafana, Uptime Kuma and cron: [Integration recipes](./recipes/)

## Authentication

Every request carries a personal API token as a bearer token. Issue the token from the Signalarm app; it belongs to your account and to the iPhone that runs the app.

```
Authorization: Bearer <API_TOKEN>
```

A token can be revoked from the app at any time. Requests with a missing, malformed or revoked token get `401 unauthenticated`. Treat the token like a password: keep it in a secret store (GitHub Actions secrets, Home Assistant `secrets.yaml`, an environment variable) rather than in a file you commit.

## POST /v1/alarms

Schedules an alarm on your iPhone. The server delivers the request to your device as a push, and the app registers an AlarmKit alarm that rings at the requested time, through Silent mode and Focus, even when the app is closed.

### Request

```
POST /v1/alarms
Authorization: Bearer <API_TOKEN>
Content-Type: application/json
```

| Field | Type | Required | Description |
| --- | --- | --- | --- |
| `fire_at` | string (ISO 8601, seconds precision, with a time zone) | one of `fire_at` / `fire_in`, unless `notification_only` | Absolute time to ring. At least 30 seconds ahead and at most 365 days ahead (see the lead time below). |
| `fire_in` | integer (seconds) | one of `fire_at` / `fire_in`, unless `notification_only` | Ring this many seconds after the server receives the request, at most 365 days. `0` rings as soon as possible (see the lead time below). Use it from tools whose templates cannot compute a date (Grafana, Uptime Kuma, Shortcuts). |
| `title` | string | only with `notification_only` | Shown on the alarm, or as the text of the notification. 1 to 200 characters; longer titles are rejected with `400`. When omitted the app shows `Signalarm`. |
| `id` | string (UUID) | no | Your own identifier for the alarm. Sending the same `id` again replaces the existing alarm instead of creating a second one, so a retry never rings twice. When omitted the server generates one. |
| `silent` | boolean | no | `true` registers an alarm that shows its screen and vibrates but plays no sound (see Volume and ringing duration below). Default `false`. Cannot be combined with `notification_only`. |
| `sound` | string | no | Name of a sound added in the app, to ring this alarm with (see Alarm sound below). 1 to 64 letters, digits, hyphens and underscores. Not used when `silent` is `true`. Cannot be combined with `notification_only`. |
| `notification_only` | boolean | no | `true` shows a notification right away instead of registering an alarm (see Notification only below). Default `false`. |

Send exactly one of `fire_at` and `fire_in`, or neither with `notification_only`.

**Retries.** A repeated request with the same `id` replaces the alarm with the schedule in the new request. With `fire_in` the delay is measured from the new request, so a retry of a timed-out request would move the alarm later. If the exact time matters, compute `fire_at` once and send that same value on every retry.

**Lead time.** The alarm time must be at least 30 seconds after the server receives the request, so the push can reach the phone before the alarm time (an AlarmKit alarm whose time has already passed cannot be registered). A `fire_at` closer than that is rejected with `400`; a `fire_in` below 30 is raised to 30, and the response shows the effective `fire_at`. In practice `fire_in: 0` rings about half a minute after the request.

```sh
curl -X POST https://api.signalarm.app/v1/alarms \
  -H "Authorization: Bearer <API_TOKEN>" \
  -H "Content-Type: application/json" \
  -d '{"fire_at":"2026-09-03T07:00:00Z","title":"Deploy finished"}'
```

### Response

`201 Created` for a new alarm, `200 OK` when the request replaced or repeated an alarm with the same `id`.

```json
{
  "id": "3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e",
  "status": "scheduled",
  "fire_at": "2026-09-03T07:00:00.000Z",
  "title": "Deploy finished",
  "silent": false,
  "sound": null,
  "suppressed_by_quiet_hours": false,
  "delivery": { "success_count": 1, "failure_count": 0 }
}
```

`fire_at` in the response is always UTC. `delivery` counts the devices the push was handed to; a `failure_count` above 0 means a device could not be reached. The alarm record stays scheduled on the server, but the push is not retried automatically: send the same request again (same `id`) to redeliver it. Keep `id` if you want to cancel the alarm later.

### Notification only

With `"notification_only": true` the iPhone shows `title` as a regular notification without sound, and no alarm is registered. Use it for things you want to know about but not be interrupted by.

```sh
curl -X POST https://api.signalarm.app/v1/alarms \
  -H "Authorization: Bearer <API_TOKEN>" \
  -H "Content-Type: application/json" \
  -d '{"notification_only":true,"title":"Claude usage is over 90%"}'
```

The response is `201 Created` with `"status": "notified"` and `"fire_at": null`; the other fields are the same as for an alarm, without `silent` and `sound`.

- It is sent as soon as the request is received, so the 30-second lead time does not apply. `fire_at`, `fire_in`, `silent` and `sound` are rejected with `400`, and `title` is required.
- Each accepted request counts once toward the monthly alarm limit, including a repeated one, because notifications are not recorded on the server. After the limit is reached it returns `403`.
- It goes to the same devices as alarms (see Limits below).
- Quiet hours do not hold it back, because it makes no sound. `suppressed_by_quiet_hours` is always `false`.
- It does not appear in the app's history and cannot be cancelled with `DELETE`. Sending the same `id` again replaces the notification on the iPhone instead of adding a second one. An alarm with the same `id` is not changed.
- Focus and the notification settings on the iPhone apply to it, unlike an alarm. It is sent at the default interruption level, which [does not break through system notification controls](https://developer.apple.com/documentation/usernotifications/unnotificationinterruptionlevel/active).

### <a id="alarm-sound"></a>Alarm sound

Alarms ring with the standard alarm sound unless you choose another one. Add your own audio files in the app (Settings → Alarm sound), up to 30 seconds each, and give each one a name. Then choose a sound in any of these places. The first one that names a sound on the iPhone is used:

1. `sound` in the request, for that alarm only
2. The sound picked for the API token (API tokens → the token → Alarm sound)
3. The default alarm sound (Settings → Alarm sound)

```sh
curl -X POST https://api.signalarm.app/v1/alarms \
  -H "Authorization: Bearer <API_TOKEN>" \
  -H "Content-Type: application/json" \
  -d '{"fire_in":60,"title":"Server is down","sound":"my_voice"}'
```

- The audio files are not sent to Signalarm; the server receives only the name in `sound`. It cannot tell whether the iPhone has a sound with that name, so an unknown name is still accepted, and the alarm rings with the next choice in the list above.
- Sounds, and the choices made in the app, belong to one iPhone. If alarms go to several iPhones, add the sound under the same name on each of them.
- The sound is chosen when the alarm is registered on the iPhone. Changing the choice in the app does not change alarms that are already registered.
- Names are case-sensitive. Sending the same `id` with a different `sound` replaces the alarm and counts once toward the monthly limit.
- The app has to be a version that has the Alarm sound screen in Settings. Earlier versions ignore `sound`.

### Volume and ringing duration

With `"silent": true` the alarm plays no sound. Its screen still appears at the requested time and the iPhone vibrates (AlarmKit has no setting that turns the vibration off). This was checked on an iPhone in December 2026 with an alarm registered through the API. The notification that tells you the alarm was registered or canceled makes no sound either.

```sh
curl -X POST https://api.signalarm.app/v1/alarms \
  -H "Authorization: Bearer <API_TOKEN>" \
  -H "Content-Type: application/json" \
  -d '{"fire_in":60,"title":"Tea is ready","silent":true}'
```

- The app has to be newer than the first App Store release (1.0). That release ignores `silent` and rings with the normal alarm sound.
- Quiet hours and the monthly limit apply as for any other alarm. Sending the same `id` with a different `silent` replaces the alarm and counts once.
- If you want neither the alarm screen nor the vibration, use `notification_only`.

There are no fields for the volume of an alarm or for how long it rings, because AlarmKit does not let an app set either one:

- **Volume.** An alarm rings at the iPhone's ringer volume; `silent` is the only other choice. An Apple engineer confirmed on the developer forums that AlarmKit has no API to change it ([Is there any way to control alarm volume independently when using AlarmKit?](https://developer.apple.com/forums/thread/813519)).
- **Duration.** The [alarm configuration](https://developer.apple.com/documentation/alarmkit/alarmmanager/alarmconfiguration) takes a schedule, a countdown, the presentation, button actions and a sound, but no ringing duration or automatic stop (checked in the iOS 27.1 SDK). A short sound file does not help: a 5-second sound repeated until the alarm was stopped (checked on an iPhone in December 2026).

### Quiet hours

Each API token can have quiet hours, set in the app (API tokens → the token → Quiet hours) as a start time, an end time and a time zone, for example 23:00–07:00 in Asia/Tokyo. When the alarm time (`fire_at`, or the time `fire_in` resolves to) falls inside that window in that time zone, the request is still accepted with the usual `201` / `200`, but the alarm is not sent to the iPhone and does not ring. The response has `"suppressed_by_quiet_hours": true`, and the app's history shows the alarm as skipped. The start time is inside the window and the end time is not; a window whose start is later than its end crosses midnight.

Quiet hours are checked against the alarm time, not the time you send the request. If you move an alarm that was already delivered into quiet hours (same `id`, new `fire_at`), the alarm is removed from the iPhone, and `delivery` reports that removal. Sending the same request again later sends the removal again, so a retry also fixes a removal that did not reach the iPhone. Alarms skipped for quiet hours do not ring, so they do not count toward the monthly alarm limit, and they are accepted even after the limit is reached. An alarm counts once it is set to ring, for example when you move it out of quiet hours or remove the quiet hours and send it again. Quiet hours apply only to the token they are set on; other tokens on the same account keep ringing at any time. Changing quiet hours in the app applies to requests sent after the change; alarms already on the iPhone stay as they are.

### Errors

| Status | `error.code` | When |
| --- | --- | --- |
| 400 | `invalid_argument` | Body is not JSON, both or neither of `fire_at` / `fire_in` are present (without `notification_only`), `notification_only` is combined with `fire_at` / `fire_in`, `silent` or `sound`, or sent without `title`, `silent` is not a boolean, `sound` is not 1 to 64 letters, digits, hyphens and underscores, `fire_at` is not ISO 8601, less than 30 seconds ahead or more than 365 days ahead, `fire_in` is negative or more than 365 days, `title` is empty or longer than 200 characters, `id` is not a UUID |
| 401 | `unauthenticated` | Missing, malformed or revoked token |
| 403 | `plan_limit_exceeded` | The monthly alarm limit has been reached (Free: 50 / Pro: 1000) |
| 409 | `no_device_registered` | The account has no iPhone registered (open the app once to register the device) |
| 413 | `payload_too_large` | The request body is too large |
| 429 | `rate_limited` | More than 60 requests per minute from one token |

## DELETE /v1/alarms/{id}

Cancels an alarm that has not fired yet. Use the `id` returned by `POST /v1/alarms` (or the `id` you supplied).

### Request

```sh
curl -X DELETE https://api.signalarm.app/v1/alarms/3b0e0c6e-9f1b-4c0a-9e7d-1f2a3b4c5d6e \
  -H "Authorization: Bearer <API_TOKEN>"
```

### Response

`200 OK` with the same body as `POST /v1/alarms`, with `"status": "canceled"`. Cancelling an alarm that was already cancelled returns the same response, so retries are safe.

The cancellation is sent to every iPhone registered to the account when you send the request, including iPhones that no longer receive alarms (see Limits below). Delivery is not guaranteed: check `delivery` in the response. If sending to a device fails, or if a device was unregistered after the alarm was scheduled, the alarm already on that device is not cancelled and still rings; cancel it from the alarm list in the app.

### Errors

| Status | `error.code` | When |
| --- | --- | --- |
| 400 | `invalid_argument` | `id` is not a UUID |
| 401 | `unauthenticated` | Missing, malformed or revoked token |
| 404 | `not_found` | No alarm with this `id` belongs to the account (alarms are kept for 30 days after they fire or are cancelled) |
| 429 | `rate_limited` | More than 60 requests per minute from one token |

## Error format

Every error response has the same JSON body. `message` is for humans and may change; branch on `code`.

```json
{
  "error": {
    "code": "invalid_argument",
    "message": "fire_at must be at least 30 seconds in the future"
  }
}
```

Unexpected server failures use `500` with `"code": "internal"`.

## Limits

| | Free | Pro |
| --- | --- | --- |
| Alarms per calendar month (UTC) | 50 | 1000 |
| API tokens | 1 | Multiple (one per system) |
| Devices that receive alarms | 1 (the most recently registered device) | All registered devices (up to 20) |
| Alarm history in the app | Last 3 alarms | 30 days |

The monthly count goes up by one each time a request registers or changes an alarm: a new `id`, a new `fire_at`, `title`, `silent` or `sound` for an existing `id`, and registering an `id` again after cancelling it each count once. Re-sending a request that resolves to the same alarm (from the same token, with the same `id`, `fire_at`, `title`, `silent` and `sound`, while the alarm is still scheduled and its time is still in or out of quiet hours as before) does not count, and neither does an alarm whose time falls in the token's quiet hours; both are still accepted after the limit is reached. Every accepted `notification_only` request counts once. A request with `fire_in` resolves its time from when it is received, so re-sending it later usually changes `fire_at` and counts again. Once the limit is reached, `POST /v1/alarms` returns `403` with `"code": "plan_limit_exceeded"`, and the first time this happens in a month the server tries to notify the iPhone. That notification is not retried on later rejections, so if it does not arrive, no other notification follows that month. The app shows this month's count in Settings.

On the Free plan, alarms go only to the iPhone most recently registered to the account (so a new iPhone takes over when you switch phones); iPhones registered before it stay on the account but do not receive alarms. Cancellations are still sent to them, so an alarm one of them received before the switch is cancelled there too (cancellations count in `delivery`). Registering an existing `id` again also sends them a cancellation, so the alarm's previous time does not ring there. When a Pro subscription ends, delivery goes back to the most recently registered iPhone. Requests are rate limited to 60 per minute per token on both plans. Alarm records (for history and cancellation) are kept for 30 days after the alarm fires or is cancelled.

## Delivery and timing

- The alarm is registered on the iPhone as soon as the push arrives, usually within a few seconds; the alarm time itself is at least 30 seconds after the request (see the lead time above). A `201` means the server accepted the request and queued the push, not that the phone has registered the alarm yet.
- Notifications must be allowed for Signalarm on the iPhone. While they are off, alarms from the API are not registered and do not ring, even though the request still succeeds and `delivery` counts the iPhone in `success_count` (observed on an iOS 27.1 simulator on 2026-12-22). The app registers alarms through a notification service extension, which iOS does not run when alerts are disabled for the app ([Apple's documentation](https://developer.apple.com/documentation/usernotifications/modifying-content-in-newly-delivered-notifications)).
- If the iPhone is offline, the push is delivered when it reconnects. An alarm whose `fire_at` has already passed by then is dropped.
- AlarmKit alarms ring through Silent mode and Focus and show on the lock screen. They require iOS 26 or later.
