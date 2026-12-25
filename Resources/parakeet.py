"""Offline MLX Parakeet worker. Only --install can fetch model data.

Install exit codes (read by KumoroSession.installParakeet):
3 MLX Audio or Hugging Face Hub is missing from the voice environment,
4 the model could not be downloaded, 5 the model downloaded but failed to load.
"""
import gc
import os
import struct
import sys
from contextlib import redirect_stdout

REPO = "mlx-community/parakeet-tdt-0.6b-v3"
REVISION = "ed2b7e8c15f9aaa0b5772e2efb986255eaef7e15"
FILES = ["config.json", "*.safetensors", "tokenizer.model", "vocab.txt"]


VOICE_END = 1 << 31   # set in the size header: say when the voice stopped, don't transcribe


def load_vad():
    try:
        from faster_whisper.vad import get_vad_model
        return get_vad_model()
    except Exception:
        return None   # the app falls back to loudness


def voice_end(vad, audio):
    """Seconds into `audio` where the last voice ended, -1 for no voice, -2 without a detector."""
    if vad is None:
        return -2.0
    audio = audio[:len(audio) // 512 * 512].copy()   # the detector writes into it, and pipe data is read-only
    if not len(audio):
        return -1.0
    end, run, on = -1.0, 0, False
    for i, p in enumerate(vad(audio).ravel()):
        on = p >= (0.35 if on else 0.5)
        run = run + 1 if on else 0
        if run * 512 >= 2400:   # 150 ms: a word, not a click
            end = (i + 1) * 512 / 16000
    return end


def main():
    install = sys.argv[1:] == ["--install"]
    if not install:
        os.environ["HF_HUB_OFFLINE"] = "1"
    try:
        from huggingface_hub import snapshot_download
        import mlx.core as mx
        import numpy as np
        from mlx_audio.stt import load
    except ImportError as error:
        print(f"Missing package: {error.name or error}", file=sys.stderr)
        sys.exit(3)
    try:
        folder = snapshot_download(REPO, revision=REVISION, allow_patterns=FILES, local_files_only=not install)
    except Exception as error:
        print(f"Download failed: {type(error).__name__}: {error}", file=sys.stderr)
        sys.exit(4)
    try:
        # Keep the reusable pool small across variable-length previews. The MLX
        # memory limit is advisory, so the host also checks the worker footprint.
        mx.set_cache_limit(64 * 1024**2)
        mx.set_memory_limit(3 * 1024**3)
        model = load(folder, model_type="parakeet")
        model.set_dtype(mx.bfloat16)
        mx.eval(model.parameters())
        gc.collect()
        mx.clear_cache()
        model.generate(mx.zeros((8000,), dtype=mx.float32))
    except Exception as error:
        print(f"Load failed: {type(error).__name__}: {error}", file=sys.stderr)
        sys.exit(5)
    if install:
        print("Parakeet is ready.", file=sys.stderr)
        return
    vad = load_vad()
    output = sys.__stdout__.buffer
    output.write(b"OK")
    output.flush()
    while header := sys.stdin.buffer.read(4):
        size, = struct.unpack("<I", header)
        asks_voice, size = size & VOICE_END, size & ~VOICE_END
        if not 0 < size <= 16000 * 4 * 60 or size % 4:
            return
        data = sys.stdin.buffer.read(size)
        if len(data) != size:
            return
        if asks_voice:
            output.write(struct.pack("<f", voice_end(vad, np.frombuffer(data, dtype="<f4"))))
            output.flush()
            continue
        # Bound attention workspace on long dictation without dropping the tail.
        result = model.generate(mx.array(np.frombuffer(data, dtype="<f4")),
                                chunk_duration=12.0, overlap_duration=2.0)
        text = result.text.strip().encode()
        output.write(struct.pack("<I", len(text)) + text)
        output.flush()
        del data, text, result
        if mx.get_cache_memory() > 64 * 1024**2:
            mx.clear_cache()


if __name__ == "__main__":
    with redirect_stdout(sys.stderr):
        main()
