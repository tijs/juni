"""Compare both downloaded releases to the signed files and tagged sources offline."""

import argparse
import hashlib
import re
import subprocess
import tarfile
import xml.etree.ElementTree as ET
from pathlib import Path


def digest(path):
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"Expected a regular file at {path}")
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def sources(tag):
    def git(*args):
        return subprocess.check_output(
            ["git", *args], cwd=Path(__file__).resolve().parents[1]
        )

    commit = (
        git("rev-parse", "--verify", f"refs/tags/{tag}^{{commit}}").decode().strip()
    )
    paths = git(
        "ls-tree",
        "-rz",
        "--name-only",
        commit,
        "--",
        "README.md",
        "LICENSE",
        "CHANGELOG.md",
        "Fixtures",
        "docs",
    )
    return {
        p: hashlib.sha256(git("show", f"{commit}:{p}")).hexdigest()
        for p in paths.decode().split("\0")
        if p
    }


def check_archive(archive, name, files):
    expected = {f"{name}/{path}": checksum for path, checksum in files.items()}
    directories = {str(parent) for path in expected for parent in Path(path).parents}
    directories.discard(".")
    seen = set()
    with tarfile.open(archive, "r:gz") as tar:
        for member in tar:
            path = member.name
            if path in seen:
                raise ValueError(f"Duplicate archive entry {path}")
            seen.add(path)
            if member.isdir() and path in directories:
                continue
            if not member.isfile() or path not in expected:
                raise ValueError(f"Unexpected archive entry {path}")
            stream = tar.extractfile(member)
            if stream is None:
                raise ValueError(f"Unreadable archive entry {path}")
            checksum = hashlib.sha256()
            with stream:
                while block := stream.read(65536):
                    checksum.update(block)
            if checksum.hexdigest() != expected.pop(path):
                raise ValueError(f"Content differs for {path}")
    if expected:
        raise ValueError(f"Missing files {sorted(expected)}")


def check_package(folder, version):
    info = ET.parse(folder / "PackageInfo").getroot()
    for key, value in {
        "version": version,
        "identifier": "org.tijs.juni",
        "install-location": "/usr/local/bin",
    }.items():
        if info.get(key) != value:
            raise ValueError(f"Unexpected installer {key}")
    payload = folder / "Payload"
    if payload.is_symlink() or list(payload.iterdir()) != [payload / "juni"]:
        raise ValueError("Unexpected installer payload")
    if {p.name for p in folder.iterdir()} != {"Bom", "PackageInfo", "Payload"}:
        raise ValueError("Unexpected package components")
    return digest(payload / "juni")


def verify(version, root):
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        raise ValueError("Expected a numeric release version")
    name = f"juni-{version}-macos-arm64"
    signed = root / "signed"
    files = sources(f"v{version}")
    files["bin/juni"] = check_package(signed / "extracted", version)
    for ext in (".pkg", ".tar.gz"):
        filename = name + ext
        checksum = digest(signed / filename)
        for host in ("signed", "github", "tangled"):
            path = root / host / filename
            receipt = path.with_name(filename + ".sha256")
            if (
                digest(path) != checksum
                or receipt.is_symlink()
                or receipt.read_bytes() != f"{checksum}  {filename}\n".encode()
            ):
                raise ValueError(f"Release mismatch at {path}")
    check_archive(signed / (name + ".tar.gz"), name, files)
    for host in ("github", "tangled"):
        if check_package(root / host / "extracted", version) != files["bin/juni"]:
            raise ValueError(f"Extracted binary differs at {host}")
    return len(files)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version")
    parser.add_argument("root", type=Path)
    args = parser.parse_args()
    count = verify(args.version, args.root)
    print(
        f"v{args.version} matches both saved downloads. Verified {count} archive files."
    )
