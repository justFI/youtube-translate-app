#!/bin/zsh
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"

echo "==> 1. Creating Python virtual environment (.venv)..."
python3 -m venv .venv
.venv/bin/pip install --upgrade pip

echo "==> 2. Installing offline speech (faster-whisper) & translation (Argos OPUS-MT) packages..."
.venv/bin/pip install --only-binary=:all: "sentencepiece<=0.2.0" ctranslate2 tokenizers huggingface_hub socksio
.venv/bin/pip install minisbd packaging sacremoses
.venv/bin/pip install --no-deps argostranslate faster-whisper

echo "==> 3. Downloading Argos Translate en->zh offline model..."
ARGOS_CHUNK_TYPE=MINISBD .venv/bin/python3 -c '
import sys, types
sys.modules.setdefault("stanza", types.ModuleType("stanza"))
import argostranslate.package
argostranslate.package.update_package_index()
pkgs = argostranslate.package.get_available_packages()
p = next(x for x in pkgs if x.from_code == "en" and x.to_code == "zh")
path = p.download()
argostranslate.package.install_from_path(path)
print("Argos en->zh model installed!")
'

echo "==> Setup complete! Next run: ./Scripts/build_app.sh"
