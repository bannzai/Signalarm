#!/usr/bin/env python3
"""開発者メニューの音の確認で使う音源 (Alarmify/Debug/Sounds/*.caf) を生成する。

無音のファイルと 5 秒の音のファイルを AlarmKit がどう鳴らすかを実機で確かめるための音源 (#288)。
同じ入力から同じ音源を作り直すだけで冪等。生成物は git 管理し、Alarmify.xcodeproj のリソースに登録している。

使い方:
    python3 scripts/generate_debug_alarm_sounds.py

依存: macOS 標準の afconvert (WAV -> CAF 変換)
"""

import array
import math
import subprocess
import tempfile
import wave
from pathlib import Path

# 確認用の音に広い帯域は要らないため、ファイルを小さくできる 16kHz にする
SAMPLE_RATE = 16000
# ド・レ・ミ・ファ・ソ (C5〜G5)。1 秒ごとに高くなるため、鳴り終わったのか先頭から繰り返したのかを耳で区別できる
FREQUENCIES = [523.25, 587.33, 659.26, 698.46, 783.99]
# 最大振幅の 6 割。音割れを避けつつ、他の音と聞き分けられる大きさにする
AMPLITUDE = 0.6
# 音の境目で波形が途切れるとノイズが出るため、前後 20ms で音量を上げ下げする
FADE_SECONDS = 0.02
OUTPUT_DIR = Path(__file__).resolve().parent.parent / "Alarmify" / "Debug" / "Sounds"


def tone(frequency: float) -> list[int]:
    """指定した高さの音を 1 秒分、16bit の標本値で返す。"""
    return [
        int(32767 * AMPLITUDE * min(1.0, i / SAMPLE_RATE / FADE_SECONDS, (SAMPLE_RATE - i) / SAMPLE_RATE / FADE_SECONDS)
            * math.sin(2 * math.pi * frequency * i / SAMPLE_RATE))
        for i in range(SAMPLE_RATE)
    ]


def write_caf(samples: list[int], file_name: str) -> None:
    """標本値を CAF (16bit mono) にして OUTPUT_DIR へ書く。同名のファイルは上書きする。"""
    with tempfile.TemporaryDirectory() as directory:
        wav_path = Path(directory) / "sound.wav"
        with wave.open(str(wav_path), "wb") as wav_file:
            wav_file.setnchannels(1)
            wav_file.setsampwidth(2)
            wav_file.setframerate(SAMPLE_RATE)
            wav_file.writeframes(array.array("h", samples).tobytes())
        subprocess.run(["afconvert", "-f", "caff", "-d", "LEI16", str(wav_path), str(OUTPUT_DIR / file_name)], check=True)


if __name__ == "__main__":
    OUTPUT_DIR.mkdir(parents=True, exist_ok=True)
    # 5 秒の音と同じ長さにし、2 つの確認で音の有無だけが違うようにする
    write_caf([0] * SAMPLE_RATE * len(FREQUENCIES), "DebugAlarmSilent.caf")
    write_caf([sample for frequency in FREQUENCIES for sample in tone(frequency)], "DebugAlarmFiveSeconds.caf")
