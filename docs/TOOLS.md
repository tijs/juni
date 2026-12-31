# Carry a project forward with Juni

## Set up a project in T3

[Install Juni](USAGE.md#install-juni) and [Mei](https://github.com/tijs/mei#get-started).
Automatic startup needs an Apple Silicon Mac with at least 32 GiB of
memory, Mei at `/opt/homebrew/bin/mei` and the `muse-glimmer-1.5-mlx`
model already on disk. Juni won’t download it for you.

1. Open a scratch folder in T3 and create an ACP provider called **Juni Glimmer**.
2. Select the installed executable, usually `/usr/local/bin/juni`. Enter
   `acp`, `--glimmer-tools` and `--start-mei` as three separate arguments.
3. Choose a mode that asks you to approve actions. Start a thread with
   this provider and leave the model on **default**.
4. Send `/juni status` on its own. This checks that the session works
   without starting a model. Try [the two quotes](#compare-two-quotes)
   when you’re ready to use Glimmer.

Juni checks port 18241 before starting Mei. It can reuse a service that
reports `glimmer-1.5-iq3` and a context of at least 8,192 tokens. If
another model is running there, Juni leaves it alone. Juni stops a server
it started after five idle minutes. Mei controls prompt caching.

## Lightweight mode

When you ask Juni to read a note, the model usually has no need for the
instructions for checking JavaScript or downloading a file. Lightweight
mode lets it look up those instructions later.

Lightweight mode is the default for Glimmer project sessions in T3 and
on the command line. Existing commands with `--lightweight` still work.

```sh
juni acp --glimmer-tools --start-mei
juni work --start-mei ./quotes "Which quote includes delivery?"
```

The first command waits for an ACP client. The second reads approval
responses on standard input as described below.

Juni initially supplies four tools, `list_files`, `read_file`, `write_file`
and `tool_search`. The system prompt lists the names of the remaining
tools. If the model needs one, it can search by name or purpose. The
search runs locally and can add up to three tools to the next request.
It does not search the web, open a project file or authorize any action.
You can decline the search or the action itself.

Discovered tools stay available in that session. Children keep their
own restricted tool set. A fresh session starts from the original four
tools, even when you resume a checkpoint.

Shorter prompts can save time. Extra searches can also slow a task down
or lead to a missed tool. To show all tools from the start, add `--full-tools` to the T3 provider
arguments and open a new thread. Replace `--lightweight` if present.
For a single command, use `juni work --full-tools PROJECT "prompt"`.
Remove `--full-tools` to return to lightweight mode in the next session.
Both modes require the same approvals and keep child access restricted.

## Compare two quotes

Create two files in your scratch folder. Here’s one example.

| File | Price | Work included | Start |
|---|---|---|---|
| `birch.txt` | €14,800 | Cabinets and flooring | 8 June |
| `ash.txt` | €15,150 | Cabinets and flooring | 8 June |

1. Ask “Compare these quotes. Cite the lines for each price and explain
   what each contractor includes. Save your recommendation in comparison.md.”
2. Check the report. Send `/juni save renovation` as a message by itself.
3. Close the thread. In `birch.txt`, change the price to €13,900 and replace
   “Cabinets and flooring” with “Cabinets only. Customer supplies flooring.”
4. Start a fresh thread in the same folder and send `/juni resume renovation`.
5. Ask “Reopen both quotes. Is the lower price still a better deal? Keep
   the old report and write revision.md with citations and open questions.”

Check that the new report cites the change in `birch.txt`. Birch now
quotes €1,250 less than Ash. You need the cost of flooring to know
which offer is cheaper overall.

## Save and inspect work

| Message | Effect |
|---|---|
| `/juni status` | Show the plan, notes, team and a summary of earlier exchanges. |
| `/juni context` | Show token counts, the action budget and any context reductions. |
| `/juni usage` | Show the previous turn’s request, action and token counts across the team. |
| `/juni team` | Inspect assignments, messages, replies and delivery state. |
| `/juni save NAME` | Write a new local checkpoint. Choose a new name each time. |
| `/juni list` | List checkpoints for this folder. |
| `/juni inspect NAME` | Read saved excerpts without switching sessions. |
| `/juni resume NAME` | Restore a checkpoint into a fresh session in this folder. |
| `/juni remove NAME` | Delete this saved checkpoint. The running session and project files stay in place. |

Use lowercase letters, digits, underscores or hyphens for names. Checkpoints
are private local JSON under `~/.local/share/juni/checkpoints`. They can
contain sensitive text from your questions, files, web pages and answers.
They are not encrypted by Juni. Copies of messages may also exist in the
client. Moving or replacing the project directory can make a checkpoint
unavailable.

A checkpoint contains up to 64 recent excerpts, each up to 3,000 bytes,
plus notes, task status and team records. It omits approval grants, running
actions, the previous tool input and the JavaScript heap. Save important
outputs as files. Juni starts the calculator afresh after a process restart.

If you might return to Juni 0.5.0, keep your old checkpoints. That
version can’t open a checkpoint while it records a file as unavailable.
This can happen even when the file is still there. For example, an edit
may have failed because someone changed the file after Juni read it.

To bring that work back to 0.5.0, open a fresh thread in the same folder
with the newer Juni. Send `/juni resume NAME`, ask Juni to read each
affected file again and review the results. If the reads succeed, save
a new checkpoint with `/juni save reviewed`. If a file is still missing,
keep using the newer Juni or go back to an earlier checkpoint.

On resume, Juni pairs your earlier requests with its answers. You usually
see the first complete pair still in the checkpoint and the last three.
If the summary is too large or there are no complete pairs, Juni shows
a short index instead. Use `/juni inspect NAME` to look up other excerpts.

When you approve a fresh read, Juni can flag earlier excerpts from a
different version. A document search can also show that a file disappeared.
Juni remembers that observation when you save. Opening the checkpoint
doesn’t check the folder again.

## Other things to try

- “List the files here. Find the delivery date in the quotes and show me the lines you used.”
- “Read `sales.csv`. Use the JavaScript REPL to sum the amount column. Keep the rows so we can ask a follow-up.”
- “Download https://example.org/ to `example.html` and tell me its size.”
- “Search the web for Swift programming language. Show me a source link.”

## What an approval allows

Juni asks its ACP client for permission before each tool action. Review the arguments before approving, especially when a page or a file suggested the action. Whether a human sees a prompt depends on the client’s approval settings. Use a mode that asks for approval. A declined request blocks related actions across the team for the rest of the turn. For example, declining a write also prevents edits and downloads. Cancellation stops pending work. It cannot undo completed writes or requests already sent.

| Tool | What it does |
|---|---|
| `list_files` | Lists up to 200 visible entries in a project folder. Use `.` for the project root. |
| `read_file` | Reads UTF-8 text up to 256 KiB. Large results have a short preview. |
| `read_pdf` | Extracts selectable text from one numbered page of a PDF up to 16 MiB. No OCR. |
| `documents` | Uses Balanced to find passages in a folder of up to 64 lowercase `.txt` files. Returns file and line numbers. |
| `check_js` | Runs the version of a JavaScript file just read and tests a Boolean expression in a fresh sandbox. Review the expression to see what the check covers. |
| `search` | Searches text for a literal phrase without regard to case. Reports filenames and line numbers. Scans a bounded subset of the tree. |
| `write_file` | Creates a file or replaces one whose text Juni read and checked for changes. The containing folder must already exist. |
| `edit_file` | Replaces one unique sequence of bytes in a text file after a read. Preserves other whitespace and line endings. |
| `web_search` | Sends the query to Bing. Returns up to five public links and snippets. Search results can be irrelevant or stale. |
| `fetch` | Sends a GET request and reads up to 1 MiB of UTF-8 text. Strips common HTML markup. |
| `download` | Saves up to 32 MiB to a new file and reports the byte count and SHA-256. It never replaces a file or runs the download. |
| `execute` | Runs a fixed command with text input in a sandbox. No shell, arbitrary arguments or direct project access. |
| `repl` | Runs JavaScriptCore in an isolated child. The value of the last expression is returned. Variables survive between evaluations in the same session. |

File paths are relative to the project. Hidden components, parent traversal, symbolic links and files with multiple hard links are excluded. Review generated content before using it. A checksum identifies the bytes saved. It does not establish who published them.

Web requests leave the Mac. Use HTTPS for sensitive transport and keep private information out of searches and URLs. The client uses public IPv4 addresses with standard HTTP or HTTPS ports. It sends no browser cookies and follows no redirects. A login page or a site that requires JavaScript may give an incomplete result. Review a new address separately if a page moves.

## Working with results

The previous successful tool output is available to JavaScript as the string `input` (up to 256 KiB). For example, after reading a file of numbers, try `var rows = input.trim().split(/\s+/).map(Number); rows.reduce((a,b) => a+b, 0)`. On the next call, `Math.max(...rows)` uses the saved array. The built-in array `lines` holds the same text split into rows. Both inputs change after each successful tool call. Denial, cancellation, a failed read or a result above 256 KiB clears the reusable input. A script error keeps the previous input for a correction. JavaScript errors leave the session open. A script that failed halfway through may already have changed variables.

Use `$last` as the entire `input` value of `execute` or the entire `content` value of `write_file` to reuse the previous result. Supported commands are `wc`, `wc -l`, `wc -w`, `sort`, `sort -n`, `sort -u`, `uniq`, `uniq -c`, `head`, `tail`, `date`, `uname -m` and `sw_vers`. The time limit is four seconds per command or calculation. The REPL has no direct file or network API. A timeout, worker error or memory limit resets the calculator.

A turn can use up to 12 tool actions. When the conversation gets long,
Juni can replace large results from older turns with a reminder to look
them up. The original tool calls stay in the conversation. Ask Juni to
use `recall` for an excerpt or read the source again for a current answer.

If Mei still refuses the request, Juni drops older complete turns.
Check `/juni context` to see how often this happened. Clients that support
session notices also show a separate warning. It stays out of the answer
so a number or a JSON reply can be used as written.

If the current turn alone is too large, narrow the request. An empty stop
gets one further attempt. An interruption never replays an earlier tool
call automatically.

## Organising work

Ask Juni to make an ordered plan. The `plan` and `progress` tools track
steps and blockers. Completing a step requires an observation from a tool.
The observation explains what Juni checked. You still need to decide
whether that check was sufficient.

The `context` tool shows usage. Juni can `remember` six short notes across
turns, `forget` a note to unpin it, `recall` matching excerpts and `reopen`
an earlier result by number. An unpinned note can still appear in history.
Recheck prices, dates and other changing facts against the source.

For independent checks, ask Juni to delegate one file per helper. With
`spawn`, each helper gets its own conversation and read access to a single
file, subject to your approval. Up to three helpers can belong to a session.
They take turns on the same local model. Use `discover` to see the team,
`send` to queue a message, `ask` to run a follow-up check and `wait` to
collect replies. A queued message reaches a helper on its next assignment.
There are no ongoing background model calls while everyone is idle.

## Running without T3

Use `juni work --start-mei PROJECT "prompt"` for a single headless turn.
Read one JSON event per line from stdout. For each permission request,
review the title and arguments. Reply on stdin with a JSON line containing
`{"allow":"ID"}` using the exact ID from the `permission` field. Any other
reply, including end of input, declines the request. The final event gives
the stop reason and usage. For a multi-turn client, use ACP over stdio.

## Running Mei separately

This build accepts `juni acp --glimmer-tools`. Start Mei with the Glimmer checkpoint and its matching draft installed. Use the same served ID as the tested provider.

```sh
mei --model muse-glimmer-1.5-mlx --served-model-id glimmer-1.5-iq3 \
    --port 18241 --context-cap 8192 --max-tokens 2048 \
    --reasoning-effort low
```

Set the ACP client command to the built executable with arguments `acp` and `--glimmer-tools`. Omit `--start-mei` when you manage Mei yourself. Plain `juni acp`, document mode, scoped fixtures and benchmark mode retain their existing defaults.
