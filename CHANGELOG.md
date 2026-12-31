# Juni releases

## 0.6.0 · Pick up where you left off

When you resume a saved project, Juni brings back the first exchange it
still has and up to three recent ones. If they don’t fit, it uses a short
index. Ask Juni to check the files again before relying on an old answer.

In long conversations Juni can leave large tool results out of the next
request. You can still ask it to look up an excerpt. Use `/juni context`
to see what changed. Warnings about dropped turns now appear separately
in clients that support notices, so they won’t interrupt a JSON response.

If a document search finds that a file has changed, Juni needs to read
the file again before editing it. The same applies when an edit or
replacement fails because the file changed or disappeared. Restoring
the previous contents doesn’t skip this check.

Keep your old checkpoints if you might go back to 0.5.0. It can’t open
checkpoints that still mark a file as unavailable, even if the file has
since returned. The [checkpoint guide](docs/TOOLS.md) explains how to
check the files again and save a compatible copy.

## 0.5.0 · Lightweight by default

Glimmer project sessions now start in lightweight mode. Use `--full-tools`
with `juni acp --glimmer-tools` or `juni work` to show the full tool list
immediately. Existing `--lightweight` commands still work. Both modes keep
the same approvals and restrictions on helpers.

Juni now lets Mei manage prompt prefix reuse when starting Glimmer.
Mei 1.5.0 can reuse matching parts of earlier prompts across requests.

## 0.4.0 · Find tools as you work

Add `--lightweight` to a Glimmer project session to try a shorter tool
list. Juni starts with directory listing, reading, writing and tool search.
The model sees the other tool names and can ask for their instructions.
You still approve individual actions. Remove the flag to show all tools
in a new session.

Juni now explains how to retry a doubled tool name such as `plan.plan`
when the correct name is available. The rejected call does nothing.
The JavaScript REPL keeps its existing input behavior.

See [the setup guide](docs/TOOLS.md#lightweight-mode) for examples and limits.

## 0.3.0 · Carry a project forward

Juni can now work on a folder through an ACP client or from the command
line. Save a checkpoint, return in a fresh session and check what changed.
The [walkthrough](docs/TOOLS.md) follows two renovation quotes.

- Use the opt-in Glimmer tools to find evidence in text files and PDFs,
  search the web, download files and write reports. Review each action
  in an ACP client configured to ask for permission.
- Run calculations in an isolated JavaScript session and check saved
  JavaScript files in a fresh worker.
- Keep a plan, pin decisions and reopen earlier results when the
  conversation grows too long. Checkpoints are local and explicit.
- Delegate up to three single-file checks to read-only helpers. Intercom
  carries messages between them while they take turns on one model.
- Start Mei on demand with `--start-mei` or run it separately. The
  existing plain ACP, fixture and document commands remain available.

This is a research prototype. Checkpoints save excerpts and task records.
They do not restore running code or permission grants. Sources can change,
search can miss information and model answers still need checking.

## 0.2.0 · 23 December 2026

Ask a question about a folder of plain text files. Check the passages Juni
selected, then reopen the same question when the files change.

- Run `juni documents --project DIR --inspect` to see the text and line
  numbers without loading a model. Omit `--inspect` to ask local Mei.
- Use `--save FILE` and `--resume FILE` to keep the question and track
  changed or missing files. Choose a new path for each saved checkpoint.
- Balanced is the default for new and reopened questions. It gives the
  first line of a file you name priority over the headers of linked files.
  Use `--rank count` for simple keyword matching.

This preview works from the command line. It reads a flat folder of
small UTF-8 text files and sends up to 20 lines to Mei. The selection can
miss evidence. Check the answer against the original lines before acting.
The [walkthrough](docs/DOCUMENTS.md) shows the input format and limits.

## 0.1.0 · 21 December 2026

First research milestone for a general-purpose local agent harness.

- Run text tasks from the command line or connect an ACP client such as T3.
  The two entry points use the same Swift loop and local Mei endpoint.
- Stream replies, cancel a request, and keep interactive sessions separate.
- On disposable Windows fixtures, read allowed files, request approval for
  edits and tests, and record a local trace. Resume checks the saved file
  hashes and accounts for interrupted writes.
- Drive the loop from local-model-bench with a separate grader and a
  disabled-by-default review reminder.

This is an experimental build. There is no dedicated UI. Text sessions are
in memory only. Persistent coding sessions are scoped to the supplied
fixture. The installer does not install Mei, weights, or a T3 configuration.
