"""Kumoro voice sidecar (lightweight).

Kokoro-82M on MLX for speech (≈0.3 GB, faster than real time, 28 English voices) and faster-whisper for
recognition, over HTTP on 127.0.0.1. Same API as the old VibeVoice sidecar, so the app doesn't care which runs.

  GET  /health            -> {"ok", "tts", "stt", "voices", "voice"}
  POST /tts  {"text","voice","speed"} -> chunked float32 little-endian PCM, 24 kHz mono (streams clause by clause)
  POST /stt  <float32 PCM 16 kHz mono> -> {"text"}

Every request must carry X-Companion-Token. Nothing is written to disk.
"""

from __future__ import annotations

import argparse
import json
import logging
import os
import re
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import numpy as np

log = logging.getLogger("voice")

KOKORO_REPO = "mlx-community/Kokoro-82M-bf16"
SAMPLE_RATE = 24_000
VOICES = [
    "af_heart", "af_alloy", "af_aoede", "af_bella", "af_jessica", "af_kore", "af_nicole", "af_nova", "af_river",
    "af_sarah", "af_sky", "am_adam", "am_echo", "am_eric", "am_fenrir", "am_liam", "am_michael", "am_onyx",
    "am_puck", "am_santa", "bf_alice", "bf_emma", "bf_isabella", "bf_lily", "bm_daniel", "bm_fable",
    "bm_george", "bm_lewis",
]
# Short clauses first, so the first audio is ready after a few words.
SPLIT = r"(?<=[.!?;:])\s+|\n+"

TTS = None
STT = None
TTS_LOCK = threading.Lock()
STT_LOCK = threading.Lock()
STATE = {"tts": "loading", "stt": "loading", "error": None}
ARGS = None


def resolve_voice(name: str | None) -> str:
    """Accepts a Kokoro id ("am_michael") or a plain name ("Michael", "Emma"); falls back to the default."""
    if not name:
        return ARGS.voice
    n = name.strip().lower()
    if n in VOICES:
        return n
    for v in VOICES:
        if v.split("_", 1)[1] == n:
            return v
    return ARGS.voice if ARGS.voice in VOICES else "af_heart"


def load_engines() -> None:
    global TTS, STT
    try:
        from mlx_audio.tts.utils import load_model

        t0 = time.time()
        TTS = load_model(KOKORO_REPO)
        # Warm up the default voice so the first real reply isn't slow.
        for _ in TTS.generate(text="Hi.", voice=resolve_voice(ARGS.voice), lang_code=resolve_voice(ARGS.voice)[0]):
            pass
        STATE["tts"] = "ready"
        log.info("kokoro ready in %.1fs", time.time() - t0)
    except Exception as e:  # noqa: BLE001
        STATE["tts"] = "error"
        STATE["error"] = f"kokoro: {e}"
        log.exception("kokoro failed")
    if ARGS.no_stt:
        STATE["stt"] = "off"
        return
    try:
        from faster_whisper import WhisperModel

        STT = WhisperModel(ARGS.whisper, device="cpu", compute_type="int8")
        STATE["stt"] = "ready"
        log.info("whisper ready")
    except Exception as e:  # noqa: BLE001
        STATE["stt"] = "error"
        STATE["error"] = f"whisper: {e}"
        log.exception("whisper failed")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):  # keep request contents out of logs
        return

    def _auth(self) -> bool:
        if self.headers.get("X-Companion-Token") != ARGS.token:
            self.send_error(403)
            return False
        return True

    def _json(self, code: int, obj) -> None:
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if not self._auth():
            return
        if self.path == "/health":
            self._json(200, {"ok": True, "tts": STATE["tts"], "stt": STATE["stt"], "error": STATE["error"],
                             "voices": VOICES, "voice": resolve_voice(ARGS.voice)})
        else:
            self.send_error(404)

    def do_POST(self):
        if not self._auth():
            return
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length) if length else b""
        if self.path == "/tts":
            self._tts(body)
        elif self.path == "/stt":
            self._stt(body)
        else:
            self.send_error(404)

    def _tts(self, body: bytes) -> None:
        if TTS is None:
            self._json(503, {"error": STATE["tts"]})
            return
        req = json.loads(body or b"{}")
        text = (req.get("text") or "").strip()
        if not text:
            self._json(400, {"error": "empty text"})
            return
        voice = resolve_voice(req.get("voice"))
        speed = float(req.get("speed") or 1.0)
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("X-Sample-Rate", str(SAMPLE_RATE))
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        with TTS_LOCK:
            try:
                for r in TTS.generate(text=text, voice=voice, speed=max(0.5, min(2.0, speed)),
                                      lang_code=voice[0], split_pattern=SPLIT):
                    data = np.asarray(r.audio, dtype="<f4").tobytes()
                    try:
                        self.wfile.write(f"{len(data):X}\r\n".encode() + data + b"\r\n")
                        self.wfile.flush()
                    except (BrokenPipeError, ConnectionResetError):
                        break  # the app stopped playback: stop generating
            except Exception:  # noqa: BLE001
                log.exception("tts failed")
        try:
            self.wfile.write(b"0\r\n\r\n")
        except (BrokenPipeError, ConnectionResetError):
            pass

    def _stt(self, body: bytes) -> None:
        if STT is None:
            self._json(503, {"error": STATE["stt"]})
            return
        pcm = np.frombuffer(body, dtype="<f4")
        vocab = self.headers.get("X-Vocabulary", "").strip()
        lang = "en" if ARGS.whisper.endswith(".en") else None
        with STT_LOCK, np.errstate(divide="ignore", over="ignore", invalid="ignore"):
            segs, info = STT.transcribe(pcm, language=lang, beam_size=1, temperature=0.0, condition_on_previous_text=False,
                                        initial_prompt=("Vocabulary: " + vocab) if vocab and pcm.size > 800 else None)
            text = " ".join(s.text.strip() for s in segs).strip()
        self._json(200, {"text": text, "language": getattr(info, "language", "en")})


def install() -> None:
    """Fetches the model and every voice, and says one word to prove it works."""
    from mlx_audio.tts.utils import load_model

    for _ in load_model(KOKORO_REPO).generate(text="Hi.", voice="af_heart", lang_code="a"):
        pass


def main() -> None:
    global ARGS
    if sys.argv[1:] == ["--install"]:
        install()
        return
    p = argparse.ArgumentParser()
    p.add_argument("--port", type=int, default=8767)
    p.add_argument("--token", required=True)
    p.add_argument("--voice", default="af_heart")
    p.add_argument("--whisper", default="small.en")
    p.add_argument("--no-stt", action="store_true", help="skip Whisper (the app uses Apple's recognizer)")
    ARGS = p.parse_args()
    os.environ.setdefault("TOKENIZERS_PARALLELISM", "false")
    logging.basicConfig(level=logging.INFO, format="%(asctime)s voice %(message)s")
    threading.Thread(target=load_engines, daemon=True).start()
    # Exit when the app that started us goes away (even if it was force-quit).
    parent = os.getppid()

    def watch_parent() -> None:
        while True:
            time.sleep(2)
            if os.getppid() != parent:
                os._exit(0)

    threading.Thread(target=watch_parent, daemon=True).start()
    server = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Handler)
    server.daemon_threads = True
    log.info("listening on 127.0.0.1:%d", ARGS.port)
    server.serve_forever()


if __name__ == "__main__":
    main()
