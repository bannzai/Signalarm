# Integration recipes

Copy-and-paste setups for the systems people most often want to be woken up by. Every recipe ends in the same call, `POST /v1/alarms` with your API token, so any system that can send that request with an `Authorization` header and a JSON body works the same way. A webhook whose headers or body you can't change can't call the API directly; put a relay in between, as the Google Cloud Monitoring recipe does (Grafana needs one only on versions without Custom Payload). The request and response are documented in the [API reference](../api).

Replace `<API_TOKEN>` with the token issued in the Signalarm app. The in-app "Integration recipes" screen shows these snippets with your token already filled in.

To ring with your own sound, add the audio file in the app (Settings → Alarm sound) and add its name to the JSON body of any recipe, for example `"sound": "my_voice"`. See [Alarm sound](../api#alarm-sound).

- [cron / shell](./cron): a one-line `curl` for scripts, crontab and CI jobs
- [GitHub Actions](./github-actions): a workflow step that rings when a job finishes or fails
- [Home Assistant](./home-assistant): a `rest_command` you can call from any automation
- [Apple Shortcuts](./shortcuts): the "Get Contents of URL" action, for Shortcuts automations
- [Grafana](./grafana): a webhook contact point that rings when an alert fires
- [Uptime Kuma](./uptime-kuma): a webhook notification that rings when a monitor goes down
- [Google Cloud Monitoring](./google-cloud-monitoring-ja) (in Japanese): rings when an incident opens, relayed through Home Assistant because the notification format has to be converted
- [Datadog](./datadog-ja) (in Japanese): a Webhooks integration with a custom payload that calls the API directly when a monitor alerts
