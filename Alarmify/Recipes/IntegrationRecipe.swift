import Foundation

/// 連携先ごとのセットアップ用スニペット。docs/recipes/ と同じ内容をアプリ内で表示し、API トークンを埋め込んだ状態でコピーできるようにする。
/// 表示名・手順の文言は View 側で持ち、ここには技術的な内容 (コマンド・設定ファイル・URL) とその見出しを置く
enum IntegrationRecipe: String, CaseIterable, Identifiable {
    case shell
    case githubActions
    case homeAssistant
    case shortcuts
    case grafana
    case uptimeKuma

    /// コピー対象のスニペット 1 つ
    struct Snippet: Identifiable, Equatable {
        /// 見出し。コマンド名・ファイル名・設定項目名はどの言語でも同じで、説明の文は表示言語に翻訳済みの文を持つ
        var label: String
        var body: String

        var id: String { label }
    }

    /// API トークン未発行時にスニペットへ埋め込むプレースホルダ (docs/recipes/ と同じ表記)
    static let apiTokenPlaceholder = "<API_TOKEN>"
    /// スニペットのテンプレート内でトークンを差し込む位置
    private static let apiTokenMarker = "{{API_TOKEN}}"
    private static let documentationBaseURL = "https://signalarm.app/recipes/"

    var id: String { rawValue }

    /// docs/recipes/ の対応ページ
    var documentationURL: URL {
        let slug: String
        switch self {
        case .shell: slug = "cron"
        case .githubActions: slug = "github-actions"
        case .homeAssistant: slug = "home-assistant"
        case .shortcuts: slug = "shortcuts"
        case .grafana: slug = "grafana"
        case .uptimeKuma: slug = "uptime-kuma"
        }
        return URL(string: Self.documentationBaseURL + slug)!
    }

    /// アラーム登録 API のエンドポイント。アプリが接続しているバックエンドの外部サービス向け API 配下 (production は docs/ と同じ api.signalarm.app)
    static func endpoint(for backend: AlarmifyBackend) -> String {
        backend.alarmsAPIBaseURL.absoluteString + "/v1/alarms"
    }

    /// トークンとエンドポイントを埋め込んだスニペット。apiToken が nil (未発行) ならプレースホルダを埋め込む
    func snippets(apiToken: String?, backend: AlarmifyBackend) -> [Snippet] {
        let token = apiToken ?? Self.apiTokenPlaceholder
        return templates(endpoint: Self.endpoint(for: backend)).map {
            Snippet(label: $0.label, body: $0.body.replacingOccurrences(of: Self.apiTokenMarker, with: token))
        }
    }

    private func templates(endpoint: String) -> [Snippet] {
        switch self {
        case .shell:
            // 平文はスクリプトに書かせず、環境変数の設定にだけ埋める (保存してコミットしたスクリプトから漏れないように)
            return [
                Snippet(label: "Environment (shell profile or CI secret)", body: """
                export SIGNALARM_TOKEN="\(Self.apiTokenMarker)"
                """),
                Snippet(label: "curl", body: """
                curl -sS --fail-with-body -X POST \(endpoint) \\
                  -H "Authorization: Bearer $SIGNALARM_TOKEN" \\
                  -H "Content-Type: application/json" \\
                  -d '{"fire_in":300,"title":"Backup finished"}'
                """),
                Snippet(label: "Ring only when a command fails", body: """
                if ./deploy.sh; then status=0; else status=$?; fi
                if [ "$status" -ne 0 ]; then
                  curl -sS --fail-with-body -X POST \(endpoint) \\
                    -H "Authorization: Bearer $SIGNALARM_TOKEN" \\
                    -H "Content-Type: application/json" \\
                    -d '{"fire_in":0,"title":"Deploy failed"}' || echo "alarm request failed" >&2
                fi
                exit "$status"
                """),
            ]
        case .githubActions:
            return [
                Snippet(label: "gh secret set", body: """
                gh secret set SIGNALARM_TOKEN
                """),
                // ja: API トークン (入力を求められたら貼り付け)
                Snippet(label: String(localized: "API token (paste at the prompt)"), body: Self.apiTokenMarker),
                Snippet(label: ".github/workflows/deploy.yml", body: """
                      - name: Ring my iPhone
                        if: always()
                        env:
                          SIGNALARM_TOKEN: ${{ secrets.SIGNALARM_TOKEN }}
                          WORKFLOW: ${{ github.workflow }}
                          STATUS: ${{ job.status }}
                        run: |
                          curl -sS --fail-with-body -X POST \(endpoint) \\
                            -H "Authorization: Bearer $SIGNALARM_TOKEN" \\
                            -H "Content-Type: application/json" \\
                            -d "$(jq -cn --arg title "$WORKFLOW: $STATUS" '{fire_in: 0, title: $title}')"
                """),
            ]
        case .homeAssistant:
            return [
                Snippet(label: "secrets.yaml", body: """
                signalarm_authorization: "Bearer \(Self.apiTokenMarker)"
                """),
                Snippet(label: "configuration.yaml", body: """
                rest_command:
                  signalarm_alarm:
                    url: "\(endpoint)"
                    method: post
                    headers:
                      authorization: !secret signalarm_authorization
                    content_type: "application/json"
                    payload: '{"fire_in": {{ fire_in | default(0) }}, "title": {{ title | default("Home Assistant") | to_json }}}'
                """),
                Snippet(label: "automations.yaml", body: """
                    - action: rest_command.signalarm_alarm
                      data:
                        fire_in: 0
                        title: "Front door opened"
                """),
            ]
        case .shortcuts:
            return [
                Snippet(label: "URL", body: endpoint),
                Snippet(label: "Header: Authorization", body: "Bearer \(Self.apiTokenMarker)"),
                Snippet(label: "Header: Content-Type", body: "application/json"),
                Snippet(label: "Request Body (JSON)", body: """
                {"fire_in": 300, "title": "Leave now"}
                """),
            ]
        case .grafana:
            return [
                Snippet(label: "URL", body: endpoint),
                Snippet(label: "Authentication Header Credentials", body: Self.apiTokenMarker),
                Snippet(label: "Custom Payload", body: """
                {{ coll.Dict "fire_in" 0 "title" (printf "%s: %s" (.Status | toUpper) .CommonLabels.alertname) | data.ToJSON }}
                """),
            ]
        case .uptimeKuma:
            return [
                Snippet(label: "Post URL", body: endpoint),
                Snippet(label: "Custom Body", body: """
                {% case heartbeatJSON['status'] %}{% when 0 %}{% assign state = "down" %}{% when 1 %}{% assign state = "up" %}{% when 2 %}{% assign state = "pending" %}{% else %}{% assign state = "in maintenance" %}{% endcase %}
                {
                  "fire_in": 0,
                  "title": {{ monitorJSON['name'] | append: " is " | append: state | json }}
                }
                """),
                Snippet(label: "Additional Headers", body: """
                {
                  "Authorization": "Bearer \(Self.apiTokenMarker)",
                  "Content-Type": "application/json"
                }
                """),
            ]
        }
    }
}
