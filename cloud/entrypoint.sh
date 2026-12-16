#!/usr/bin/env bash
set -e

echo "=== hayamimi-cloud 起動準備中 ==="

MODELS_DIR="/app/models"
REAZON_DIR="$MODELS_DIR/sherpa-onnx-zipformer-ja-en-reazonspeech-2025-01-17"
HAAS_DIR="$MODELS_DIR/haas-ja-onnx-int8dyn_mm"
VAD_FILE="$MODELS_DIR/silero_vad.onnx"

mkdir -p "$MODELS_DIR" "/app/data"

DOWNLOAD_ARGS=("--minimal" "--haas-ja" "--translators")
NEED_DOWNLOAD=0

# 1. 必須コアモデル (ReazonSpeech, Silero VAD v5)
if [ ! -d "$REAZON_DIR" ] || [ ! -f "$VAD_FILE" ] || [ "$(wc -c < "$VAD_FILE")" -lt 2000000 ]; then
    NEED_DOWNLOAD=1
fi

# 2. 日本語 高精度 ASR モデル (Haas-ja-v1.0-dialogue INT8 約860MB)
HAAS_PIN_REV=$(python -c "import json; print(json.load(open('scripts/model_pins.json'))['models']['haas-ja-onnx']['revision'])" 2>/dev/null || echo "")
if [ ! -d "$HAAS_DIR" ] || [ ! -f "$HAAS_DIR/encoder.onnx" ] || [ ! -f "$HAAS_DIR/.hayamimi_revision" ] || { [ -n "$HAAS_PIN_REV" ] && [ "$(cat "$HAAS_DIR/.hayamimi_revision" 2>/dev/null)" != "$HAAS_PIN_REV" ]; }; then
    NEED_DOWNLOAD=1
fi

# 3. ローカル翻訳モデル (FuguMT & SMaLL-100 INT8)
if [ ! -d "$MODELS_DIR/mojicast-fugumt-ja-en-ct2" ] || [ ! -d "$MODELS_DIR/small100-ct2-int8" ] || [ ! -f "$MODELS_DIR/small100-ct2-int8/model.bin" ]; then
    NEED_DOWNLOAD=1
fi

if [ $NEED_DOWNLOAD -eq 1 ]; then
    echo "[entrypoint] モデルファイルをダウンロード/更新中 (${DOWNLOAD_ARGS[*]})..."
    python scripts/download_models.py "${DOWNLOAD_ARGS[@]}"
    echo "[entrypoint] モデル準備完了。"
fi

echo "[entrypoint] 全モデル確認完了。"

echo "=== hayamimi-cloud ゲートウェイを起動します (Port: 8833) ==="
exec uvicorn cloud.gateway:app --host 0.0.0.0 --port 8833 --workers 1

