#!/usr/bin/env python3
"""Persistent offline EN->ZH translation worker powered by Argos Translate (OPUS-MT)."""

import json
import os
import sys
import time
import types

# Use lightweight MiniSBD sentence splitter so we don't need PyTorch/stanza.
os.environ.setdefault("ARGOS_CHUNK_TYPE", "MINISBD")
try:
    import stanza  # noqa: F401
except ImportError:
    sys.modules["stanza"] = types.ModuleType("stanza")


def emit(payload: dict) -> None:
    sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def load_translator(auto_install: bool = False):
    import argostranslate.package
    import argostranslate.translate

    def find_translation():
        installed_languages = argostranslate.translate.get_installed_languages()
        en_lang = next((lang for lang in installed_languages if lang.code == "en"), None)
        zh_lang = next((lang for lang in installed_languages if lang.code in ("zh", "zt", "zh_CN")), None)
        if en_lang and zh_lang:
            return en_lang.get_translation(zh_lang)
        return None

    translation = find_translation()
    if translation is None and auto_install:
        emit({"event": "status", "message": "正在下载离线翻译语言包（首次使用仅需下载一次）..."})
        argostranslate.package.update_package_index()
        available = argostranslate.package.get_available_packages()
        pkg = next(
            (p for p in available if p.from_code == "en" and p.to_code == "zh"),
            None,
        )
        if pkg is None:
            raise RuntimeError("未找到英译中离线语言包")
        download_path = pkg.download()
        argostranslate.package.install_from_path(download_path)
        translation = find_translation()

    if translation is None:
        raise RuntimeError("尚未安装英译中离线语言包，请在设置中点击下载或运行安装脚本。")

    # Warm up the underlying CTranslate2 model so the first subtitle is instant.
    _ = translation.translate("Hello.")
    return translation


def main() -> None:
    auto_install = "--auto-install" in sys.argv
    try:
        emit({"event": "status", "message": "正在加载本地离线翻译模型..."})
        translator = load_translator(auto_install=auto_install)
        emit({"event": "ready", "message": "离线翻译模型已就绪"})
    except Exception as exc:
        emit({"event": "error", "message": str(exc)})
        sys.exit(1)

    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line:
            continue
        req_id = ""
        try:
            req = json.loads(line)
            req_id = str(req.get("id", ""))
            if req.get("cmd") == "quit":
                break
            text = str(req.get("text", "")).strip()
            if not text:
                emit({"id": req_id, "translated": "", "ms": 0})
                continue
            t0 = time.perf_counter()
            translated = translator.translate(text).strip()
            elapsed_ms = int((time.perf_counter() - t0) * 1000)
            emit({"id": req_id, "translated": translated, "ms": elapsed_ms})
        except Exception as exc:
            emit({"id": req_id, "error": str(exc)})


if __name__ == "__main__":
    main()
