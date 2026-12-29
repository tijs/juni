# Research releases

Tag a tested phase with a version such as `v0.1.0`. Keep the version in
Sources/juni/juni.swift and record capabilities and limits in CHANGELOG.md.
Record the exact binaries used in experiments separately. Never include
session files, generated patches, credentials or model weights in a release.

1. Review the diff, run `swift test -j 2 --no-parallel`, and commit the
   selected source. Create an annotated tag on that commit. Build from
   a clean checkout on an Apple Silicon Mac with Xcode selected.
2. Set `JUNI_APP_ID` to the Developer ID Application identity. Run
   `scripts/package_release.sh` once in a fresh checkout. It tests, builds,
   signs, and stages the archive and unsigned installer in dist.
3. Sign the installer with Developer ID Installer using `productsign`
   and a trusted timestamp. Submit the signed package with
   `asc notarization submit --file "$pkg" --wait`. Retain the submission
   ID. After acceptance, staple and validate the ticket with `xcrun stapler`.
4. Check the package with `pkgutil --check-signature` and
   `spctl --assess --type install`. Extract with `pkgutil --expand-full`.
   Confirm it contains only the executable under /usr/local/bin and compare
   it byte for byte with the archive binary. Test the extracted command.
   Generate the package checksum after stapling.
5. On the release Mac, check `git remote get-url --push --all origin`
   for GitHub and Tangled. Push main and the explicit version tag to
   origin. Verify both remote heads and tag objects with `git ls-remote`.
   Publish the GitHub release using `gh release create --verify-tag` with
   the final archive, installer and two checksum files. Download the
   published assets into a fresh directory and verify both checksums,
   the installer ticket and the version. Never replace a published asset.

Dual pushes are local Git configuration. A GitHub web merge or a push
from an unrelated clone requires a separate sync. After a partial push,
check both hosts and retry the missing refs without force. Tags mark the
same source on both hosts. Attach the same files to the Tangled tag using
`tangled artifact upload -R tijs.org/juni --tag "$tag" <files>` and verify
the downloaded files match. Git pushes carry tags. Release uploads are
separate on each host.

## Compare the downloaded files offline

Keep the four signed release files in `signed/` and each host’s downloads
in `github/` and `tangled/` under one private release directory. Run
`pkgutil --expand-full` on each installer with `extracted` as the destination
inside its own directory. After the signing and notarization checks above,
run this from the Juni checkout with the release tag available locally.

```sh
uv run --no-project python scripts/verify_release.py "$version" "$release_dir"
```

Pass the version without the leading `v`. The check compares both downloads
and checksum files with the local originals. It checks the installer layout
and compares the archived executable to each extracted copy. It also checks
the docs, fixtures, licence, readme and changelog against the tagged files.
It reads the saved copies offline, so keep the download receipts with them.
