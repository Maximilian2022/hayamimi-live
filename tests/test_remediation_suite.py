# -*- coding: utf-8 -*-
import json
import pytest
import os
import sys

# Ensure scripts dir is on sys.path for itn_cjk
scripts_dir = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "scripts")
if scripts_dir not in sys.path:
    sys.path.insert(0, scripts_dir)

from scripts.subtitle_server import SubtitleServer, _deep_merge_dict, _sanitize_overlay_style
from tools.profile_builder.profile_exporter import (
    is_safe_speaker_id,
    save_profile,
    load_profile,
    delete_profile,
    _get_safe_profile_path,
)
from tools.profile_builder.profile_model import SpeakerProfile, ReplacementRule
from tools.profile_builder.youtube_fetcher import validate_youtube_url


def test_b4_empty_replacement_protection():
    """Verify that empty or whitespace pattern does not trigger character insertion."""
    from scripts.asr_engine import RoutedASR
    # Test dictionary sanitizer directly
    asr = RoutedASR.__new__(RoutedASR)
    asr._stats_lock = pytest.importorskip("threading").Lock()
    asr._rule_hit_counts = {}
    asr._rule_last_hit = {}
    asr._replacements = ()

    # Set replacements containing empty string and valid pattern
    asr.set_replacements({
        "": "BAD",
        "  ": "BAD",
        "草": "笑",
    })
    assert asr._replacements == (("草", "笑"),)

    # _replace execution
    res = asr._replace("大草原不可避")
    assert res == "大笑原不可避"
    assert asr._rule_hit_counts.get("草") == 1
    assert "BAD" not in res


def test_s2_speaker_id_traversal_validation():
    """Verify path traversal prevention in speaker profiles."""
    assert is_safe_speaker_id("valid_speaker-123") is True
    assert is_safe_speaker_id("../evil") is False
    assert is_safe_speaker_id("speaker/hack") is False
    assert is_safe_speaker_id("speaker\\hack") is False
    assert is_safe_speaker_id("speaker*bad") is False
    assert is_safe_speaker_id("") is False

    # Calling _get_safe_profile_path with invalid id should raise ValueError
    with pytest.raises(ValueError, match="Invalid speaker_id"):
        _get_safe_profile_path("../traversal_test", ".json", "config/profiles")

    # Calling load_profile or delete_profile with unsafe ID safely rejects
    assert load_profile("../traversal_test") is None
    assert delete_profile("../traversal_test") is False


def test_s3_youtube_url_validation():
    """Verify that CLI injection and non-YouTube URLs are rejected."""
    assert validate_youtube_url("https://www.youtube.com/watch?v=dQw4w9WgXcQ")
    assert validate_youtube_url("https://youtu.be/dQw4w9WgXcQ")
    assert validate_youtube_url("https://m.youtube.com/@ChannelName")

    with pytest.raises(ValueError, match="cannot start with a dash"):
        validate_youtube_url("--version")

    with pytest.raises(ValueError, match="not a recognized YouTube domain"):
        validate_youtube_url("https://malicious-site.com/exploit")

    with pytest.raises(ValueError, match="only http and https allowed"):
        validate_youtube_url("file:///etc/passwd")


def test_s7_style_sanitizer():
    """Verify that overlay style properties are safely clamped."""
    raw = {
        "size": 9999,
        "strokeWidth": -50,
        "mode": "invalid_mode",
        "main": {
            "size": 5, # too small
            "strokeWidth": 100, # too large
        }
    }
    sanitized = _sanitize_overlay_style(raw)
    assert sanitized["size"] == 200
    assert sanitized["strokeWidth"] == 0.0
    assert sanitized["mode"] == "unified"
    assert sanitized["main"]["size"] == 8
    assert sanitized["main"]["strokeWidth"] == 30.0


def test_b6_deep_merge_style():
    """Verify deep merge preserves sub-dictionaries."""
    base = {
        "mode": "split",
        "main": {"font": "Zen", "size": 42, "color": "#ffffff"},
        "trans": {"font": "Zen", "size": 32, "color": "#ffd166"},
    }
    update = {
        "main": {"size": 48},
    }
    merged = _deep_merge_dict(base, update)
    assert merged["main"]["size"] == 48
    assert merged["main"]["font"] == "Zen"
    assert merged["main"]["color"] == "#ffffff"
    assert merged["trans"]["color"] == "#ffd166"


def test_b1_replacement_no_chaining_and_order_independent():
    """B-1: Replacement dictionary runs in a single longest-match-first pass without chaining."""
    import threading
    from scripts.asr_engine import RoutedASR

    asr = RoutedASR.__new__(RoutedASR)
    asr._stats_lock = threading.Lock()
    asr._rule_hit_counts = {}
    asr._rule_last_hit = {}
    asr._replacements = ()

    asr.set_replacements({"エペ": "エーペックス", "ペックス": "PEX"})
    assert asr._replace("今日もエペやる", use_sudachi=False) == "今日もエーペックスやる"
    assert asr._rule_hit_counts == {"エペ": 1}

    asr.set_replacements({"ペックス": "PEX", "エーペックス": "Apex"})
    assert asr._replace("エーペックスやる", use_sudachi=False) == "Apexやる"


def test_b2_p5_partial_replace_skips_hit_count_and_sudachi(monkeypatch):
    """B-2 / P-5: Partial calls skip hit-count increments and Sudachi tokenization."""
    import threading
    import scripts.asr_engine as ae

    asr = ae.RoutedASR.__new__(ae.RoutedASR)
    asr._stats_lock = threading.Lock()
    asr._rule_hit_counts = {}
    asr._rule_last_hit = {}
    asr._replacements = ()
    asr.set_replacements({"エペ": "Apex"})

    class _FailTok:
        def tokenize(self, *a, **kw):
            raise AssertionError("Sudachi should not run when use_sudachi=False")

    monkeypatch.setattr(ae, "_SUDACHI_TOKENIZER", _FailTok())
    assert asr._replace("エペ", count_hits=False, use_sudachi=False) == "Apex"
    assert asr._rule_hit_counts == {}

    assert asr._replace("エペ", count_hits=True, use_sudachi=False) == "Apex"
    assert asr._rule_hit_counts == {"エペ": 1}


def test_b4_asr_engine_alias_and_shared_sudachi():
    """B-4 / P-4: asr_engine alias prevents double import and comment_matcher shares Sudachi tokenizer."""
    import asr_engine
    import scripts.asr_engine as pkg_asr_engine
    import scripts.comment_matcher as cm

    assert asr_engine is pkg_asr_engine
    tok_main = asr_engine.get_sudachi_tokenizer()[0]
    if tok_main is not None:
        assert cm._get_tokenizer()[0] is tok_main


def test_b5_translation_worker_splits_sentences_and_skips_empty():
    """B-5: TranslationWorker translates sentence-by-sentence and skips empty fallback output."""
    from unittest.mock import MagicMock
    from scripts.realtime_transcribe import TranslationWorker

    class _FakeHub:
        def __init__(self):
            self.events = []

        def publish(self, ev):
            self.events.append(ev)

    hub = _FakeHub()
    tr = MagicMock()
    tr.translate.side_effect = lambda s: {"一文目。": "First.", "二文目。": "Second."}.get(s, s)
    with TranslationWorker({"en": tr}, hub) as worker:
        worker.submit("一文目。二文目。")
    assert tr.translate.call_args_list == [(("一文目。",),), (("二文目。",),)]
    assert hub.events == [{"type": "translation", "lang": "en", "text": "First. Second."}]

    # Fallback on all sentences (digits mismatch -> returns source -> translate_by_sentence returns "")
    hub2 = _FakeHub()
    tr_bad = MagicMock()
    tr_bad.translate.return_value = "wrong digits 999"
    with TranslationWorker({"en": tr_bad}, hub2) as worker:
        worker.submit("10個あります。")
    assert hub2.events == []


def test_p1_refiner_skips_translation_without_transcript():
    """P-1: Refiner does not run translators when transcript_path is None."""
    from types import SimpleNamespace
    from unittest.mock import MagicMock
    import numpy as np
    from scripts.realtime_transcribe import AudioHistory, Refiner

    asr = MagicMock()
    asr.transcribe.return_value = {"text": "清書テスト文。", "lang": "ja", "tier": "haas", "lid_ms": 0.0, "decode_ms": 1.0, "probe_ms": 0.0}
    history = AudioHistory(sample_rate=16000, keep_s=30.0)
    history.push(np.zeros(16000, dtype=np.float32))
    events = []
    printer = SimpleNamespace(hub=SimpleNamespace(publish=lambda ev: events.append(ev)))
    tr = MagicMock()

    with Refiner(asr, history, 16000, printer, transcript_path=None, translators={"en": tr}) as refiner:
        refiner.add_span(0, 16000, "テスト", "ja", "S1")
        refiner.maybe_refine(16000, force=True, force_sync=True)

    tr.translate.assert_not_called()
    assert any(ev.get("type") == "refine" for ev in events)


def test_b8_youtube_live_healthy_clears_onecomme_error(monkeypatch):
    """B-8: Healthy YouTube Live polling clears stale OneComme connection error."""
    from scripts.comment_sync import CommentSynchronizer

    syncer = CommentSynchronizer(enabled=True, youtube_live_enabled=True, youtube_channel_url="https://www.youtube.com/@test")
    monkeypatch.setattr(syncer, "_poll_onecomme_api", lambda: (_ for _ in ()).throw(ConnectionRefusedError("refused")))

    def fake_yt():
        syncer.youtube_live_status = "waiting_stream"
        return []

    monkeypatch.setattr(syncer, "_poll_youtube_live_chat", fake_yt)
    syncer.poll_once()
    assert syncer.get_status()["last_error"] is None


def test_b9_sync_stats_skips_save_when_unchanged(monkeypatch):
    """B-9: _sync_stats_to_profile does not write profile JSON when neither delta nor last_hit_at changed."""
    from types import SimpleNamespace
    from unittest.mock import MagicMock
    import scripts.subtitle_server as ss

    ss._synced_session_hits.clear()
    rule = SimpleNamespace(pattern="エペ", hit_count=5, last_hit_at="2026-12-13T00:00:00Z")
    prof = SimpleNamespace(speaker_id="sp1", replacements=[rule])
    server = SimpleNamespace(
        asr=SimpleNamespace(
            get_replacement_stats=lambda: {
                "エペ": {"hit_count": 3, "last_hit_at": "2026-12-13T00:00:00Z"}
            }
        ),
        _active_profile=prof,
    )
    ss._synced_session_hits["エペ"] = 3

    save_mock = MagicMock()
    monkeypatch.setattr("tools.profile_builder.profile_exporter.save_profile", save_mock)
    ss._sync_stats_to_profile(server)
    save_mock.assert_not_called()


def test_p2_partial_window_and_slow_interval_on_long_speech():
    """P-2: Partial decoding caps window at 5s and slows down interval to 1.0s after 4s of speech."""
    from types import SimpleNamespace
    import numpy as np
    import scripts.realtime_transcribe as rt

    assert rt.PARTIAL_WINDOW_S == 5.0
    assert rt.PARTIAL_SLOW_AFTER_S == 4.0
    assert rt.PARTIAL_SLOW_EVERY_S == 1.0

    class _FakeVad:
        def __init__(self):
            self._buf = np.zeros(0, dtype=np.float32)

        def accept_waveform(self, chunk):
            self._buf = np.concatenate([self._buf, chunk])

        def is_speech_detected(self):
            return len(self._buf) > 0

        @property
        def current_segment(self):
            return SimpleNamespace(samples=self._buf)

        def empty(self):
            return True

        def flush(self):
            pass

    partial_calls = []

    class _FakeAsr:
        forced_lang = "ja-haas"

        def partial(self, cur, sr, lang_hint=None):
            partial_calls.append(len(cur))
            return "draft"

    printer = SimpleNamespace(enabled=True, show=lambda t: None)
    stats = SimpleNamespace(total_audio_s=0.0)
    chunks = [np.zeros(8000, dtype=np.float32) for _ in range(12)]  # 12 * 0.5s = 6.0s

    rt.run_stream(chunks, _FakeVad(), 16000, _FakeAsr(), stats, printer)
    # 0.5, 1.0, 1.5, 2.0, 2.5, 3.0, 3.5 (7 calls at 0.5s), then 4.5 and 5.5 (2 calls at 1.0s)
    assert len(partial_calls) == 9
    assert max(partial_calls) == 5 * 16000


def test_p3_zh_base_cache_reuses_translation_across_variants(monkeypatch):
    """P-3: TranslatorM2M reuses Simplified Chinese translation across zh-tw and zh-hk via cache."""
    from types import SimpleNamespace
    from unittest.mock import MagicMock
    import scripts.translate_m2m as tm

    monkeypatch.setitem(sys.modules, "ctranslate2", SimpleNamespace())
    monkeypatch.setitem(sys.modules, "sentencepiece", SimpleNamespace())
    tm.clear_zh_base_cache()
    monkeypatch.setattr(tm, "_load_vocab", lambda model_dir=None: {"__ja__", "__zh__", "</s>"})

    fake_sp = MagicMock()
    fake_sp.encode.return_value = ["テスト"]
    fake_sp.decode.return_value = "简体中文"

    fake_tr = MagicMock()
    fake_tr.translate_batch.return_value = [SimpleNamespace(hypotheses=[["__zh__", "简体中文", "</s>"]])]

    monkeypatch.setitem(tm._sp_cache, os.path.join("dummy_model", "sentencepiece.model"), fake_sp)
    monkeypatch.setitem(tm._translator_cache, ("dummy_model", "cpu", "int8", 0), fake_tr)
    # Prevent reading sentencepiece.model from disk if not cached (already populated above)
    monkeypatch.setattr(tm.os.path, "join", os.path.join)

    tr_tw = tm.TranslatorM2M("zh-tw", model_dir="dummy_model")
    tr_hk = tm.TranslatorM2M("zh-hk", model_dir="dummy_model")
    tr_tw._opencc = SimpleNamespace(convert=lambda s: f"TW:{s}")
    tr_hk._opencc = SimpleNamespace(convert=lambda s: f"HK:{s}")

    assert tr_tw.translate("テストです") == "TW:简体中文"
    assert tr_hk.translate("テストです") == "HK:简体中文"
    assert fake_tr.translate_batch.call_count == 1


def test_b10_ws_token_persistence_and_mic_injection():
    """B-10: WS ingest token persists in config_store and injects safely into /mic HTML."""
    import urllib.request
    import scripts.config_store as cs
    import scripts.subtitle_server as ss

    cs.reset_storage_dir_cache()
    tok1 = cs.get_or_create_ws_ingest_token()
    tok2 = cs.get_or_create_ws_ingest_token()
    assert len(tok1) >= 16
    assert tok1 == tok2

    srv = ss.SubtitleServer(port=0, host="127.0.0.1")
    srv.ws_ingest_token = tok1
    srv.start()
    port = srv._httpd.server_address[1]
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{port}/mic", timeout=3.0) as resp:
            html = resp.read().decode("utf-8")
        assert f'window.__HAYAMIMI_WS_TOKEN__ = {json.dumps(tok1)};' in html
    finally:
        if srv._httpd is not None:
            srv._httpd.shutdown()
            srv._httpd.server_close()


def test_cloud_p2_partial_window_and_slow_interval(monkeypatch):
    """P-2 (Cloud): partial caps at 5.0s and slows to 1.0s interval once speech >= 4.0s."""
    from types import SimpleNamespace
    import numpy as np
    import sherpa_onnx
    import cloud.engine as ce

    assert ce.PARTIAL_EVERY_S == 0.5
    assert ce.PARTIAL_SLOW_EVERY_S == 1.0
    assert ce.PARTIAL_SLOW_AFTER_S == 4.0
    assert ce.PARTIAL_WINDOW_S == 5.0

    class _FakeVad:
        def __init__(self, *args, **kwargs):
            self.speech = True
            self.cur = np.zeros(0, dtype=np.float32)
            self.finals = []

        def accept_waveform(self, chunk):
            pass

        def is_speech_detected(self):
            return self.speech

        @property
        def current_segment(self):
            return SimpleNamespace(samples=self.cur)

        def empty(self):
            return len(self.finals) == 0

        @property
        def front(self):
            return SimpleNamespace(samples=self.finals[0])

        def pop(self):
            self.finals.pop(0)

        def reset(self):
            self.finals.clear()

    vad_box = {}

    def fake_vad_ctor(cfg, buffer_size_in_seconds=30.0):
        v = _FakeVad()
        vad_box["vad"] = v
        return v

    monkeypatch.setattr(sherpa_onnx, "SileroVadModelConfig", lambda **kw: SimpleNamespace(**kw))
    monkeypatch.setattr(sherpa_onnx, "VadModelConfig", lambda **kw: SimpleNamespace(**kw))
    monkeypatch.setattr(sherpa_onnx, "VoiceActivityDetector", fake_vad_ctor)

    calls = []

    class _FakeAsr:
        def transcribe(self, samples, sample_rate=16000, model="haas"):
            calls.append(len(samples))
            return f"len={len(samples)}", True

    events = []
    sess = ce.UserVadSession(
        user_id="u1",
        asr_engine=_FakeAsr(),
        on_transcript=lambda text, is_final, has_punct, lat, ts: events.append((text, is_final)),
    )
    vad = vad_box["vad"]

    # 1) Short speech (2.0s) after 0.5s -> runs partial without window cap
    vad.cur = np.zeros(int(2.0 * ce.SAMPLE_RATE), dtype=np.float32)
    sess.process_audio_chunk(np.zeros(int(0.5 * ce.SAMPLE_RATE), dtype=np.float32))
    assert calls == [32000]

    # 2) Long speech (6.0s) after +0.5s -> skipped because < PARTIAL_SLOW_EVERY_S (1.0s)
    vad.cur = np.zeros(int(6.0 * ce.SAMPLE_RATE), dtype=np.float32)
    sess.process_audio_chunk(np.zeros(int(0.5 * ce.SAMPLE_RATE), dtype=np.float32))
    assert calls == [32000]

    # 3) Another +0.5s (total +1.0s) -> runs partial capped to 5.0s (80,000 samples)
    sess.process_audio_chunk(np.zeros(int(0.5 * ce.SAMPLE_RATE), dtype=np.float32))
    assert calls == [32000, 80000]

    # 4) Final segment (6.0s) -> transcribed at full 96,000 samples without cap
    vad.speech = False
    vad.finals.append(np.zeros(int(6.0 * ce.SAMPLE_RATE), dtype=np.float32))
    sess.process_audio_chunk(np.zeros(int(0.1 * ce.SAMPLE_RATE), dtype=np.float32))
    assert calls == [32000, 80000, 96000]
    assert events[-1] == ("len=96000", True)


def test_small100_token_format_and_zh_cache(monkeypatch, tmp_path):
    """SMaLL-100 uses target token prefix on source side, no target_prefix, sentencepiece.bpe.model, and shares zh cache."""
    from types import SimpleNamespace
    from unittest.mock import MagicMock
    import scripts.translate_m2m as tm

    monkeypatch.setitem(sys.modules, "ctranslate2", SimpleNamespace())
    monkeypatch.setitem(sys.modules, "sentencepiece", SimpleNamespace())
    tm.clear_zh_base_cache()
    small_dir = tmp_path / "small100-ct2-int8"
    small_dir.mkdir()
    (small_dir / "conversion.json").write_text('{"baseModel": "alirezamsh/small100"}', encoding="utf-8")
    (small_dir / "sentencepiece.bpe.model").write_bytes(b"dummy")

    monkeypatch.setattr(tm, "_load_vocab", lambda model_dir=None: {"__ja__", "__zh__", "</s>"})

    fake_sp = MagicMock()
    fake_sp.encode.return_value = ["テスト"]
    fake_sp.decode.return_value = "简体中文"

    fake_tr = MagicMock()
    fake_tr.translate_batch.return_value = [SimpleNamespace(hypotheses=[["简体中文", "</s>"]])]

    monkeypatch.setitem(tm._sp_cache, os.path.join(str(small_dir), "sentencepiece.bpe.model"), fake_sp)
    monkeypatch.setitem(tm._translator_cache, (str(small_dir), "cpu", "int8", 0), fake_tr)

    tr_tw = tm.TranslatorM2M("zh-tw", model_dir=str(small_dir))
    tr_hk = tm.TranslatorM2M("zh-hk", model_dir=str(small_dir))
    assert tr_tw._is_small100 is True
    tr_tw._opencc = SimpleNamespace(convert=lambda s: f"TW:{s}")
    tr_hk._opencc = SimpleNamespace(convert=lambda s: f"HK:{s}")

    assert tr_tw.translate("テストです", source_lang="ja") == "TW:简体中文"
    assert tr_hk.translate("テストです", source_lang="ja") == "HK:简体中文"
    assert fake_tr.translate_batch.call_count == 1

    args, kwargs = fake_tr.translate_batch.call_args
    assert args[0] == [["__zh__", "テスト", "</s>"]]
    assert "target_prefix" not in kwargs


def test_dockerignore_excludes_venvs_and_caches():
    """Docker build context ignores heavy local virtualenvs, tests, backups, and logs."""
    from pathlib import Path

    root = Path(__file__).resolve().parent.parent
    dockerignore = (root / ".dockerignore").read_text(encoding="utf-8").splitlines()
    entries = {line.strip() for line in dockerignore if line.strip() and not line.strip().startswith("#")}
    for expected in (".venv_gpu", ".venv*", "tests/", "config_backups/", ".pytest_cache/", "*.log"):
        assert expected in entries


def test_wslc_container_image_stamp_lifecycle(tmp_path):
    """PowerShell AST syntax check and container image fingerprint/stamp update detection."""
    import shutil
    import subprocess
    from pathlib import Path

    ps_exe = shutil.which("pwsh") or shutil.which("powershell")
    if not ps_exe:
        pytest.skip("PowerShell not available")

    root = Path(__file__).resolve().parent.parent
    gui_ps1 = root / "scripts" / "launcher_gui.ps1"
    raw_bytes = gui_ps1.read_bytes()
    assert raw_bytes.startswith(b"\xef\xbb\xbf"), "launcher_gui.ps1 must keep UTF-8 BOM"

    proj = tmp_path / "proj"
    (proj / "scripts").mkdir(parents=True)
    (proj / "config").mkdir(parents=True)
    (proj / "version.txt").write_text("2.6.5\n", encoding="utf-8")
    (proj / "Dockerfile").write_text("FROM python:3.14-slim\n", encoding="utf-8")
    (proj / "requirements.txt").write_text("ctranslate2==4.8.1\n", encoding="utf-8")
    (proj / "entrypoint.sh").write_text("#!/usr/bin/env bash\n", encoding="utf-8")
    (proj / "scripts" / "model_pins.json").write_text('{"models": {}}\n', encoding="utf-8")
    (proj / "scripts" / "app.py").write_text("print('v1')\n", encoding="utf-8")

    stamp_file = proj / "config" / "container_image_stamp.json"
    driver = tmp_path / "test_driver.ps1"
    driver.write_text(
        f"""
$ErrorActionPreference = 'Stop'
$guiPath = '{str(gui_ps1).replace("'", "''")}'
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($guiPath, [ref]$null, [ref]$errors)
if ($errors -and $errors.Count -gt 0) {{
    throw "Parse errors in launcher_gui.ps1: $($errors | Out-String)"
}}

$ProjectRoot = '{str(proj).replace("'", "''")}'
$ImageName = 'hayamimi:latest'
$script:AppVersion = '2.6.5'
$script:ContainerStampFile = '{str(stamp_file).replace("'", "''")}'
$script:MockImageExists = $false
function Test-HayamimiImageExists {{ return $script:MockImageExists }}
function Write-AppLog {{ param([string]$Message, [string]$Level = 'INFO') }}

$wanted = @('Get-ContainerSourceFingerprint', 'Get-ContainerImageStamp', 'Write-ContainerImageStamp', 'Test-ContainerImageUpToDate')
$funcs = $ast.FindAll({{ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and ($wanted -contains $n.Name) }}, $true)
if ($funcs.Count -ne $wanted.Count) {{
    throw "Missing expected functions: found $($funcs.Count)"
}}
foreach ($fn in $funcs) {{
    Invoke-Expression $fn.Extent.Text
}}

$r1 = Test-ContainerImageUpToDate
if ($r1.upToDate -or $r1.reason -ne 'no_image') {{ throw "Expected no_image, got $($r1.reason)" }}

$script:MockImageExists = $true
$r2 = Test-ContainerImageUpToDate
if ($r2.upToDate -or $r2.reason -ne 'no_stamp') {{ throw "Expected no_stamp, got $($r2.reason)" }}

Write-ContainerImageStamp
$r3 = Test-ContainerImageUpToDate
if (-not $r3.upToDate -or $r3.reason -ne 'current') {{ throw "Expected current, got $($r3.reason)" }}

[System.IO.File]::WriteAllText('{str((proj / "scripts" / "app.py")).replace("'", "''")}', "print('v2')`n")
$r4 = Test-ContainerImageUpToDate
if ($r4.upToDate -or $r4.reason -ne 'source_changed') {{ throw "Expected source_changed, got $($r4.reason)" }}

Write-ContainerImageStamp
[System.IO.File]::WriteAllText('{str((proj / "version.txt")).replace("'", "''")}', "2.6.6`n")
$r5 = Test-ContainerImageUpToDate
if ($r5.upToDate -or $r5.reason -ne 'version_mismatch') {{ throw "Expected version_mismatch, got $($r5.reason)" }}
Write-Output 'PS_STAMP_TEST_OK'
""",
        encoding="utf-8",
    )
    proc = subprocess.run(
        [ps_exe, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(driver)],
        capture_output=True,
        text=True,
        encoding="utf-8",
        timeout=30,
    )
    assert proc.returncode == 0, f"stderr: {proc.stderr}\nstdout: {proc.stdout}"
    assert "PS_STAMP_TEST_OK" in proc.stdout





