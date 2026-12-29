# Getting started with Juni

Juni is a pre-alpha for Apple Silicon Macs. Choose a starting point
after installation.

- [Work on a project in T3](TOOLS.md) with Glimmer. Juni can read files,
  check calculations and save a checkpoint you can reopen later.
- [Inspect a document search offline](DOCUMENTS.md). You can see which
  lines Juni would send to the model without loading one.
- [Ask a text question](#ask-majorana-a-text-question) with Majorana 1.
  This mode has no project tools.

Use macOS 15 or later. The local model examples assume at least 32 GiB of
unified memory. Only the coding exercise and source build need Xcode.

## Install Juni

Download a [release](https://github.com/tijs/juni/releases) from GitHub
or [Tangled](https://tangled.org/tijs.org/juni/tags). Verify the matching
SHA-256 file before use. The installer places the command at
`/usr/local/bin/juni`. The archive contains the same executable under
`bin/` and includes the example files. Neither changes your client settings.

For the installer, set `JUNI=/usr/local/bin/juni`. In an unpacked archive
use `JUNI="$PWD/bin/juni"`. To build from a source checkout with Swift 6.4,
run the following commands instead.

```sh
swift test -j 2 --no-parallel
swift build -c release -j 2
JUNI="$(swift build -c release --show-bin-path)/juni"
```

Check the version with `"$JUNI" --version`.

## Inspect documents offline

Try [comparing two quotes](DOCUMENTS.md) and reopening the question after
one supplier changes the terms. You can inspect the selected lines before
starting Mei.

## Ask Majorana a text question

Follow [Mei's setup instructions](https://github.com/tijs/mei#get-started)
to install Mei and its model downloader. If necessary, download the
model once with `mei pull majorana-1`.

Majorana and the Glimmer project provider both use port 18241. If you
have a Glimmer session open, finish that work first. A server started by
Juni shuts down after five idle minutes. Then start the server in a separate terminal.

```sh
mei --model majorana-1 --port 18241 --context-cap 8192 --max-tokens 2048
```

For an existing bundle outside Mei's model directory, replace
`--model majorana-1` with `--model-dir "/path/to/majorana-1"`. Run one
server at a time and stop it if macOS reports memory pressure or swap
use keeps growing.

In the terminal where you set `JUNI`, try a text prompt.

```sh
"$JUNI" run 'Give me two ways to ask for a revised quote.'
```

## Text sessions and coding fixtures

Register a local ACP provider with the executable and argument `acp`.
The T3 model label is `default`. Plain `juni acp` requests `majorana-1`.
Use the [Glimmer provider](TOOLS.md) for ordinary project work.
Plain ACP sessions accept text blocks and stream replies. Cancellation stops
the active request. This mode has no tools.

For the Windows coding exercise only, add `--fixtures` followed by an absolute parent directory
containing disposable copies of the Windows package. Open a direct child
directory as the T3 workspace. Juni only exposes the two Swift sources and
one visible test file. It asks for permission before an edit or test. The
optional `--approve-fixtures` switch is for isolated automation. The default
outside the fixture parent is text only.

From the source checkout or unpacked archive, create a fresh copy. The fixture command authorizes
source edits and visible test execution in that directory.

```sh
ROOT="$(mktemp -d)"
cp -R Fixtures/Windows "$ROOT/routine"
"$JUNI" fixture "$ROOT/routine" 'Fix the failing window checks and run the visible tests.'
```

The test tool compiles copies of the allowlisted files using Xcode's Swift
compiler and executes the standalone visible checks under macOS Seatbelt.
The SwiftPM test uses the same checks. Review the diff before independently
running SwiftPM on generated sources. The supplied package intentionally
fails before repair. The additional endpoint cases in Fixtures/RecoveryChecks.txt
can be inserted inside `checkWindows` to make the harder variant.

The CLI prints a session UUID to stderr. After the process exits, use
`"$JUNI" fixture "$ROOT/routine" 'Continue and verify.' "$UUID"` to resume.
The state and append-only event trace live under ~/.local/share/juni/sessions
with owner-only permissions. They include prompts, edits and observations in
plain text. Use synthetic data only. Juni compares source and visible test
hashes on resume and refuses unexplained changes. A pending edit with the
expected post-write hashes is recorded as already applied. Remaining batch
calls are marked skipped. Session locking prevents two processes from owning
one session. Use one task per workspace.

## Benchmarking

Use the paired coding runner in the sibling local-model-bench repository.
See its docs/PAIRED_CODING.md. That runner pins the agent executables, owns
the server, isolates fixtures and scores final patches. The `benchmark`
subcommand accepts a single JSON prompt from that runner. It delegates the
four tool operations to the authenticated loopback bridge. It does not get
the hidden grader or a local copy of the task files.

See the [changelog](../CHANGELOG.md) and [release procedure](RELEASING.md).
