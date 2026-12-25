#!/usr/bin/python3 -I
"""Write OpenAI's published connector addresses as a Traefik allowlist. Keeps the old list on any doubt.

Usage: chatgpt-allowlist.py ROUTE_DIRECTORY...
"""
import ipaddress
import json
import os
from pathlib import Path
import sys
import urllib.request

SOURCE = "https://openai.com/chatgpt-connectors.json"


def ranges(raw):
    found = {ipaddress.ip_network(value) for entry in json.loads(raw)["prefixes"] for value in entry.values()}
    if not 50 <= len(found) <= 2000:
        raise ValueError(f"Unexpected number of ranges: {len(found)}")
    for net in found:
        if not net.is_global or net.prefixlen < (16 if net.version == 4 else 32):
            raise ValueError(f"Unexpected range: {net}")
    return [str(net) for version in (4, 6)
            for net in ipaddress.collapse_addresses(n for n in found if n.version == version)]


def main(folders):
    with urllib.request.urlopen(SOURCE, timeout=20) as reply:
        if not reply.url.startswith("https://openai.com/"):
            raise ValueError(f"Redirected to {reply.url}")
        allowed = ranges(reply.read(1_000_000))
    text = (f"# Generated from {SOURCE}. Do not edit.\n"
            f"[http.middlewares.pocket-chatgpt-only.ipAllowList]\n  sourceRange = {json.dumps(allowed)}\n")
    for folder in folders:
        target = Path(folder, "pocket-chatgpt-only.toml")
        if target.exists() and target.read_text() == text:
            continue
        # Traefik ignores the .tmp name, then sees one complete file.
        partial = target.with_suffix(".tmp")
        partial.write_text(text)
        partial.chmod(0o644)
        os.replace(partial, target)
        print(f"{target}: {len(allowed)} ranges")


if __name__ == "__main__":
    main(sys.argv[1:])
