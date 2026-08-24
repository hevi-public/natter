"""Persistent TTS worker: loads an MLX TTS model once, then serves requests
over stdin/stdout as JSON lines.

Request:  {"text": "...", "voice": "af_heart"}
Response: {"path": "/tmp/….wav"} or {"error": "..."}

Started by speechtest's chat command so per-sentence synthesis skips the
process-spawn + model-load cost (~2-4s) and only pays generation time.
"""

import contextlib
import json
import os
import sys
import tempfile
import uuid


def main() -> None:
    model_repo = sys.argv[1] if len(sys.argv) > 1 else "mlx-community/Kokoro-82M-bf16"
    default_voice = sys.argv[2] if len(sys.argv) > 2 else None

    # Import after arg parsing so a bad invocation fails fast.
    import numpy as np
    import soundfile as sf
    from mlx_audio.tts.utils import load_model

    # The model chatters on stdout, which is our protocol channel — keep every
    # model call wrapped so its prints land on stderr instead.
    def generate(**kwargs):
        with contextlib.redirect_stdout(sys.stderr):
            return list(model.generate(**kwargs))

    with contextlib.redirect_stdout(sys.stderr):
        model = load_model(model_repo)
        # Warm the pipeline now so the first real sentence is fast.
        warmup = {"text": "Ready."}
        if default_voice:
            warmup["voice"] = default_voice
        try:
            generate(**warmup)
        except Exception:
            pass

    out_dir = tempfile.mkdtemp(prefix="speechtest-tts-")
    print(json.dumps({"ready": True}), flush=True)

    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            request = json.loads(line)
            kwargs = {"text": request["text"]}
            if request.get("voice"):
                kwargs["voice"] = request["voice"]
            segments = generate(**kwargs)
            if not segments:
                print(json.dumps({"error": "no audio generated"}), flush=True)
                continue
            audio = np.concatenate([np.asarray(segment.audio) for segment in segments])
            sample_rate = getattr(model, "sample_rate", 24000)
            path = os.path.join(out_dir, f"tts-{uuid.uuid4().hex}.wav")
            sf.write(path, audio, sample_rate)
            print(json.dumps({"path": path}), flush=True)
        except Exception as exc:  # keep serving after a bad request
            print(json.dumps({"error": str(exc)}), flush=True)


if __name__ == "__main__":
    main()
