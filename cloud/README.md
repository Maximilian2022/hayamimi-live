# hayamimi-cloud (早耳 クラウド版)

知人・少人数向けに、Windows 環境構築やアップデート作業なしで、ブラウザ（Web マイク）と OBS（ブラウザソース）だけでリアルタイム音声認識字幕・多言語翻訳字幕を利用できるマルチテナント版です。

- **利用者向け操作マニュアル**: [MANUAL.md](MANUAL.md)
- **OBS ミュート連動 Chrome 拡張機能**: [../extension/README.md](../extension/README.md)
- **開発者向けストリーミング / 翻訳 API 仕様**: [../docs/api_stream.md](../docs/api_stream.md)

---

## 主な構成・特徴

1. **Discord OAuth2 認証（ホワイトリスト制）**:
   - `identify` スコープのみ使用（Bot 作成・Discord サーバー導入不要）。
   - `ALLOWED_DISCORD_IDS` に登録したユーザー ID のみ許可（未設定時は fail-closed で全員拒否）。
2. **省メモリ・モデル共有型 CPU 推論（Python 3.14）**:
   - 音声認識: `Haas-ja-v1.0-dialogue` / `ReazonSpeech`（全ユーザーで 1 インスタンス共有）
   - VAD: `Silero VAD v5`（`silero_vad.onnx`, 起動時自動検証・更新）
   - 句読点: `Mojicast Punctuator`
   - 翻訳: 英語 `FuguMT` / 多言語 `SMaLL-100 INT8`（CTranslate2、中国語系共有キャッシュ対応）
   - 途中字幕最適化: P-2 ハイブリッド方式（参照窓 5s、4s 以降は更新間隔 1.0s）
3. **ユーザーデータ完全分離 & 暗号化保存**:
   - 永続トークン付き OBS URL（`/overlay?token=obs_sec_...`）、字幕スタイル、置換辞書、設定をユーザーごとに分離保存。
   - Gemini API キーは `SESSION_SECRET_KEY` 由来の Fernet（AES-128-CBC + HMAC-SHA256）で暗号化して保存。
4. **Docker Hub 事前ビルドイメージ対応**:
   - サーバー上で重いビルドをせず、`madpiero/hayamimi-cloud:latest` を pull するだけで導入・更新可能。

---

## デプロイ手順（Docker Hub 事前ビルドイメージ利用・推奨）

### 1. リポジトリ取得（compose / 設定ファイルの配置）
```bash
git clone https://github.com/Maximilian2022/hayamimi-live.git ~/hayamimi
cd ~/hayamimi/cloud
```

### 2. 環境変数ファイル (`cloud/.env`) の作成
```bash
cp .env.example .env
# ランダムな SESSION_SECRET_KEY を生成する例:
openssl rand -hex 32
```

必須・主な環境変数：

| 変数名 | 必須 | 説明 |
| :--- | :---: | :--- |
| `HAYAMIMI_BASE_URL` | ✅ | 外部公開 URL（例: `https://hayamimi.example.com`） |
| `DISCORD_CLIENT_ID` | ✅ | Discord Developer Portal の Client ID |
| `DISCORD_CLIENT_SECRET` | ✅ | Discord Developer Portal の Client Secret |
| `DISCORD_REDIRECT_URI` | 任意 | 未指定時は `<HAYAMIMI_BASE_URL>/auth/callback` |
| `ALLOWED_DISCORD_IDS` | ✅ | 許可する Discord ユーザー ID（カンマ区切り・未設定時は全員拒否） |
| `ADMIN_DISCORD_ID` | 任意 | 管理者 Discord ユーザー ID |
| `SESSION_SECRET_KEY` | ✅ | セッション署名 & Gemini キー暗号化鍵（未設定時は再起動ごとに一時鍵生成） |
| `CLOUDFLARE_TUNNEL_TOKEN` | 任意 | `docker-compose.yml` の `tunnel` サービスを使う場合に設定 |

> [!CAUTION]
> `cloud/.env` は絶対に Git にコミットしないでください（`.gitignore` 対象）。また、`SESSION_SECRET_KEY` を変更すると既存ログインセッションが無効化され、暗号化保存済みの Gemini API キーは再登録が必要になります。

### 3. コンテナの取得 & 起動
```bash
docker compose pull
docker compose up -d
docker compose logs -f hayamimi-cloud
```

- 初回起動時に `cloud/entrypoint.sh` が必要なモデル（`ReazonSpeech`, `Silero VAD v5`, `Haas-ja-v1.0-dialogue`, `FuguMT`, `SMaLL-100 INT8`）を `/app/models` ボリュームへ自動ダウンロードします。
- 2 回目以降の更新は次の 2 コマンドのみで完了します（`hayamimi_data` / `hayamimi_models` の内容は保持されます）。
  ```bash
  docker compose pull
  docker compose up -d
  ```
- すでに `watchtower` 等の自動更新コンテナを運用している環境では、`madpiero/hayamimi-cloud:latest` の更新を検知して自動差し替えも可能です。

### 4. ローカルでビルドする場合（開発・カスタマイズ時）
Docker Hub を使わずに手元ソースからビルドする場合は以下を実行します。
```bash
docker compose build hayamimi-cloud
docker compose up -d --no-deps hayamimi-cloud
```

---

## Cloudflare Tunnel の設定

Cloudflare Zero Trust ダッシュボード（Networks → Tunnels）で、トンネルの Public Hostname に以下を追加します：

- **Type**: `HTTP`
- **URL**: `http://hayamimi-cloud:8833`（または同一ホスト上の `localhost:8833`）
- WebSocket（`/ws/mic`, `/ws/stream`）は Cloudflare 既定で透過されます。

---

## メモリ目安・運用メモ

- `cloud/docker-compose.yml` の既定 `mem_limit` は `3500m` です。`Haas-ja-v1.0-dialogue` + `ReazonSpeech` + `FuguMT` + `SMaLL-100 INT8` を同時に多言語利用する場合や複数人同時利用時は、ホストに余裕があれば `mem_limit: 5000m`〜`6000m` への引き上げを推奨します。
- コンテナヘルスチェックは `GET /login`（`start_period: 90s`）で確認します。
- ユーザーデータ（OBS トークン・置換辞書・スタイル・設定・暗号化済み API キー）は `/app/data` に保存されます。定期バックアップを推奨します。

---

## GitHub Actions による Docker Hub 自動ビルド

`.github/workflows/docker-publish.yml` は `main` への push、`v*.*.*` タグ、および手動実行（`workflow_dispatch`）で以下の 2 イメージを並列ビルド＆プッシュします：

- Standalone 版（WSL Container 含む）: `madpiero/hayamimi`（`Dockerfile`）
- Cloud 版: `madpiero/hayamimi-cloud`（`cloud/Dockerfile`）

有効化するには、GitHub リポジトリの **Settings → Secrets and variables → Actions** に以下 2 つの Secret を登録してください：

- `DOCKERHUB_USERNAME`: Docker Hub ユーザー名（例: `madpiero`）
- `DOCKERHUB_TOKEN`: Docker Hub Access Token（Read & Write 権限）

※ Secret 未登録時は push をスキップし、ビルド検証のみ実行されます。
