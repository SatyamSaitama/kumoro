"""Kumoro voice sidecar.

Serves Microsoft VibeVoice-Realtime (TTS) and faster-whisper (STT) over HTTP on 127.0.0.1,
reusing the engine classes from the PersonalAI project. Started and stopped by the app.

  GET  /health            -> {"ok", "tts", "stt", "voices", "voice"}
  POST /tts  {"text","voice"} -> chunked float32 little-endian PCM, 24 kHz mono
  POST /stt  <float32 PCM 16 kHz mono> -> {"text"}

Every request must carry X-Companion-Token. Nothing is written to disk.
"""

from __future__ import annotations

import argparse
import json
import logging
import os
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import numpy as np

log = logging.getLogger("voice")

TTS = None
STT = None
TTS_LOCK = threading.Lock()
STT_LOCK = threading.Lock()
STATE = {"tts": "loading", "stt": "loading", "error": None}
ARGS = None


def load_engines() -> None:
    global TTS, STT
    try:
        from assistant.stt.faster_whisper_engine import FasterWhisperSTT

        stt = FasterWhisperSTT(model=ARGS.whisper, device="cpu", compute_type="int8", language="en" if ARGS.whisper.endswith(".en") else None)
        stt.load()
        STT = stt
        STATE["stt"] = "ready"
        log.info("whisper ready")
    except Exception as e:  # noqa: BLE001
        STATE["stt"] = "error"
        STATE["error"] = f"whisper: {e}"
        log.exception("whisper failed")
    try:
        from assistant.tts.vibevoice_engine import VibeVoiceTTS

        repo = os.path.join(ARGS.personalai, "core", "vendor", "VibeVoice")
        tts = VibeVoiceTTS(repo_path=repo if os.path.isdir(repo) else None, voice=ARGS.voice, ddpm_steps=ARGS.steps)
        tts.load()
        try:
            tts.preload_voices()
        except Exception:  # noqa: BLE001
            pass
        t0 = time.time()
        tts.warmup()
        log.info("vibevoice warm in %.1fs", time.time() - t0)
        TTS = tts
        STATE["tts"] = "ready"
    except Exception as e:  # noqa: BLE001
        STATE["tts"] = "error"
        STATE["error"] = f"vibevoice: {e}"
        log.exception("vibevoice failed")


def voices() -> list[str]:
    if TTS is None:
        return []
    try:
        names = sorted({k.split("_")[0].split("-")[-1].capitalize() for k in TTS.available_voices() if k.startswith("en-")})
        return names
    except Exception:  # noqa: BLE001
        return []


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
                             "voices": voices(), "voice": getattr(TTS, "voice", ARGS.voice)})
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
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("X-Sample-Rate", str(TTS.sample_rate))
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        stopped = {"v": False}
        with TTS_LOCK:
            voice = req.get("voice")
            if voice:
                TTS.set_voice(voice)
            try:
                for chunk in TTS.stream(text, should_stop=lambda: stopped["v"]):
                    data = np.asarray(chunk, dtype="<f4").tobytes()
                    try:
                        self.wfile.write(f"{len(data):X}\r\n".encode() + data + b"\r\n")
                        self.wfile.flush()
                    except (BrokenPipeError, ConnectionResetError):
                        stopped["v"] = True  # the app stopped playback: abort generation
                        break
            finally:
                if voice:
                    TTS.reset_voice()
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
        with STT_LOCK:
            if vocab and getattr(STT, "_model", None) is not None and pcm.size > 800:
                # Bias spelling toward the user's words (names, jargon) via Whisper's initial prompt.
                with np.errstate(divide="ignore", over="ignore", invalid="ignore"):
                    segs, info = STT._model.transcribe(pcm, language=STT.language, beam_size=1, temperature=0.0,
                                                       condition_on_previous_text=False, initial_prompt="Vocabulary: " + vocab)
                    text = " ".join(s.text.strip() for s in segs).strip()
                self._json(200, {"text": text, "language": getattr(info, "language", "en")})
                return
            t = STT.transcribe(pcm)
        self._json(200, {"text": t.text, "language": t.language})


def main() -> None:
    global ARGS
    p = argparse.ArgumentParser()
    p.add_argument("--port", type=int, default=8767)
    p.add_argument("--token", required=True)
    p.add_argument("--personalai", required=True)
    p.add_argument("--voice", default="Emma")
    p.add_argument("--whisper", default="small.en")
    p.add_argument("--steps", type=int, default=5)
    ARGS = p.parse_args()
    sys.path.insert(0, os.path.join(ARGS.personalai, "core"))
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
    log.info("listening on 127.0.0.1:%d", ARGS.port)
    server.serve_forever()


if __name__ == "__main__":
    main()
