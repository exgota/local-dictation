#!/usr/bin/env python3
"""Package pinned Hex cleanup for a macOS app Contents or SwiftPM products directory."""
import argparse
import gzip
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile


ROOT = Path(__file__).resolve().parents[1]
APPLICATION = "hex-3.6.0-macos-arm64.zip"
MODEL = "HexCleanupTagger-3-macos.zip"
ARCHIVES = {
    APPLICATION: ("v3.6.0", "e93c067320b4b2176d72b916e9b825f1aaaf3aaa0b1b34719d71cced0ef65786"),
    MODEL: ("model-cleanup-tagger-3", "7fe0c6d2d0330ad0ed7ceaf82c518cef4c04b12b28dfd12490a7dca9cdc1f603"),
}
MODEL_FILES = {
    "CleanupTaggerV3.mlpackage/Manifest.json": "d137bf614895cc2dc7f4301262bda4224e7d58fc2f3e01e2a40f2e2dd549d79f",
    "CleanupTaggerV3.mlpackage/Data/com.apple.CoreML/weights/weight.bin": "6da0249a9b495091686f5276652b0dc691174e1017f5b2419bc3e761cd981beb",
    "CleanupTaggerV3.mlpackage/Data/com.apple.CoreML/model.mlmodel": "5ef3cb44d2fa255e54448d52aa3592d284682381a573d55ac44cf37a247e3080",
    "runtime.json": "257880bae3920c19d96a77b5e81ed3024762b5f26c0d88775b7bc529e80b4d3c",
    "tokenizer.json": "688b8465db1b50e35d32988347ece2923244b57f4f00db0dffde1b51940ffcbe",
}
HELPER_DIGEST = "1163caffbd7b57636fd1a23ac317b8df7b8f9cce89418bac902bd8a06b99c6b4"


def verify(path, expected):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    if digest.hexdigest() != expected:
        raise ValueError(f"SHA-256 mismatch for {path}")


def verified_archive(directory, name, offline):
    path = directory / name
    release, expected = ARCHIVES[name]
    if path.exists() or offline:
        verify(path, expected)
    else:
        directory.mkdir(parents=True, exist_ok=True)
        url = f"https://github.com/anomalyco/hex/releases/download/{release}/{name}"
        with tempfile.TemporaryDirectory(dir=directory) as staging:
            download = Path(staging) / name
            subprocess.run(["/usr/bin/curl", "--fail", "--location", "--silent", "--show-error",
                            "--retry", "2", "--output", download, url], check=True)
            verify(download, expected)
            os.replace(download, path)
    return path


def package(arguments):
    application = verified_archive(arguments.archive_directory, APPLICATION, arguments.offline)
    model = verified_archive(arguments.archive_directory, MODEL, arguments.offline)
    destination = arguments.destination.resolve()
    destination.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination) as temporary:
        work = Path(temporary)
        subprocess.run(["/usr/bin/ditto", "-x", "-k", application, work], check=True)
        original = work / "Hex.app"
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "-R",
                        '=anchor apple generic and certificate leaf[subject.OU] = "5NZ4Q7NXJ4"',
                        original], check=True)

        staged = work / "LocalDictation"
        helper = staged / "Helpers/HexCleanupHelper"
        helper.parent.mkdir(parents=True)
        shutil.copyfile(original / "Contents/MacOS/hex", helper)
        verify(helper, HELPER_DIGEST)
        helper.chmod(0o755)
        keychain = ["--keychain", arguments.keychain] if arguments.keychain else []
        subprocess.run(["/usr/bin/codesign", "--force", "--options", "runtime", "--timestamp=none",
                        "--identifier", "com.exgota.LocalDictation.HexCleanupHelper",
                        *keychain, "--sign", arguments.sign_identity, helper], check=True)
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", helper], check=True)

        resources = staged / "Resources/HexCleanup"
        with zipfile.ZipFile(model) as archive:
            for name, expected in MODEL_FILES.items():
                path = resources / name
                path.parent.mkdir(parents=True, exist_ok=True)
                with archive.open("cleanup-v3/" + name) as source, path.open("wb") as output:
                    shutil.copyfileobj(source, output)
                verify(path, expected)

        notices = resources / "Licenses"
        notice_sources = ROOT / "Packaging/HexCleanup"
        shutil.copytree(notice_sources, notices, ignore=shutil.ignore_patterns("*.gz"))
        with gzip.open(notice_sources / "DependencyNotices.txt.gz", "rb") as source:
            with (notices / "DependencyNotices.txt").open("wb") as output:
                shutil.copyfileobj(source, output)
        shutil.copyfile(ROOT / "Packaging/FluidAudio-LICENSE", notices / "Apache-2.0.txt")
        for name in ("LICENSE", "THIRD_PARTY_NOTICES.md"):
            shutil.copyfile(original / "Contents/Resources" / name, notices / name)
        for source in staged.rglob("*"):
            if source.is_file():
                target = destination / source.relative_to(staged)
                target.parent.mkdir(parents=True, exist_ok=True)
                os.replace(source, target)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--archive-directory", type=Path, default=ROOT / ".build/hex-cleanup-archives")
    parser.add_argument("--offline", action="store_true", help="Require both verified archives in the cache.")
    parser.add_argument("--sign-identity", default="-")
    parser.add_argument("--keychain", type=Path)
    package(parser.parse_args())
