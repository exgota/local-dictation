#!/usr/bin/env python3
"""Prepare a signed appcast that adds new releases to the published one. Nothing is uploaded.

Sparkle's generate_appcast points every item it rewrites at the new download prefix, which breaks older releases'
archive links. So it runs on a folder holding only the new archives, and the published feed's items are then kept
byte for byte after the new ones before the whole feed is signed again.
"""

import argparse
import base64
import html
from pathlib import Path
import plistlib
import re
import subprocess
import xml.etree.ElementTree as ElementTree
import zipfile


ROOT = Path(__file__).resolve().parent.parent
SPARKLE_NAMESPACE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def feed_items(text):
    return ElementTree.fromstring(text).findall("./channel/item")


def build_numbers(items):
    return [item.findtext(SPARKLE_NAMESPACE + "version") for item in items]


def extend_feed(fresh, published):
    """Insert the published items, unchanged, after the fresh feed's new items."""
    first_item = published.index("<item>")
    start = published.rfind("\n", 0, first_item) + 1
    end = published.rindex("</item>") + len("</item>")
    insertion = fresh.rindex("</item>") + len("</item>")
    merged = fresh[:insertion] + "\n" + published[start:end] + fresh[insertion:]
    merged_items, published_items = feed_items(merged), feed_items(published)
    new_count = len(feed_items(fresh))
    if build_numbers(merged_items) != build_numbers(feed_items(fresh)) + build_numbers(published_items):
        raise SystemExit("The extended feed does not list the new items followed by the published ones.")
    for kept, original in zip(merged_items[new_count:], published_items):
        # Only the whitespace after the last item may differ; it comes from the fresh feed.
        if ElementTree.tostring(kept).strip() != ElementTree.tostring(original).strip():
            raise SystemExit("A published item changed while extending the feed.")
    return merged


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="Folder containing only the new release zip archives")
    parser.add_argument("--download-url-prefix", required=True, help="Final URL of the release assets, ending in /")
    parser.add_argument("--published-feed", type=Path, required=True,
                        help="The appcast.xml of the latest published release, downloaded unchanged")
    parser.add_argument("--generator", type=Path,
                        default=ROOT / ".build/artifacts/sparkle/Sparkle/bin/generate_appcast")
    parser.add_argument("--changelog", type=Path, default=ROOT / "CHANGELOG.md")
    arguments = parser.parse_args()
    directory = arguments.directory.resolve()
    archives = sorted(directory.glob("*.zip"))
    if not archives:
        parser.error("The release folder contains no zip archives.")
    if not arguments.generator.is_file():
        parser.error("Sparkle's generate_appcast is missing. Run swift package resolve first.")
    signer = arguments.generator.resolve().parent / "sign_update"
    if not signer.is_file():
        parser.error(f"Sparkle's sign_update is missing beside {arguments.generator}.")
    output = directory / "appcast.xml"
    if output.exists():
        parser.error(f"{output} already exists, and generate_appcast would merge it. Remove it first.")
    published = arguments.published_feed.read_text()
    published_builds = build_numbers(feed_items(published))
    if not published_builds or not all(build and build.isdigit() for build in published_builds):
        parser.error(f"{arguments.published_feed} has no items with numeric build numbers.")
    # Confirms the copy is the feed this key signed, before any of its items are carried forward.
    subprocess.run([str(signer), "--verify", str(arguments.published_feed)], check=True)
    sections = {}
    version = None
    for line in arguments.changelog.read_text().splitlines():
        if line.startswith("## "):
            match = re.match(r"## \[?(\d+(?:\.\d+)+)\]?(?:\s|$)", line)
            version = match.group(1) if match else None
            if version:
                sections[version] = []
        elif version:
            sections[version].append(line)
    notes = []
    builds = set()
    for archive in archives:
        with zipfile.ZipFile(archive) as contents:
            candidates = [name for name in contents.namelist()
                          if name.count("/") == 2 and name.endswith(".app/Contents/Info.plist")]
            if len(candidates) != 1:
                parser.error(f"{archive.name}: expected one application at the archive root.")
            information = plistlib.loads(contents.read(candidates[0]))
        if information.get("CFBundleIdentifier") != "com.exgota.LocalDictation":
            parser.error(f"{archive.name}: unexpected application identifier.")
        version = information.get("CFBundleShortVersionString")
        build = information.get("CFBundleVersion")
        if not build or build in builds:
            parser.error(f"{archive.name}: missing or duplicate CFBundleVersion.")
        if not build.isdigit() or int(build) <= max(map(int, published_builds)):
            parser.error(f"{archive.name}: build {build} must be above every published build "
                         f"({', '.join(published_builds)}).")
        builds.add(build)
        if version not in sections or not any(line.strip() for line in sections[version]):
            parser.error(f"{archive.name}: no changelog section for {version}.")
        try:
            public_key = base64.b64decode(information.get("SUPublicEDKey", ""), validate=True)
        except (ValueError, TypeError):
            public_key = b""
        if len(public_key) != 32:
            parser.error(f"{archive.name}: configure the Sparkle public key before preparing a release.")
        # Escaped plain text keeps every changelog word without interpreting untrusted HTML.
        text = "\n".join(sections[version]).strip()
        notes.append((archive.with_suffix(".html"),
                      f"<h2>Local Dictation {html.escape(version)}</h2>\n<pre style=\"white-space: pre-wrap\">"
                      f"{html.escape(text)}</pre>\n"))
    for path, contents in notes:
        path.write_text(contents)
    subprocess.run([str(arguments.generator.resolve()), "--download-url-prefix", arguments.download_url_prefix,
                    "--embed-release-notes", "--maximum-versions", "0", "--maximum-deltas", "0",
                    "-o", str(output), str(directory)], check=True)
    fresh = output.read_text()
    if sorted(build_numbers(feed_items(fresh))) != sorted(builds):
        raise SystemExit(f"generate_appcast wrote builds {build_numbers(feed_items(fresh))}, "
                         f"expected {sorted(builds)}.")
    output.write_text(extend_feed(fresh, published))
    # The feed signature covers the whole file, so it is made again after the published items are added.
    subprocess.run([str(signer), str(output)], check=True)
    subprocess.run([str(signer), "--verify", str(output)], check=True)
    print(f"Prepared {output}: builds {', '.join(sorted(builds, key=int, reverse=True))} before the published "
          f"{', '.join(published_builds)}. No files were published.")


if __name__ == "__main__":
    main()
