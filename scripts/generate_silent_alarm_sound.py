#!/usr/bin/env python3
"""音を鳴らさないアラームに使う無音の音源 (Alarmify/Shared/SilentAlarm.caf) を生成する。

AlarmKit に音を消す指定は無いため、無音のファイルをアラームの音に指定する (#288)。
同じ入力から同じ音源を作り直すだけで冪等。生成物は git 管理し、Alarmify.xcodeproj のリソースに登録している。

使い方:
    python3 scripts/generate_silent_alarm_sound.py

依存: macOS 標準の afconvert (WAV -> CAF 変換)
"""

import subprocess
import tempfile
import wave
from pathlib import Path

# 無音に帯域は要らないため、ファイルを小さくできる 16kHz にする
SAMPLE_RATE = 16000
# 実機で無音になることを確かめた長さ (#288)
DURATION_SECONDS = 5
OUTPUT_PATH = Path(__file__).resolve().parent.parent / "Alarmify" / "Shared" / "SilentAlarm.caf"


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        wav_path = Path(directory) / "sound.wav"
        with wave.open(str(wav_path), "wb") as wav_file:
            wav_file.setnchannels(1)
            wav_file.setsampwidth(2)
            wav_file.setframerate(SAMPLE_RATE)
            wav_file.writeframes(bytes(2 * SAMPLE_RATE * DURATION_SECONDS))
        subprocess.run(["afconvert", "-f", "caff", "-d", "LEI16", str(wav_path), str(OUTPUT_PATH)], check=True)
