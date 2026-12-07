#!/usr/bin/env python3
# fork: Bandit 1.11+ closes compressed LiveView frames, and PHX_COMPRESS_* is not read when a release boots

"""Idempotently disable websocket compression on the Bandit branch of runtime.exs."""

import sys
from pathlib import Path

NEEDLE = "http_options: [\n            compress: phx_compress?\n          ]"
INSERT = (
    "http_options: [\n"
    "            compress: phx_compress?\n"
    "          ],\n"
    "          # fork: disable Bandit websocket compression so LiveView sockets stay up\n"
    "          websocket_options: [compress: false]"
)
DONE = "websocket_options: [compress: false]"


def patch(text, path):
    if DONE in text:
        return text
    if "websocket_options:" in text:
        sys.exit("%s: websocket_options is already set to something else" % path)
    if text.count(NEEDLE) != 1:
        sys.exit("%s: Bandit http_options block was not found once" % path)
    return text.replace(NEEDLE, INSERT, 1)


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: _patch_bandit_runtime.py INSTALL_DIR")
    root = Path(sys.argv[1])
    files = sorted((root / "releases").glob("*/runtime.exs"))
    if not files:
        sys.exit("no releases/*/runtime.exs under %s" % root)
    for path in files:
        updated = patch(path.read_text(encoding="utf-8"), path)
        if DONE not in updated or updated.count(DONE) != 1:
            sys.exit("%s: patch did not leave exactly one websocket_options line" % path)
        path.write_text(updated, encoding="utf-8")


if __name__ == "__main__":
    main()
