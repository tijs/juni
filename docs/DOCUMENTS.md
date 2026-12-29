# Reopen a question after a quote changes

Try this in one terminal with Juni. Two suppliers quote for the same
job. One changes the terms. You can inspect the lines Juni would send
to Mei without starting a model. Both versions stay in a new temporary
directory.

Set `JUNI` to the [installed, unpacked or locally built command](USAGE.md).
Then run the following in the same shell.

```sh
juni="${JUNI:-/usr/local/bin/juni}"
work=$(mktemp -d)
mkdir "$work/bids"
printf '%s\n' 'Current offers are cedar.txt and aster.txt.' > "$work/bids/index.txt"
printf '%s\n' 'Cedar EUR 14800' 'Flooring included.' > "$work/bids/cedar.txt"
printf '%s\n' 'Aster EUR 15150' 'Flooring included.' > "$work/bids/aster.txt"
question='{"question":"Use index.txt. Which current bid is cheapest with flooring included?","instructions":"Give the price and cite the relevant source lines."}'
printf '%s\n' "$question" | "$juni" documents --project "$work/bids" --inspect --save "$work/question.json"
```

Cedar has the lower price. Now Cedar sends a revision with a lower
price still, but asks the customer to supply the flooring.

```sh
mv "$work/bids/cedar.txt" "$work/bids/original.txt"
printf '%s\n' 'Cedar EUR 13200' 'Flooring excluded.' > "$work/bids/cedar.txt"
printf '%s\n' 'Current offers are cedar.txt and aster.txt.' 'Original Cedar offer in original.txt.' > "$work/bids/new-index"
mv "$work/bids/index.txt" "$work/first-index.txt"
mv "$work/bids/new-index" "$work/bids/index.txt"
"$juni" documents --project "$work/bids" --inspect --resume "$work/question.json"
```

Look at `lookup.changed` and `passages`. Juni should flag the revised
index and Cedar offer, find the old price in `original.txt`, and show
that Aster still includes flooring. The second command receives no
question on standard input. For comparison, start fresh.

```sh
printf '%s\n' "$question" | "$juni" documents --project "$work/bids" --inspect
```

The two sets of passages should agree. Only the resumed run knows
which documents changed. To test a missing index, move the new index
out of the project and try the same saved question.

```sh
mv "$work/bids/index.txt" "$work/revised-index.txt"
"$juni" documents --project "$work/bids" --inspect --resume "$work/question.json"
```

Expect a missing document error. The question explicitly names the
index, so Juni stops if it cannot open it.

## Ask for an answer

With [Majorana running in Mei](USAGE.md#ask-majorana-a-text-question), try the question on the revised
files. Restore the index first if you moved it in the previous step.

```sh
if [ ! -f "$work/bids/index.txt" ]; then
  mv "$work/revised-index.txt" "$work/bids/index.txt"
fi
"$juni" documents --project "$work/bids" --resume "$work/question.json"
```

Look for `answer` in the JSON receipt. Check the original lines in
`passages`. Aster is the only current offer that includes flooring.
If `finish` is `length`, the answer ran out of space.

## What the experiment covers

- Use a flat directory of 1–64 ordinary UTF-8 files with lowercase
  ASCII names ending in `.txt`. The limits are 1 MiB per file, 4 MiB
  overall, 40,000 lines per file and 1,024 bytes per line. All files
  are read to check their versions. Use a clean folder. Even a hidden
  Finder file such as `.DS_Store` makes the folder ineligible.
- The question can name one or more files. Juni follows filenames in
  those files one step. With no starting file it searches the folder.
  It keeps up to 20 lines within 12,000 bytes. It can miss relevant
  facts. A missing passage alone cannot establish that a bid excludes
  an item.
- Balanced is the default for new and reopened questions.
  Use `--rank count` to count distinct matching words. `--rank idf`
  gives rarer words more weight. `--rank diverse` also moves repeated
  messages behind distinct ones.
- Try `--rank fit` when a large archive contains a few short offers.
  If all the lines in the selected files fit, Juni sends them all.
  Otherwise it uses `--rank coverage`. That option spreads spare
  lines across files and gives priority to abbreviations in the
  instructions, such as EUR. A price on a parking permit can still
  crowd out the price of the work. Check the passages before relying
  on the answer.
- Watch what happens when you add a line to a short project. At 21
  nonempty lines, even an office notice can make `fit` switch from
  sending everything to choosing individual lines. The selection can
  omit a price even when there are spare slots. In logs, changing job
  numbers can make routine messages look distinct.
- On a long build log or a folder of linked quotes, Balanced keeps short attachments, lines with filenames and amounts
  in requested units eligible for spare space. In a log it gives the
  first and last example of a repeated message priority over the middle
  ones, even when job numbers change. A distinct value in the middle
  can still go missing. If you know the job number or date, put it in
  the question. Balanced gives the first line of a file you name priority
  over the headers of linked files. Even then, other lines can be left
  out when many files compete for space. Use `--inspect` to see the original text and line numbers.
- All choices use the same limits. A checkpoint marked `complete`
  means all the lines the search picked as candidates fit. The search
  may have missed other lines. `balanced`, `fit` and `coverage` repeat the
  search when you reopen the question.
- Keep the private checkpoint outside the folder. It holds the question,
  instructions, project path, filenames, hashes and line numbers. It
  has no answer or transcript. Use only checkpoints you trust. The
  checksum detects accidental changes. A resume reopens the files and
  checks their versions again before returning. If you chose a search
  option, pass it again on resume. The checkpoint saves the question,
  and the command chooses how to search.
- Without `--inspect`, Juni sends the selected lines to the local Mei
  endpoint. The project experiment uses Majorana with Mei 1.2.11,
  an 8,192-token context and a 2,048-token reply allowance. The
  receipt includes the model answer and source lines. The benchmark
  checks the answer separately. Treat the receipt as project data.
