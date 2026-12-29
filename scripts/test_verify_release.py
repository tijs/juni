"""Small malformed release fixtures. No signing, installer or network required."""

import hashlib
import io
import tarfile
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import verify_release as release


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.name = "juni-0.5.0-macos-arm64"
        self.files = {"bin/juni": hashlib.sha256(b"binary").hexdigest()}

    def archive(self, entries):
        path = self.root / (self.name + ".tar.gz")
        with tarfile.open(path, "w:gz") as tar:
            for name, value in entries:
                member = tarfile.TarInfo(self.name + "/" + name)
                if value is None:
                    member.type = tarfile.SYMTYPE
                    member.linkname = "bin/juni"
                    tar.addfile(member)
                else:
                    member.size = len(value)
                    tar.addfile(member, io.BytesIO(value))
        return path

    def test_rejects_changed_missing_duplicate_and_extra_entries(self):
        binary = ("bin/juni", b"binary")
        for entries in [
            [],
            [("bin/juni", b"other")],
            [binary, binary],
            [binary, ("docs/private", b"x")],
            [binary, ("../escape", b"x")],
            [("bin/juni", None)],
        ]:
            with self.subTest(entries=entries), self.assertRaises(ValueError):
                release.check_archive(self.archive(entries), self.name, self.files)

    @patch.object(release, "sources", return_value={})
    def test_requires_matching_receipts_and_installer(self, _sources):
        archive = self.archive([("bin/juni", b"binary")])
        for host in ("signed", "github", "tangled"):
            folder = self.root / host
            pkg = folder / "extracted"
            (pkg / "Payload").mkdir(parents=True)
            (pkg / "Payload/juni").write_bytes(b"binary")
            (pkg / "Bom").touch()
            (pkg / "PackageInfo").write_text(
                '<pkg-info version="0.5.0" identifier="org.tijs.juni" install-location="/usr/local/bin"/>'
            )
            for ext, data in [(".tar.gz", archive.read_bytes()), (".pkg", b"pkg")]:
                path = folder / (self.name + ext)
                path.write_bytes(data)
                (folder / (path.name + ".sha256")).write_text(
                    f"{release.digest(path)}  {path.name}\n"
                )
        release.verify("0.5.0", self.root)
        for path in [
            self.root / "tangled" / (self.name + ".pkg"),
            self.root / "github" / (self.name + ".tar.gz.sha256"),
            self.root / "signed/extracted/Payload/juni",
        ]:
            previous = path.read_bytes()
            path.write_bytes(b"changed")
            with self.assertRaises(ValueError):
                release.verify("0.5.0", self.root)
            path.write_bytes(previous)
        (self.root / "github/extracted/Scripts").mkdir()
        with self.assertRaises(ValueError):
            release.verify("0.5.0", self.root)


if __name__ == "__main__":
    unittest.main()
