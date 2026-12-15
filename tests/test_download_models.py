"""scripts/download_models.py: the selective tarball extractor must never
leave a half-filled model directory behind (2026-09-04 omni incident)."""
import os
import shutil
import sys
import tarfile

import pytest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "scripts"))
import download_models  # noqa: E402

WANTED = {"model.int8.onnx", "tokens.txt"}


def _make_tarball(path, names):
    src = os.path.join(os.path.dirname(path), "src")
    top = os.path.join(src, "release-dir")
    os.makedirs(os.path.join(top, "test_wavs"), exist_ok=True)
    for name in names:
        with open(os.path.join(top, name), "wb") as f:
            f.write(b"x" * 16)
    with open(os.path.join(top, "test_wavs", "en.wav"), "wb") as f:
        f.write(b"RIFF")
    with tarfile.open(path, "w:bz2") as tf:
        tf.add(top, arcname="release-dir")
    shutil.rmtree(src)


@pytest.fixture
def sandbox(tmp_path, monkeypatch):
    models = tmp_path / "models"
    models.mkdir()
    monkeypatch.setattr(download_models, "MODELS_DIR", str(models))
    fetched = []

    def fake_download(url, dest):
        fetched.append(url)
        shutil.copyfile(url, dest)

    monkeypatch.setattr(download_models, "_download_to", fake_download)
    return tmp_path, models, fetched


def test_tarball_without_a_wanted_file_raises_and_leaves_no_partial_dir(sandbox):
    tmp, models, fetched = sandbox
    tar = str(tmp / "fp32.tar.bz2")
    _make_tarball(tar, ["model.onnx", "tokens.txt"])  # no model.int8.onnx
    with pytest.raises(RuntimeError, match="model.int8.onnx"):
        download_models.extract_members_only(tar, "omni", WANTED, "omni")
    assert not (models / "omni").exists(), "a partial directory would be skipped as complete forever"
    assert not any(n.endswith(".part") for n in os.listdir(models))


def test_complete_tarball_extracts_only_the_wanted_files(sandbox):
    tmp, models, fetched = sandbox
    tar = str(tmp / "int8.tar.bz2")
    _make_tarball(tar, ["model.int8.onnx", "tokens.txt", "README.md"])
    download_models.extract_members_only(tar, "omni", WANTED, "omni")
    assert set(os.listdir(models / "omni")) == WANTED
    assert not any(n.endswith(".part") for n in os.listdir(models))


def test_partial_dir_is_refetched_and_complete_dir_is_skipped(sandbox):
    tmp, models, fetched = sandbox
    tar = str(tmp / "int8.tar.bz2")
    _make_tarball(tar, ["model.int8.onnx", "tokens.txt"])
    (models / "omni").mkdir()
    (models / "omni" / "tokens.txt").write_bytes(b"old")  # the incident's leftover
    download_models.extract_members_only(tar, "omni", WANTED, "omni")
    assert fetched == [tar]
    assert set(os.listdir(models / "omni")) == WANTED
    download_models.extract_members_only(tar, "omni", WANTED, "omni")
    assert fetched == [tar], "a complete directory must not be downloaded again"


def test_minimal_still_runs_opt_in_downloads(monkeypatch):
    """--minimal must not silently drop --eval-baselines/--lid-candidates/
    --translate-candidates: the opt-in helper runs on the minimal path too."""
    calls = []
    monkeypatch.setattr(download_models, "download_and_extract_tarbz2",
                        lambda *a, **k: calls.append(("tar", a[1])))
    monkeypatch.setattr(download_models, "download_file",
                        lambda *a, **k: calls.append(("file", a[1])))
    monkeypatch.setattr(download_models, "download_hf_repo",
                        lambda *a, **k: calls.append(("hf", a[1])))
    monkeypatch.setattr(download_models, "extract_members_only",
                        lambda *a, **k: calls.append(("members", a[1])))
    monkeypatch.setattr(download_models.os, "makedirs", lambda *a, **k: None)
    monkeypatch.setattr(sys, "argv", ["download_models.py", "--minimal", "--lid-candidates"])
    download_models.main()
    assert ("members", "sherpa-onnx-whisper-base") in calls
    assert not any(name == "sherpa-onnx-paraformer-zh-int8-2025-10-07" for _, name in calls)


def test_minimal_with_en_parakeet_v2_downloads_v2(monkeypatch):
    calls = []
    monkeypatch.setattr(download_models, "download_and_extract_tarbz2",
                        lambda *a, **k: calls.append(a[1]))
    monkeypatch.setattr(download_models, "download_file", lambda *a, **k: None)
    monkeypatch.setattr(download_models, "download_hf_repo", lambda *a, **k: None)
    monkeypatch.setattr(download_models, "extract_members_only", lambda *a, **k: None)
    monkeypatch.setattr(download_models.os, "makedirs", lambda *a, **k: None)
    monkeypatch.setattr(sys, "argv", ["download_models.py", "--minimal", "--en-parakeet-v2"])
    download_models.main()
    assert "sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8" in calls
    assert "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8" not in calls


def test_minimal_with_punct_4class_downloads_it(monkeypatch):
    """--punct-4class must not be silently dropped when combined with
    --minimal, matching --en-parakeet-v2's guarantee above."""
    hf_calls = []
    monkeypatch.setattr(download_models, "download_and_extract_tarbz2", lambda *a, **k: None)
    monkeypatch.setattr(download_models, "download_file", lambda *a, **k: None)
    monkeypatch.setattr(download_models, "download_hf_repo",
                        lambda repo, dest_dir, *a, **k: hf_calls.append((repo, dest_dir)))
    monkeypatch.setattr(download_models, "extract_members_only", lambda *a, **k: None)
    monkeypatch.setattr(download_models.os, "makedirs", lambda *a, **k: None)
    monkeypatch.setattr(sys, "argv", ["download_models.py", "--minimal", "--punct-4class"])
    download_models.main()
    assert ("oboroge0/hayamimi-punct-ja-4class", "punct-ja-4class-permissive") in hf_calls


def test_download_haas_ja_upgrades_stale_files_and_skips_current(tmp_path, monkeypatch):
    """Existing outdated/corrupted files are replaced atomically; current installs skip hashing unless verify=True."""
    import hashlib

    models = tmp_path / "models"
    models.mkdir()
    monkeypatch.setattr(download_models, "MODELS_DIR", str(models))

    new_enc = b"new-encoder-bytes"
    new_hash = hashlib.sha256(new_enc).hexdigest()
    monkeypatch.setattr(download_models, "HAAS_JA_FILES", {"int8dyn_mm/encoder.onnx": new_hash})
    monkeypatch.setattr(download_models, "HAAS_JA_REPO", "https://example.invalid/repo")

    dest = models / "haas-ja-onnx-int8dyn_mm"
    dest.mkdir()
    (dest / "encoder.onnx").write_bytes(b"old-sanami-bytes")
    (dest / "NOTICE").write_bytes(b"old-notice")

    fetches = []

    def fake_download(url, out_path):
        fetches.append(os.path.basename(out_path))
        data = new_enc if url.endswith("encoder.onnx") else b"meta-" + os.path.basename(out_path).encode()
        with open(out_path, "wb") as f:
            f.write(data)

    monkeypatch.setattr(download_models, "_download_to", fake_download)

    download_models.download_haas_ja()
    assert fetches == ["encoder.onnx", "tokenizer.model", "NOTICE", "LICENSE"]
    assert (dest / "encoder.onnx").read_bytes() == new_enc
    assert (dest / "NOTICE").read_bytes() == b"meta-NOTICE"
    assert (dest / ".hayamimi_revision").read_text(encoding="utf-8") == download_models._HAAS_PIN["revision"]
    assert not (models / "haas-ja-onnx-int8dyn_mm.download").exists()
    assert not (models / "haas-ja-onnx-int8dyn_mm.old").exists()

    # verify=False: revision + required files match -> skips _sha256_file and downloads
    fetches.clear()
    hash_calls = []
    real_sha = download_models._sha256_file
    monkeypatch.setattr(download_models, "_sha256_file", lambda p: (hash_calls.append(p), real_sha(p))[1])
    download_models.download_haas_ja()
    assert fetches == []
    assert hash_calls == []

    # verify=True: re-hashes existing files without re-downloading valid encoder, refreshes meta
    download_models.download_haas_ja(verify=True)
    assert len(hash_calls) == 1
    assert fetches == ["tokenizer.model", "NOTICE", "LICENSE"]


def test_download_haas_ja_keeps_existing_dir_on_corrupted_update(tmp_path, monkeypatch):
    """A hash mismatch during staging must leave the working directory untouched."""
    import hashlib

    models = tmp_path / "models"
    models.mkdir()
    monkeypatch.setattr(download_models, "MODELS_DIR", str(models))

    expected_enc = b"expected-bytes"
    expected_hash = hashlib.sha256(expected_enc).hexdigest()
    monkeypatch.setattr(download_models, "HAAS_JA_FILES", {"int8dyn_mm/encoder.onnx": expected_hash})
    monkeypatch.setattr(download_models, "HAAS_JA_REPO", "https://example.invalid/repo")

    dest = models / "haas-ja-onnx-int8dyn_mm"
    dest.mkdir()
    (dest / "encoder.onnx").write_bytes(b"working-old-bytes")
    (dest / "NOTICE").write_bytes(b"working-notice")

    def bad_download(url, out_path):
        with open(out_path, "wb") as f:
            f.write(b"corrupted-new-bytes")

    monkeypatch.setattr(download_models, "_download_to", bad_download)

    with pytest.raises(RuntimeError, match="hash mismatch"):
        download_models.download_haas_ja()

    assert (dest / "encoder.onnx").read_bytes() == b"working-old-bytes"
    assert (dest / "NOTICE").read_bytes() == b"working-notice"
    assert not (models / "haas-ja-onnx-int8dyn_mm.download").exists()


def test_download_file_upgrades_stale_and_skips_matching(tmp_path, monkeypatch):
    """Outdated/size-mismatched single-file models are atomically replaced; matching ones are skipped."""
    import hashlib

    dest = tmp_path / "silero_vad.onnx"
    dest.write_bytes(b"old-v4-bytes")

    new_bytes = b"new-silero-v5-bytes"
    new_hash = hashlib.sha256(new_bytes).hexdigest()
    fetches = []

    def fake_download(url, out_path):
        fetches.append(out_path)
        with open(out_path, "wb") as f:
            f.write(new_bytes)

    monkeypatch.setattr(download_models, "_download_to", fake_download)

    download_models.download_file(
        "https://example.invalid/silero_vad_v5.onnx",
        str(dest),
        "Silero VAD v5",
        expected_sha256=new_hash,
        expected_size=len(new_bytes),
    )
    assert len(fetches) == 1
    assert dest.read_bytes() == new_bytes
    assert not (tmp_path / "silero_vad.onnx.part").exists()

    # Subsequent call with matching size and hash skips re-downloading.
    download_models.download_file(
        "https://example.invalid/silero_vad_v5.onnx",
        str(dest),
        "Silero VAD v5",
        expected_sha256=new_hash,
        expected_size=len(new_bytes),
    )
    assert len(fetches) == 1


def test_download_file_preserves_existing_file_on_hash_mismatch(tmp_path, monkeypatch):
    """A hash mismatch after download must fail loudly without overwriting the working file."""
    import hashlib

    dest = tmp_path / "silero_vad.onnx"
    dest.write_bytes(b"working-v4-bytes")
    expected_hash = hashlib.sha256(b"expected-v5-bytes").hexdigest()

    def bad_download(url, out_path):
        with open(out_path, "wb") as f:
            f.write(b"corrupted-v5-bytes")

    monkeypatch.setattr(download_models, "_download_to", bad_download)

    with pytest.raises(RuntimeError, match="hash mismatch"):
        download_models.download_file(
            "https://example.invalid/silero_vad_v5.onnx",
            str(dest),
            "Silero VAD v5",
            expected_sha256=expected_hash,
            expected_size=len(b"corrupted-v5-bytes"),
        )

    assert dest.read_bytes() == b"working-v4-bytes"
    assert not (tmp_path / "silero_vad.onnx.part").exists()


