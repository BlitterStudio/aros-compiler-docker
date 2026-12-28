"""Update one SDK source pin from official GitHub release assets."""

import argparse
import json
from pathlib import Path
import re
import subprocess


VERSION = r"[0-9]+\.[0-9]+\.[0-9]+"


def version(text):
    return tuple(map(int, text.split(".")))


def digest(release):
    filename = release["tag_name"] + ".tar.gz"
    for asset in release["assets"]:
        if asset["name"] == filename:
            return asset.get("digest")
    raise ValueError(f"Missing release asset: {filename}")


def update(pin, releases):
    name = pin.stem
    old, checksum = pin.read_text().split()
    if not re.fullmatch(VERSION, old) or not re.fullmatch("[0-9a-f]{64}", checksum):
        raise ValueError(f"Invalid version or checksum in {pin}")
    current = version(old)
    stable = {}
    for release in releases:
        tag = release["tag_name"]
        if release["draft"] or release["prerelease"]:
            continue
        if re.fullmatch(rf"{name}-{VERSION}", tag):
            stable[version(tag.split("-")[1])] = release
    if current not in stable:
        raise ValueError(f"Missing pinned upstream release: {name} {old}")
    # GitHub did not publish digests for older assets such as libssh2 1.11.1.
    published = digest(stable[current])
    if published is not None and published != f"sha256:{checksum}":
        raise ValueError(f"Upstream digest changed for {name} {old}; check the existing pin")

    # Do not let an incompatible new series block fixes for the current one.
    patches = [v for v in stable if v[:2] == current[:2] and v > current]
    latest = max(patches or stable)
    if latest == current:
        return
    release = stable[latest]
    new = release["tag_name"].split("-")[1]
    published = digest(release)
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", published or ""):
        raise ValueError(f"No upstream SHA-256 for {name} {new}; verify the release manually")
    pin.write_text(f"{new} {published[7:]}\n", newline="\n")
    print(f"version={new}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("library", choices=("openssl", "libssh2"))
    library = parser.parse_args().library
    endpoint = f"repos/{library}/{library}/releases?per_page=100"
    releases = subprocess.check_output(["gh", "api", endpoint])
    update(Path("ssh2", library + ".pin"), json.loads(releases))
