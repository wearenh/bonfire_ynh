#!/usr/bin/env python3
"""Merge a rendered YunoHost env template onto a live env file.

Live assignments win, so secrets and admin edits survive an upgrade.
--force always writes that value.
--from-rendered writes the rendered template's value when the template
has that key (current YunoHost settings: port, database, and so on).
Keys that exist only in the rendered template are appended.

Does not print file contents.
"""

import argparse
import os
import re
import sys
import tempfile

ASSIGN = re.compile(
    r"^(\s*(?:export\s+)?)([A-Za-z_][A-Za-z0-9_]*)(\s*=\s*)(.*)$"
)
KEY = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


def fail(message):
    print(message, file=sys.stderr)
    sys.exit(1)


def parse_force(raw):
    if "=" not in raw:
        fail("--force expects KEY=VALUE")
    key, value = raw.split("=", 1)
    if not KEY.match(key):
        fail("--force key is not an env name")
    if "\n" in value or "\r" in value:
        fail("--force value must be a single line")
    return key, value


def read_lines(path):
    with open(path, "r", encoding="utf-8") as handle:
        return handle.read().splitlines()


def assignments(lines):
    """Last assignment wins. Comments and blanks are ignored."""
    found = {}
    for line in lines:
        match = ASSIGN.match(line)
        if match:
            found[match.group(2)] = match.group(4)
    return found


def rewrite(lines, forces, from_rendered, rendered_values):
    seen = set()
    out = []
    for line in lines:
        match = ASSIGN.match(line)
        if not match:
            out.append(line)
            continue
        key = match.group(2)
        prefix = match.group(1) + key + match.group(3)
        if key in forces:
            out.append(prefix + forces[key])
        elif key in from_rendered and key in rendered_values:
            out.append(prefix + rendered_values[key])
        else:
            out.append(line)
        seen.add(key)

    missing = []
    for key, value in rendered_values.items():
        if key in seen or key in forces:
            continue
        missing.append(f"{key}={value}")
    for key, value in forces.items():
        if key not in seen:
            missing.append(f"{key}={value}")
    if missing:
        if out and out[-1] != "":
            out.append("")
        out.extend(missing)
    return out


def write_atomic(path, lines):
    directory = os.path.dirname(path) or "."
    fd, tmp = tempfile.mkstemp(prefix=".env.", dir=directory)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write("\n".join(lines))
            if lines:
                handle.write("\n")
        os.chmod(tmp, 0o640)
        os.replace(tmp, path)
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--live", required=True)
    parser.add_argument("--rendered", required=True)
    parser.add_argument("--force", action="append", default=[])
    parser.add_argument("--from-rendered", action="append", default=[])
    args = parser.parse_args()

    if os.path.islink(args.live):
        fail("refusing to merge onto a symlink")
    if not os.path.isfile(args.rendered):
        fail("rendered env file is missing")

    forces = {}
    for raw in args.force:
        key, value = parse_force(raw)
        forces[key] = value

    from_rendered = set()
    for key in args.from_rendered:
        if not KEY.match(key):
            fail("--from-rendered key is not an env name")
        from_rendered.add(key)

    rendered_lines = read_lines(args.rendered)
    rendered_values = assignments(rendered_lines)
    if os.path.isfile(args.live):
        base = read_lines(args.live)
    else:
        base = list(rendered_lines)

    write_atomic(args.live, rewrite(base, forces, from_rendered, rendered_values))


if __name__ == "__main__":
    main()
