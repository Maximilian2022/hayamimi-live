"""
cloud/config.py
hayamimi-cloud 設定モジュール
環境変数または .env からクラウド版の設定をロードします。
"""

import logging
import os
import secrets
from typing import Set

logger = logging.getLogger("hayamimi.cloud.config")

# .env ファイルがあれば読み込む (任意)
_env_path = os.path.join(os.path.dirname(__file__), ".env")
if os.path.isfile(_env_path):
    try:
        with open(_env_path, "r", encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if line and not line.startswith("#") and "=" in line:
                    k, v = line.split("=", 1)
                    k, v = k.strip(), v.strip().strip("'\"")
                    if k not in os.environ:
                        os.environ[k] = v
    except Exception:
        pass

# サービス基盤設定
BASE_URL: str = (os.getenv("HAYAMIMI_BASE_URL") or os.getenv("BASE_URL") or "http://localhost:8833").rstrip("/")
PORT: int = int(os.getenv("HAYAMIMI_PORT") or os.getenv("PORT") or "8833")
HOST: str = os.getenv("HAYAMIMI_HOST") or os.getenv("HOST") or "0.0.0.0"

# Discord OAuth2 設定 (機密情報・ID は必ず .env または環境変数から注入)
DISCORD_CLIENT_ID: str = os.getenv("DISCORD_CLIENT_ID", "").strip()
DISCORD_CLIENT_SECRET: str = os.getenv("DISCORD_CLIENT_SECRET", "").strip()
DISCORD_REDIRECT_URI: str = os.getenv("DISCORD_REDIRECT_URI", f"{BASE_URL}/auth/callback").strip()

# セッション署名 & 暗号化鍵 (未設定時は起動ごとにランダム鍵を生成)
_env_session_secret = os.getenv("SESSION_SECRET_KEY", "").strip()
if _env_session_secret:
    SESSION_SECRET_KEY: str = _env_session_secret
else:
    SESSION_SECRET_KEY: str = secrets.token_urlsafe(32)
    logger.warning(
        "SESSION_SECRET_KEY が未設定のため一時的なランダム鍵を生成しました。"
        "コンテナ再起動でセッションが無効化され、暗号化済み Gemini API キーも復号できなくなるため、"
        ".env または環境変数に SESSION_SECRET_KEY を必ず設定してください。"
    )
SESSION_COOKIE_NAME: str = "hayamimi_cloud_session"

# 許可する Discord ユーザー ID (ホワイトリスト / 未設定時は fail-closed で全員拒否)
_env_allowed = os.getenv("ALLOWED_DISCORD_IDS", "")
ALLOWED_DISCORD_IDS: Set[str] = {uid.strip() for uid in _env_allowed.split(",") if uid.strip()}

# 管理者 Discord ID (任意)
ADMIN_DISCORD_ID: str = os.getenv("ADMIN_DISCORD_ID", "").strip()

# ディレクトリパス
BASE_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(BASE_DIR)
DATA_DIR: str = os.getenv("HAYAMIMI_DATA_DIR", os.path.join(PROJECT_ROOT, "data"))
MODELS_DIR: str = os.getenv("HAYAMIMI_MODELS_DIR", os.path.join(PROJECT_ROOT, "models"))

# レガシーパスからの自動マイグレーション (/app/cloud/data -> /app/data)
_legacy_data = os.path.join(BASE_DIR, "data")
if os.path.isdir(_legacy_data) and _legacy_data != DATA_DIR:
    import shutil
    try:
        os.makedirs(DATA_DIR, exist_ok=True)
        for item in os.listdir(_legacy_data):
            s = os.path.join(_legacy_data, item)
            d = os.path.join(DATA_DIR, item)
            if not os.path.exists(d):
                if os.path.isdir(s):
                    shutil.copytree(s, d)
                else:
                    shutil.copy2(s, d)
    except Exception as _e:
        pass


