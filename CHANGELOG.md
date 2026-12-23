# Juni releases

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
