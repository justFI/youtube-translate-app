#!/usr/bin/env python3
"""Persistent offline English speech-to-text worker powered by faster-whisper (CTranslate2)."""

import collections
import json
import os
import sys
import threading
import time
import types
import numpy as np

# We pass 16kHz mono float32 numpy arrays directly from Swift, so PyAV is never needed.
try:
    import av  # noqa: F401
except ImportError:
    sys.modules["av"] = types.ModuleType("av")

SAMPLE_RATE = 16000
CHUNK_SAMPLES = 1600             # 100 ms per chunk
CHUNK_BYTES = CHUNK_SAMPLES * 4  # float32

PRE_ROLL_CHUNKS = 3              # 0.3s pre-roll so word starts are not clipped
SILENCE_COMMIT_SEC = 0.65        # commit after 0.65s of quiet
PARTIAL_INTERVAL_SEC = 1.4       # refresh live subtitle every ~1.4s while talking
MAX_UTTERANCE_SEC = 5.0          # force commit for fast non-stop YouTube speakers
MAX_BUFFER_CHUNKS = 90           # hard cap (9s) so worker can never lag behind real time
OVERLAP_SEC = 0.2                # keep 0.2s tail on forced mid-speech split
MIN_SPEECH_SEC = 0.4             # ignore tiny clicks/pops

# Common Whisper hallucinations on pure background noise / music
HALLUCINATIONS = {
    "thank you.", "thank you", "thanks for watching.", "thanks for watching",
    "thank you for watching.", "thank you for watching", "you", "you.",
    "bye.", "bye", "okay.", "ok.", "hmm.", "uh.", "um.", "music", "[music]",
    "...", ".", ",", "!", "?", "subs by", "subtitles by",
}


def emit(payload: dict) -> None:
    sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def clean_text(text: str) -> str:
    text = " ".join(text.strip().split())
    if not text:
        return ""
    if text.lower() in HALLUCINATIONS:
        return ""
    return text


def transcribe_array(model, audio: np.ndarray, is_final: bool) -> str:
    if audio.size < int(SAMPLE_RATE * 0.3):
        return ""
    # Sanitize any non-finite samples just in case
    if not np.isfinite(audio).all():
        audio = np.nan_to_num(audio, nan=0.0, posinf=0.0, neginf=0.0).astype(np.float32)

    peak = float(np.max(np.abs(audio)))
    if peak < 0.004:
        return ""
    if peak < 0.12:
        gain = min(5.0, 0.25 / max(peak, 1e-5))
        audio = np.clip(audio * gain, -1.0, 1.0).astype(np.float32)

    segments, _ = model.transcribe(
        audio,
        language="en",
        beam_size=1,
        best_of=1,
        temperature=0.0,
        condition_on_previous_text=False,
        vad_filter=True,
        vad_parameters={"min_silence_duration_ms": 300, "threshold": 0.38},
        no_speech_threshold=0.65 if is_final else 0.72,
    )
    parts = []
    for seg in segments:
        if seg.no_speech_prob > 0.78:
            continue
        t = seg.text.strip()
        if t:
            parts.append(t)
    return clean_text(" ".join(parts))


def main() -> None:
    model_name = os.environ.get("WHISPER_MODEL", "tiny.en")
    model_dir = os.environ.get("WHISPER_CACHE_DIR", os.path.expanduser("~/.local/share/whisper-models"))
    os.makedirs(model_dir, exist_ok=True)

    try:
        emit({"event": "status", "message": "正在加载本地离线英文语音模型..."})
        from faster_whisper import WhisperModel

        has_cached_model = any(
            name.startswith("models--Systran--faster-whisper-")
            for name in os.listdir(model_dir)
        )
        # Keep CPU usage cool & responsive (2 threads is ~350ms on Intel i7 without pegging all cores)
        threads = 2
        try:
            model = WhisperModel(
                model_name,
                device="cpu",
                compute_type="int8",
                cpu_threads=threads,
                download_root=model_dir,
                local_files_only=has_cached_model,
            )
        except Exception:
            model = WhisperModel(
                model_name,
                device="cpu",
                compute_type="int8",
                cpu_threads=threads,
                download_root=model_dir,
                local_files_only=False,
            )
        _ = list(model.transcribe(np.zeros(8000, dtype=np.float32), language="en", beam_size=1)[0])
        emit({"event": "ready", "message": "本地离线英文识别已就绪"})
    except Exception as exc:
        emit({"event": "error", "message": f"本地语音模型加载失败：{exc}"})
        sys.exit(1)

    lock = threading.Lock()
    pre_roll = collections.deque(maxlen=PRE_ROLL_CHUNKS)
    utterance_chunks = []
    in_speech = False
    silence_chunks = 0
    speech_chunks = 0
    noise_floor = 0.004
    eof_reached = False
    session_epoch = 0
    last_partial_time = 0.0
    last_partial_text = ""

    def reset_state_locked():
        nonlocal in_speech, silence_chunks, speech_chunks, noise_floor, session_epoch, last_partial_text
        pre_roll.clear()
        utterance_chunks.clear()
        in_speech = False
        silence_chunks = 0
        speech_chunks = 0
        noise_floor = 0.004
        last_partial_text = ""
        session_epoch += 1

    def reader_loop():
        nonlocal in_speech, silence_chunks, speech_chunks, noise_floor, eof_reached
        stdin_buf = sys.stdin.buffer
        pending = bytearray()
        while True:
            data = stdin_buf.read(CHUNK_BYTES)
            if not data:
                with lock:
                    eof_reached = True
                break
            pending.extend(data)
            while len(pending) >= CHUNK_BYTES:
                raw = bytes(pending[:CHUNK_BYTES])
                del pending[:CHUNK_BYTES]
                chunk = np.frombuffer(raw, dtype=np.float32).copy()

                # Sentinel reset frame: Swift sends a chunk of NaN floats when pausing/resuming
                if np.isnan(chunk).any():
                    with lock:
                        reset_state_locked()
                    continue

                rms = float(np.sqrt(np.mean(chunk * chunk) + 1e-12))

                with lock:
                    threshold = max(0.005, min(0.018, noise_floor * 2.0))
                    if rms >= threshold:
                        if not in_speech:
                            in_speech = True
                            utterance_chunks.extend(pre_roll)
                            pre_roll.clear()
                        utterance_chunks.append(chunk)
                        speech_chunks += 1
                        silence_chunks = 0
                    else:
                        noise_floor = min(0.009, noise_floor * 0.96 + rms * 0.04)
                        if in_speech:
                            utterance_chunks.append(chunk)
                            silence_chunks += 1
                        else:
                            pre_roll.append(chunk)

                    # Hard bound so the worker never falls behind real-time playback
                    if len(utterance_chunks) > MAX_BUFFER_CHUNKS:
                        excess = len(utterance_chunks) - MAX_BUFFER_CHUNKS
                        del utterance_chunks[:excess]
                        speech_chunks = max(0, speech_chunks - excess)

    reader = threading.Thread(target=reader_loop, daemon=True)
    reader.start()

    while True:
        time.sleep(0.12)
        now = time.monotonic()
        audio_to_finalize = None
        audio_for_partial = None
        captured_epoch = 0
        should_exit = False

        with lock:
            captured_epoch = session_epoch
            total_sec = len(utterance_chunks) * 0.1
            speech_sec = speech_chunks * 0.1
            silence_sec = silence_chunks * 0.1

            if eof_reached:
                if utterance_chunks and speech_sec >= MIN_SPEECH_SEC:
                    audio_to_finalize = np.concatenate(utterance_chunks)
                utterance_chunks.clear()
                should_exit = True
            elif in_speech and (silence_sec >= SILENCE_COMMIT_SEC or total_sec >= MAX_UTTERANCE_SEC):
                forced_split = (total_sec >= MAX_UTTERANCE_SEC and silence_sec < SILENCE_COMMIT_SEC)
                if speech_sec >= MIN_SPEECH_SEC:
                    audio_to_finalize = np.concatenate(utterance_chunks)
                if forced_split:
                    keep_chunks = max(1, int(OVERLAP_SEC / 0.1))
                    tail = utterance_chunks[-keep_chunks:]
                    utterance_chunks = list(tail)
                    speech_chunks = len(tail)
                    silence_chunks = 0
                else:
                    utterance_chunks.clear()
                    in_speech = False
                    speech_chunks = 0
                    silence_chunks = 0
                last_partial_time = now
                last_partial_text = ""
            elif (
                in_speech
                and speech_sec >= 0.8
                and total_sec < (MAX_UTTERANCE_SEC - 0.8)
                and (now - last_partial_time) >= PARTIAL_INTERVAL_SEC
            ):
                audio_for_partial = np.concatenate(utterance_chunks)
                last_partial_time = now

        if audio_to_finalize is not None:
            try:
                text = transcribe_array(model, audio_to_finalize, is_final=True)
                with lock:
                    still_same_session = (session_epoch == captured_epoch)
                if still_same_session:
                    if text:
                        emit({"event": "final", "text": text})
                    else:
                        emit({"event": "partial", "text": ""})
            except Exception as exc:
                emit({"event": "status", "message": f"识别重试中：{exc}"})
        elif audio_for_partial is not None:
            try:
                text = transcribe_array(model, audio_for_partial, is_final=False)
                with lock:
                    still_same_session = (session_epoch == captured_epoch)
                if still_same_session and text and text != last_partial_text:
                    last_partial_text = text
                    emit({"event": "partial", "text": text})
            except Exception:
                pass

        if should_exit:
            break


if __name__ == "__main__":
    main()
