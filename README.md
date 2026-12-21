# Juni

Juni is a general-purpose agent harness written in Swift. It runs on your
Mac with [Mei](https://github.com/tijs/mei), the local inference server.
The question behind Juni is **how much of a task can a local model manage
for itself, and where does it need help?**

Imagine asking an agent to check a proposal against a folder of documents.
Halfway through, someone replaces a source. You want the agent to notice
which conclusions depended on it, reopen the relevant pages, and revise
its answer. If you close the laptop, you want it to pick up where it left
off. That's the goal for Juni, across research, development and everyday work.

## What ships in [0.1.0](https://github.com/tijs/juni/releases/tag/v0.1.0)

The first release gives us a way to test those ideas. T3 connects over the
Agent Client Protocol (ACP). The command line drives the same loop without
T3. Juni has no dedicated UI yet. You can have a text conversation over
ACP or run a single prompt headlessly. Text sessions live in memory.

We started with a small coding task because we can independently check
the result. In a disposable Swift package, Juni can read three files,
request permission to edit two of them, and run visible tests. It records
each action and checks file hashes when you reopen the session. If a
write finished just before an interruption, Juni can recognize the change
and avoid repeating it. General file access and document retrieval are
still future work.

## Where the ideas come from

**Who decides the next step?** [Freehand](https://arxiv.org/abs/2612.02442)
asks how much planning, memory management and budgeting a model can take
on. [Mingbird](https://arxiv.org/abs/2610.02001) shows why smaller models
can benefit from executable checks. SmallCTL
inspired the idea of offering help when a model gets stuck. We test both
adding and removing guidance. In one early experiment, a reminder to
review the work after the visible tests passed cost time without improving
either coding suite. We left it off.

**What should stay in view?** [Zap](https://github.com/tkellogg/zap)
explores letting a model decide when to release working memory.
[Tether](https://github.com/igormcsouza/tether) keeps old tool output
searchable. For Juni we'd like to try keeping a short excerpt and a link
back to the original. A long build log could leave the conversation while
the agent retains the ability to check the exact error later.

**What can a model do with a tool?** [CodeAct](https://arxiv.org/abs/2402.01030)
suggests letting the model write a small program to answer a question.
[Monty](https://github.com/pydantic/monty) gives us a reference for pausing
and resuming an isolated computation. [Rattle](https://github.com/anthropics/rattle)
raises a longer-term question about proving what a reusable helper does.
The current release exposes a fixed set of tools.

**What should carry over to the next task?** [SkillOpt](https://microsoft.github.io/SkillOpt/)
and [Growing Harness](https://arxiv.org/abs/2609.26760) explore storing a
useful procedure as instructions or code. [VERSE](https://arxiv.org/abs/2610.02616)
and [LocalHarness](https://github.com/ahwurm/localharness/blob/main/docs/plugins/autoresearch.md)
inform how we'd test it. Replay the failure, try a fresh example and check
that unrelated work still succeeds. Keep the procedure only if it earns
its cost. Generating practice environments and training a model, as in
[EnvOpt](https://github.com/microsoft/EnvOpt), is a separate research question.

## How Juni and Mei fit together

Juni sends messages and tool definitions to Mei's local Chat Completions
API. Mei runs the model, enforces the context and reply limits, and streams
back text, tool calls and token counts. Juni handles permissions, executes
approved actions and sends the observations back. Our current experiments
use Majorana through Mei 1.2.11.

This split lets us test what Juni chooses to send while holding the model
fixed. For example, Juni could shorten a conversation by selecting earlier
passages and asking Mei to process that history again. Editing the model's
live attention cache, as Zap explores, would require separate support in
Mei. Juni 0.1.0 uses ordinary requests and leaves that cache to Mei.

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
