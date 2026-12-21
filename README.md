# Juni

Juni is a general-purpose agent harness under development in Swift. The goal
is to let a local model use tools, act on new evidence, resume work and
verify outcomes across software development and other tasks.

Juni has no dedicated UI yet. T3 is the first interactive client through
the Agent Client Protocol (ACP). Headless commands drive the same turn loop.
Mei provides local inference, currently pinned to Majorana for experiments.

This research build supports text prompts and a narrow set of coding tools.
Coding is the first test because we can check the result independently.
File access is limited to disposable fixtures and the local-model-bench
bridge. Broader tool support and evaluation on other tasks remain open.

## Local setup

Build with Swift 6.4 and Xcode on macOS. Run `swift test -j 2` and
`swift build -c release -j 2`. Get the executable path with
`swift build -c release --show-bin-path` and append `/juni`.

The interactive command expects the released Mei 1.2.11 on loopback port
18241 serving only `majorana-1`. No model weights ship with Juni. Start
the server separately when the machine has enough headroom. Keep other
model servers off. Stop inference on warning pressure or sustained swap
growth. Never start the interactive server alongside a benchmark.

```sh
mei --model-dir "$MAJORANA_DIR" --port 18241 --context-cap 8192 --max-tokens 2048
```

With the server running, use another terminal for a text-only smoke test.

```sh
JUNI="$(swift build -c release --show-bin-path)/juni"
"$JUNI" run 'Reply with READY.'
```

## ACP and fixtures

Register a local ACP provider with the executable and argument `acp`.
The T3 model label is `default`. Juni always requests `majorana-1`.
Text sessions accept text blocks and stream updates. Cancellation releases
the active request. Juni has no general terminal, network tool, MCP client
or unrestricted project access.

To enable coding, add `--fixtures` followed by an absolute parent directory
containing disposable copies of the Windows package. Open a direct child
directory as the T3 workspace. Juni only exposes the two Swift sources and
one visible test file. It asks for permission before an edit or test. The
optional `--approve-fixtures` switch is for isolated automation. The default
outside the fixture parent is text only.

For a headless trial, create a fresh copy. The fixture command authorizes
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

## Releases

Each research milestone has a version tag and a [GitHub release](https://github.com/tijs/juni/releases).
The installer places the command at `/usr/local/bin/juni`. The archive contains
the same executable under `bin/`. Check the matching SHA-256 file before use.
Run `juni --version` to identify the installed milestone. A release does not
change any client configuration. See the [changelog](CHANGELOG.md) and
[release procedure](docs/RELEASING.md).

## License

Juni is available under the [MIT License](LICENSE).
