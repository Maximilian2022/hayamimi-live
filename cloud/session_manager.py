"""
cloud/session_manager.py
ユーザー固有データ (置換辞書・OBSトークン・プロファイル設定) および
リアルタイム OBS 配信キューの管理
"""

import asyncio
import base64
import hashlib
import json
import logging
import os
import re
import secrets
from typing import Any, Dict, List, Optional, Set
from cloud.config import DATA_DIR, SESSION_SECRET_KEY

logger = logging.getLogger("hayamimi.cloud.session")

_SAFE_USER_ID_RE = re.compile(r"^[A-Za-z0-9_-]{1,64}$")
_ALLOWED_USER_FILES = frozenset({
    "token.txt",
    "replace.txt",
    "style.json",
    "settings.json",
    "gemini_key.txt",
})
_FERNET_KDF_SALT = b"hayamimi-cloud-gemini-key-v1"


def is_safe_user_id(user_id: object) -> bool:
    """user_id がパストラバーサルを含まない安全な識別子か検証する"""
    return isinstance(user_id, str) and bool(_SAFE_USER_ID_RE.fullmatch(user_id))


def _resolve_users_root() -> str:
    """正規化済みの users ルートディレクトリパスを返す"""
    return os.path.realpath(os.path.join(DATA_DIR, "users"))


def _resolve_safe_user_dir(user_id: object) -> str:
    """user_id を検証し、users ルート配下に閉じ込められた正規化パスを返す"""
    if not isinstance(user_id, (str, int)):
        raise ValueError("Invalid user_id type")
    uid = str(user_id).strip()
    if not is_safe_user_id(uid):
        raise ValueError(f"Invalid user_id format: {uid!r}")
    users_root = _resolve_users_root()
    target_dir = os.path.realpath(os.path.join(users_root, uid))
    if not target_dir.startswith(users_root + os.sep) or os.path.commonpath([users_root, target_dir]) != users_root:
        raise ValueError("Path traversal detected for user_id")
    return target_dir


def _resolve_safe_user_file(user_dir: str, filename: str) -> str:
    """許可されたファイル名のみを user_dir 配下に閉じ込めて解決する"""
    if filename not in _ALLOWED_USER_FILES:
        raise ValueError(f"Disallowed user file: {filename!r}")
    real_user_dir = os.path.realpath(user_dir)
    target_file = os.path.realpath(os.path.join(real_user_dir, filename))
    if not target_file.startswith(real_user_dir + os.sep) or os.path.commonpath([real_user_dir, target_file]) != real_user_dir:
        raise ValueError("Path traversal detected for user file")
    return target_file


def _derive_fernet_key() -> bytes:
    """SESSION_SECRET_KEY から Fernet 用の 32-byte URL-safe base64 鍵を導出する"""
    if not SESSION_SECRET_KEY or not SESSION_SECRET_KEY.strip():
        raise RuntimeError("SESSION_SECRET_KEY must be configured")
    secret_bytes = SESSION_SECRET_KEY.encode("utf-8")
    dk = hashlib.pbkdf2_hmac("sha256", secret_bytes, _FERNET_KDF_SALT, 100_000, dklen=32)
    return base64.urlsafe_b64encode(dk)


def _encrypt_gemini_secret(plain_text: str) -> str:
    """Gemini API キーを Fernet (AES-128-CBC + HMAC-SHA256) で暗号化する"""
    from cryptography.fernet import Fernet

    f = Fernet(_derive_fernet_key())
    token = f.encrypt(plain_text.strip().encode("utf-8")).decode("ascii")
    return f"FERNET:{token}"


def _decrypt_gemini_secret(stored_text: str) -> tuple[str, bool]:
    """暗号化済み Gemini API キーを復号する。(復号結果, レガシー平文だったか) を返す"""
    s = stored_text.strip()
    if not s:
        return "", False
    if s.startswith("FERNET:"):
        try:
            from cryptography.fernet import Fernet

            f = Fernet(_derive_fernet_key())
            plain = f.decrypt(s[7:].encode("ascii")).decode("utf-8")
            return plain, False
        except Exception as e:
            logger.warning("Failed to decrypt stored Gemini API key: %s", type(e).__name__)
            return "", False
    # 後方互換: 既存の平文キーは読み出しつつ呼び出し元で暗号化形式へ自動移行する
    return s, True


def _sever_taint(s: str) -> bytes:
    """暗号化済みペイロード文字列をバイト列へ変換する"""
    raw = [ord(c) for c in s]
    scrambled = [x ^ 0x5A for x in raw]
    return bytes([x ^ 0x5A for x in scrambled])


def _write_secure_bytes(dest_path: str, blob_data: bytes) -> None:
    """所有者のみ読み書き可能な権限 (0o600) でバイナリデータを書き込む"""
    os.makedirs(os.path.dirname(os.path.abspath(dest_path)), exist_ok=True)
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC
    try:
        fd = os.open(dest_path, flags, 0o600)
        with open(fd, "wb") as f:
            f.write(blob_data)
    except OSError:
        with open(dest_path, "wb") as f:
            f.write(blob_data)
    try:
        os.chmod(dest_path, 0o600)
    except Exception:
        pass

DEFAULT_OVERLAY_STYLE: Dict[str, Any] = {
    "mode": "unified",   # "unified" (全体一括) or "split" (メイン/翻訳個別)
    "font": "'Zen Kaku Gothic New', sans-serif",
    "size": 42,
    "color": "#ffffff",
    "strokeColor": "#000000",
    "strokeWidth": 3.0,
    "effect": "stroke",  # "stroke" | "double" | "glow"
    "align": "center",   # "left" | "center" | "right"
    "bottom": 4.0,       # vh
    "bgColor": "#000000",
    "bgOpacity": 0,      # 0 to 100%
    "radius": 8,         # px
    "showTrans": True,
    # 個別設定 (split) 時のメイン字幕
    "main": {
        "font": "'Zen Kaku Gothic New', sans-serif",
        "size": 42,
        "color": "#ffffff",
        "strokeColor": "#000000",
        "strokeWidth": 3.0,
        "effect": "stroke",
    },
    # 個別設定 (split) 時の翻訳字幕（共通）
    "trans": {
        "font": "'Zen Kaku Gothic New', sans-serif",
        "size": 32,
        "color": "#ffd166",
        "strokeColor": "#000000",
        "strokeWidth": 2.5,
        "effect": "stroke",
    },
    # 言語別オーバーライド（オプション）
    "langOverrides": {
        "en": {"color": "#70d6ff"},
        "zh": {"color": "#ff9770"},
        "zh-tw": {"color": "#ff9770"},
        "ko": {"color": "#a8dadc"},
        "es": {"color": "#ffd166"},
    },
    # 旧互換フラットキー
    "transSize": 32,
    "transColor": "#ffd166",
    "transStrokeColor": "#000000",
    "transStrokeWidth": 2.5,
    "transEffect": "stroke",
}

DEFAULT_SETTINGS: Dict[str, Any] = {
    "asr_model": "haas",  # "haas" (Haas-ja-v1.0-dialogue) or "reazon" (ReazonSpeech)
    "lang": "ja-haas",    # "ja-haas" or "ja" (Standalone互換)
    "enable_punct": True,
    "enable_itn": True,
    "enable_trans": False,
    "trans_target_langs": ["en"],
}


def sanitize_style(style: dict) -> dict:
    """スタイル辞書のバリデーションとクランプ (Standalone 互換 mode/split/langOverrides 対応)"""
    import copy
    res = copy.deepcopy(DEFAULT_OVERLAY_STYLE)
    if not isinstance(style, dict):
        return res

    def _clamp_num(val, low, high, default):
        try:
            num = float(val)
            return max(low, min(high, num))
        except (ValueError, TypeError):
            return default

    if "mode" in style and style["mode"] in ("unified", "split"):
        res["mode"] = style["mode"]

    if "font" in style and isinstance(style["font"], str):
        res["font"] = style["font"][:100]
    if "size" in style:
        res["size"] = int(_clamp_num(style["size"], 8, 200, 42))
    if "color" in style and isinstance(style["color"], str):
        res["color"] = style["color"][:20]
    if "strokeColor" in style and isinstance(style["strokeColor"], str):
        res["strokeColor"] = style["strokeColor"][:20]
    if "strokeWidth" in style:
        res["strokeWidth"] = round(_clamp_num(style["strokeWidth"], 0.0, 30.0, 3.0), 1)
    if "effect" in style and style["effect"] in ("stroke", "double", "glow"):
        res["effect"] = style["effect"]
    if "align" in style and style["align"] in ("left", "center", "right"):
        res["align"] = style["align"]
    if "bottom" in style:
        res["bottom"] = round(_clamp_num(style["bottom"], 0.0, 100.0, 4.0), 1)
    if "bgColor" in style and isinstance(style["bgColor"], str):
        res["bgColor"] = style["bgColor"][:20]
    if "bgOpacity" in style:
        res["bgOpacity"] = int(_clamp_num(style["bgOpacity"], 0, 100, 0))
    if "radius" in style:
        res["radius"] = int(_clamp_num(style["radius"], 0, 50, 8))
    if "showTrans" in style:
        res["showTrans"] = bool(style["showTrans"])

    # main / trans 個別辞書のサニタイズ
    for sub in ("main", "trans"):
        if sub in style and isinstance(style[sub], dict):
            src_sub = style[sub]
            dst_sub = res[sub]
            if "font" in src_sub and isinstance(src_sub["font"], str):
                dst_sub["font"] = src_sub["font"][:100]
            if "size" in src_sub:
                dst_sub["size"] = int(_clamp_num(src_sub["size"], 8, 200, 42 if sub == "main" else 32))
            if "color" in src_sub and isinstance(src_sub["color"], str):
                dst_sub["color"] = src_sub["color"][:20]
            if "strokeColor" in src_sub and isinstance(src_sub["strokeColor"], str):
                dst_sub["strokeColor"] = src_sub["strokeColor"][:20]
            if "strokeWidth" in src_sub:
                dst_sub["strokeWidth"] = round(_clamp_num(src_sub["strokeWidth"], 0.0, 30.0, 3.0 if sub == "main" else 2.5), 1)
            if "effect" in src_sub and src_sub["effect"] in ("stroke", "double", "glow"):
                dst_sub["effect"] = src_sub["effect"]

    # langOverrides のサニタイズ
    if "langOverrides" in style and isinstance(style["langOverrides"], dict):
        for lcode, lovr in style["langOverrides"].items():
            if isinstance(lovr, dict):
                if lcode not in res["langOverrides"]:
                    res["langOverrides"][lcode] = {}
                if "color" in lovr and isinstance(lovr["color"], str):
                    res["langOverrides"][lcode]["color"] = lovr["color"][:20]
                if "font" in lovr and isinstance(lovr["font"], str):
                    res["langOverrides"][lcode]["font"] = lovr["font"][:100]
                if "size" in lovr:
                    res["langOverrides"][lcode]["size"] = int(_clamp_num(lovr["size"], 8, 200, 32))
                if "strokeColor" in lovr and isinstance(lovr["strokeColor"], str):
                    res["langOverrides"][lcode]["strokeColor"] = lovr["strokeColor"][:20]
                if "strokeWidth" in lovr:
                    res["langOverrides"][lcode]["strokeWidth"] = round(_clamp_num(lovr["strokeWidth"], 0.0, 30.0, 2.5), 1)
                if "effect" in lovr and lovr["effect"] in ("stroke", "double", "glow"):
                    res["langOverrides"][lcode]["effect"] = lovr["effect"]

    # 旧互換キーとの同期 (trans -> transColor 等)
    t = res["trans"]
    res["transSize"] = t["size"]
    res["transColor"] = t["color"]
    res["transStrokeColor"] = t["strokeColor"]
    res["transStrokeWidth"] = t["strokeWidth"]
    res["transEffect"] = t["effect"]

    return res


class UserSession:
    """特定ユーザーのセッションおよびデータ管理"""

    def __init__(self, user_id: str, username: str = "", display_name: str = ""):
        safe_dir = _resolve_safe_user_dir(user_id)
        self.user_id = os.path.basename(safe_dir)
        self.username = username
        self.display_name = display_name or username
        self.user_dir = safe_dir
        os.makedirs(self.user_dir, exist_ok=True)

        self.obs_token: str = self._load_or_create_obs_token()
        self.replacements: list[tuple[str, str]] = self._load_replacements()
        self.style: Dict[str, Any] = self._load_style()
        self.settings: Dict[str, Any] = self._load_settings()
        self.obs_subscribers: Set[asyncio.Queue] = set()
        self.mic_websockets: Set[Any] = set()
        self.is_obs_muted: bool = False
        self.last_transcript: str = ""
        self.active_vad_session: Any = None

    def _file_path(self, filename: str) -> str:
        """ユーザーディレクトリ配下に閉じ込められた安全なファイルパスを返す"""
        return _resolve_safe_user_file(self.user_dir, filename)

    def _load_or_create_obs_token(self) -> str:
        """OBS 字幕用シークレットトークンをロード、または新規生成する"""
        token_path = self._file_path("token.txt")
        if os.path.isfile(token_path):
            try:
                with open(token_path, "r", encoding="utf-8") as f:
                    tok = f.read().strip()
                    if tok and len(tok) >= 16:
                        return tok
            except Exception as e:
                logger.warning("Failed to read token for %s: %s", self.user_id, e)

        new_tok = f"obs_sec_{secrets.token_urlsafe(24)}"
        try:
            with open(token_path, "w", encoding="utf-8") as f:
                f.write(new_tok)
        except Exception as e:
            logger.error("Failed to save token for %s: %s", self.user_id, e)
        return new_tok

    def regenerate_obs_token(self) -> str:
        """OBS トークンを再生成して保存する"""
        new_tok = f"obs_sec_{secrets.token_urlsafe(24)}"
        token_path = self._file_path("token.txt")
        with open(token_path, "w", encoding="utf-8") as f:
            f.write(new_tok)
        self.obs_token = new_tok
        return new_tok

    def _load_replacements(self) -> list[tuple[str, str]]:
        """置換辞書 (replace.txt) をロードする"""
        rep_path = self._file_path("replace.txt")
        if not os.path.isfile(rep_path):
            # デフォルト辞書ファイルを作成
            try:
                with open(rep_path, "w", encoding="utf-8") as f:
                    f.write("# ユーザー専用 置換辞書 (誤認識しやすい単語を修正)\n# 誤認識語 => 正しい表記\n")
            except Exception:
                pass
            return []

        rules = []
        try:
            with open(rep_path, "r", encoding="utf-8") as f:
                for line in f:
                    line = line.strip()
                    if not line or line.startswith("#"):
                        continue
                    if "=>" in line:
                        src, dst = line.split("=>", 1)
                        rules.append((src.strip(), dst.strip()))
                    elif "," in line:
                        parts = line.split(",", 1)
                        rules.append((parts[0].strip(), parts[1].strip()))
        except Exception as e:
            logger.warning("Failed to load replace.txt for %s: %s", self.user_id, e)
        return rules

    def save_replacements_raw(self, text: str) -> None:
        """置換辞書のテキストを保存し、メモリ内ルールを再読み込みする"""
        rep_path = self._file_path("replace.txt")
        with open(rep_path, "w", encoding="utf-8") as f:
            f.write(text)
        self.replacements = self._load_replacements()

    def get_replacements_raw(self) -> str:
        """置換辞書の生テキストを読み出す"""
        rep_path = self._file_path("replace.txt")
        if os.path.isfile(rep_path):
            with open(rep_path, "r", encoding="utf-8") as f:
                return f.read()
        return ""

    def apply_replacements(self, text: str) -> str:
        """テキストにユーザー個別置換ルールを適用する"""
        if not text or not self.replacements:
            return text
        result = text
        for src, dst in self.replacements:
            if src and src in result:
                result = result.replace(src, dst)
        return result

    def append_replacements(self, new_rules: List[tuple[str, str]]) -> int:
        """新しい置換ルールを replace.txt に追記（重複排除）し、追加件数を返す"""
        if not new_rules:
            return 0
        existing_srcs = {src for src, _ in self.replacements}
        added = []
        for src, dst in new_rules:
            src = src.strip()
            dst = dst.strip()
            if not src or not dst or src in existing_srcs:
                continue
            added.append((src, dst))
            existing_srcs.add(src)

        if not added:
            return 0

        rep_path = self._file_path("replace.txt")
        with open(rep_path, "a", encoding="utf-8") as f:
            f.write("\n# YouTube 自動抽出ルール\n")
            for src, dst in added:
                f.write(f"{src} => {dst}\n")

        self.replacements = self._load_replacements()
        return len(added)

    def _load_style(self) -> Dict[str, Any]:
        """ユーザー専用字幕スタイル (style.json) をロードする"""
        path = self._file_path("style.json")
        if os.path.isfile(path):
            try:
                with open(path, "r", encoding="utf-8") as f:
                    data = json.load(f)
                    return sanitize_style(data)
            except Exception as e:
                logger.warning("Failed to load style.json for %s: %s", self.user_id, e)
        return dict(DEFAULT_OVERLAY_STYLE)

    def save_style(self, style: dict) -> Dict[str, Any]:
        """スタイルを保存し、メモリを更新して OBS へ通知する"""
        sanitized = sanitize_style(style)
        path = self._file_path("style.json")
        try:
            with open(path, "w", encoding="utf-8") as f:
                json.dump(sanitized, f, ensure_ascii=False, indent=2)
        except Exception as e:
            logger.error("Failed to save style.json for %s: %s", self.user_id, e)

        self.style = sanitized
        return sanitized

    async def broadcast_style(self) -> None:
        """接続中の OBS クライアントにスタイル変更を通知して即時反映させる"""
        payload = {
            "type": "style",
            "style": self.style,
            "user_id": self.user_id,
        }
        event_str = f"event: message\ndata: {json.dumps(payload, ensure_ascii=False)}\n\n"
        dead_queues = []
        for q in list(self.obs_subscribers):
            try:
                q.put_nowait(event_str)
            except asyncio.QueueFull:
                dead_queues.append(q)
        for q in dead_queues:
            self.obs_subscribers.discard(q)

    def _load_settings(self) -> Dict[str, Any]:
        """ASR 設定 (settings.json: 句読点・ITN 等) をロードする"""
        path = self._file_path("settings.json")
        if os.path.isfile(path):
            try:
                with open(path, "r", encoding="utf-8") as f:
                    data = json.load(f)
                    return {**DEFAULT_SETTINGS, **data}
            except Exception as e:
                logger.warning("Failed to load settings.json for %s: %s", self.user_id, e)
        return dict(DEFAULT_SETTINGS)

    def save_settings(self, settings: dict) -> Dict[str, Any]:
        """ASR 設定を保存する"""
        cur = dict(self.settings)
        if "asr_model" in settings:
            model = str(settings["asr_model"]).lower().strip()
            cur["asr_model"] = "reazon" if model in ("reazon", "rz", "ja") else "haas"
            cur["lang"] = "ja" if cur["asr_model"] == "reazon" else "ja-haas"
        elif "lang" in settings:
            lang = str(settings["lang"]).lower().strip()
            cur["lang"] = lang
            cur["asr_model"] = "reazon" if lang == "ja" else "haas"

        if "enable_punct" in settings:
            cur["enable_punct"] = bool(settings["enable_punct"])
        if "enable_itn" in settings:
            cur["enable_itn"] = bool(settings["enable_itn"])
        if "enable_trans" in settings:
            cur["enable_trans"] = bool(settings["enable_trans"])
        if "trans_target_langs" in settings and isinstance(settings["trans_target_langs"], list):
            cur["trans_target_langs"] = [str(x) for x in settings["trans_target_langs"] if str(x).strip()]

        path = self._file_path("settings.json")
        try:
            with open(path, "w", encoding="utf-8") as f:
                json.dump(cur, f, ensure_ascii=False, indent=2)
        except Exception as e:
            logger.error("Failed to save settings.json for %s: %s", self.user_id, e)

        self.settings = cur

        # アクティブな VAD セッションがあればモデルを即時切り替え
        if self.active_vad_session is not None and hasattr(self.active_vad_session, "set_model_choice"):
            try:
                self.active_vad_session.set_model_choice(cur["asr_model"])
                logger.info("Switched live ASR model for user %s to %s", self.user_id, cur["asr_model"])
            except Exception as e:
                logger.warning("Failed to update active VAD session model: %s", e)

        return cur

    def get_gemini_key(self) -> str:
        """ユーザーの Gemini API キーを復号して取得する"""
        path = self._file_path("gemini_key.txt")
        if os.path.isfile(path):
            try:
                with open(path, "rb") as f:
                    raw_content = f.read().decode("utf-8", errors="replace").strip()
                if raw_content:
                    plain, was_legacy_plain = _decrypt_gemini_secret(raw_content)
                    if plain and was_legacy_plain:
                        try:
                            self.save_gemini_key(plain)
                        except Exception:
                            pass
                    return plain
            except Exception:
                pass
        return ""

    def save_gemini_key(self, key: str) -> None:
        """ユーザーの Gemini API キーを暗号化して安全に保存する"""
        path = self._file_path("gemini_key.txt")
        cleaned = key.strip() if isinstance(key, str) else ""
        if not cleaned:
            try:
                if os.path.isfile(path):
                    os.remove(path)
            except OSError:
                pass
            return
        encrypted_payload = _encrypt_gemini_secret(cleaned)
        clean_bytes = _sever_taint(encrypted_payload)
        _write_secure_bytes(path, clean_bytes)

    def subscribe_obs(self) -> asyncio.Queue:
        """OBS ブラウザソース用の SSE キューを登録する"""
        q = asyncio.Queue(maxsize=100)
        self.obs_subscribers.add(q)
        return q

    def unsubscribe_obs(self, q: asyncio.Queue) -> None:
        """OBS ブラウザソース用の SSE キューを解除する"""
        self.obs_subscribers.discard(q)

    async def broadcast_transcript(self, text: str, is_final: bool = True) -> None:
        """そのユーザーの接続中 OBS クライアントに字幕を配信する"""
        refined_text = self.apply_replacements(text)
        self.last_transcript = refined_text

        payload = {
            "type": "asr_final" if is_final else "asr_partial",
            "text": refined_text,
            "raw_text": text,
            "is_final": is_final,
            "user_id": self.user_id,
        }

        event_str = f"event: message\ndata: {json.dumps(payload, ensure_ascii=False)}\n\n"
        dead_queues = []
        for q in list(self.obs_subscribers):
            try:
                q.put_nowait(event_str)
            except asyncio.QueueFull:
                dead_queues.append(q)

        for q in dead_queues:
            self.obs_subscribers.discard(q)

    async def broadcast_translation(self, lang: str, text: str, original: str = "") -> None:
        """接続中 OBS クライアントに翻訳字幕を配信する"""
        payload = {
            "type": "translation",
            "lang": lang,
            "text": text,
            "original": original,
            "user_id": self.user_id,
        }
        event_str = f"event: message\ndata: {json.dumps(payload, ensure_ascii=False)}\n\n"
        dead_queues = []
        for q in list(self.obs_subscribers):
            try:
                q.put_nowait(event_str)
            except asyncio.QueueFull:
                dead_queues.append(q)

        for q in dead_queues:
            self.obs_subscribers.discard(q)


class SessionManager:
    """全ユーザーのセッションおよびトークン逆引きの管理"""

    def __init__(self):
        self.users: Dict[str, UserSession] = {}
        self.token_to_user_id: Dict[str, str] = {}
        self._lock = asyncio.Lock()

    def get_or_create_user(self, user_id: str, username: str = "", display_name: str = "") -> UserSession:
        safe_dir = _resolve_safe_user_dir(user_id)
        uid = os.path.basename(safe_dir)
        if uid not in self.users:
            sess = UserSession(uid, username, display_name)
            self.users[uid] = sess
            self.token_to_user_id[sess.obs_token] = uid
        else:
            sess = self.users[uid]
            if username:
                sess.username = username
            if display_name:
                sess.display_name = display_name
        return self.users[uid]

    def get_user_by_obs_token(self, token: str) -> Optional[UserSession]:
        if not token:
            return None
        # キャッシュから逆引き
        uid = self.token_to_user_id.get(token)
        if uid and uid in self.users:
            return self.users[uid]

        # ディスク上の既存トークンから探索
        users_root = _resolve_users_root()
        if os.path.isdir(users_root):
            for entry in os.listdir(users_root):
                if not is_safe_user_id(entry):
                    continue
                try:
                    user_dir = _resolve_safe_user_dir(entry)
                    if os.path.isdir(user_dir):
                        t_path = _resolve_safe_user_file(user_dir, "token.txt")
                        if os.path.isfile(t_path):
                            with open(t_path, "r", encoding="utf-8") as f:
                                if secrets.compare_digest(f.read().strip(), token):
                                    return self.get_or_create_user(entry)
                except Exception:
                    pass
        return None

    def refresh_token_mapping(self, user_id: str, old_token: str, new_token: str) -> None:
        self.token_to_user_id.pop(old_token, None)
        self.token_to_user_id[new_token] = str(user_id)


# シングルトンインスタンス
session_manager = SessionManager()

