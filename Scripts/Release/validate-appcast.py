#!/usr/bin/env python3
"""Validate Sparkle 2 appcast XML metadata, monotonic build number, HTTPS domain, and archive integrity (UP-08)."""
import argparse
import pathlib
import sys
import urllib.parse
import xml.etree.ElementTree as ET

NS = {"sparkle": "http://www.andymatuschak.org/xml-namespaces/sparkle"}


def validate(xml_path: pathlib.Path, expected_host: str, min_build: int, archive_path: pathlib.Path | None = None):
    tree = ET.parse(xml_path)
    root = tree.getroot()
    channel = root.find("channel")
    if channel is None:
        raise ValueError("Missing <channel> element")

    items = channel.findall("item")
    if not items:
        raise ValueError("Appcast contains no <item> entries")

    seen_builds = set()
    highest_build = -1
    for item in items:
        ver_el = item.find("sparkle:version", NS)
        short_el = item.find("sparkle:shortVersionString", NS)
        min_sys_el = item.find("sparkle:minimumSystemVersion", NS)
        enc = item.find("enclosure")
        if ver_el is None or short_el is None or min_sys_el is None or enc is None:
            raise ValueError("Missing required Sparkle metadata or <enclosure>")

        build = int((ver_el.text or "").strip())
        if build in seen_builds:
            raise ValueError(f"Duplicate sparkle:version {build}")
        seen_builds.add(build)
        if build > highest_build:
            highest_build = build

        min_sys = (min_sys_el.text or "").strip()
        if not min_sys.startswith("14.0"):
            raise ValueError(f"Unexpected sparkle:minimumSystemVersion: {min_sys}")

        url = enc.attrib.get("url", "")
        parsed = urllib.parse.urlparse(url)
        if parsed.scheme != "https":
            raise ValueError(f"Non-HTTPS enclosure URL rejected: {url}")
        if expected_host and parsed.hostname != expected_host:
            raise ValueError(f"Foreign host rejected: {parsed.hostname} != {expected_host}")

        length = int(enc.attrib.get("length", "0"))
        if length <= 0:
            raise ValueError("Enclosure length must be > 0")

        ed_sig = enc.attrib.get(f"{{{NS['sparkle']}}}edSignature", "").strip()
        if not ed_sig:
            raise ValueError("Missing sparkle:edSignature")

        if archive_path is not None and archive_path.name == pathlib.Path(parsed.path).name:
            actual_size = archive_path.stat().st_size
            if actual_size != length:
                raise ValueError(f"Archive size mismatch: xml={length} actual={actual_size}")

    if highest_build <= min_build:
        raise ValueError(f"Non-monotonic build number: highest={highest_build} <= previous={min_build}")

    return highest_build


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("appcast", type=pathlib.Path)
    ap.add_argument("--expected-host", default="dockerun.com")
    ap.add_argument("--previous-build", type=int, default=0)
    ap.add_argument("--archive", type=pathlib.Path, default=None)
    args = ap.parse_args()
    try:
        highest = validate(args.appcast, args.expected_host, args.previous_build, args.archive)
        print(f"Appcast valid: highestBuild={highest} host={args.expected_host}")
    except Exception as exc:
        sys.exit(f"Appcast validation failed: {exc}")


if __name__ == "__main__":
    main()
