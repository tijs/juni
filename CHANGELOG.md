# Juni releases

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
