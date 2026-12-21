# Research behind Juni

Juni is an experiment in how much responsibility a model can take on when
it runs locally. These projects have influenced what we want to try. Each
uses its own models and tasks, so a result elsewhere is a reason to run a
test here.

## How much guidance helps?

[Freehand](https://arxiv.org/abs/2612.02442) gives the model considerable
freedom to plan its work and manage its budget. [Mingbird](https://arxiv.org/abs/2610.02001)
studies the extra help smaller models need, including tests that check
whether a task is actually complete. SmallCTL explores how to help a
model recover when it gets stuck.

For Juni, a useful comparison is to run the same task with and without a
particular instruction. Keep the model, tools and time limit fixed. Check
the finished work independently. Repeat the test as the model changes.
An instruction that helps one model can get in the way of another.

## What can the model afford to forget?

[Zap](https://github.com/tkellogg/zap) gives a model a way to release parts
of its working memory. It uses a trained adapter and changes the live
attention cache. [Tether](https://github.com/igormcsouza/tether) keeps tool
output available for later searches.

We can try a simpler version in Juni. Keep the original material on disk,
then let the model choose which passages to send back to Mei. Keep track
of the source and its revision so the model can check for changes.
To see where this goes wrong, give the model the relevant passage directly
and compare its answer with one it had to find for itself.

Juni chooses what to include in a request. Mei runs the model and manages
its cache. Changing a conversation and submitting it again is something
Juni can do on its own. Editing live model state would require work in Mei.

## When is it worth writing a tool?

[CodeAct](https://arxiv.org/abs/2402.01030) explores letting the model
write code to carry out an action. A short program could check every row
in a spreadsheet and return just the discrepancies. We'd want to know
which data it read, how to test the calculation and whether we can safely
run it again after an interruption.

[Monty](https://github.com/pydantic/monty) is a reference for pausing and
resuming an isolated computation. [Rattle](https://github.com/anthropics/rattle)
takes a longer view of what we might formally prove about a program.

## What deserves to be reused?

[SkillOpt](https://microsoft.github.io/SkillOpt/) studies how to improve
written procedures. [Growing Harness](https://arxiv.org/abs/2609.26760)
explores putting recurring decisions into code. [VERSE](https://arxiv.org/abs/2610.02616)
and [LocalHarness](https://github.com/ahwurm/localharness/blob/main/docs/plugins/autoresearch.md)
influence how we'd evaluate a proposed change.

Start with a task where the result has been checked. Try the procedure
on a fresh example, change one of the inputs and test an unrelated task
as well. Count the time it took to create and use the procedure. If it
makes other work worse, we need to be able to remove it.

[EnvOpt](https://github.com/microsoft/EnvOpt) goes further and builds
practice environments from recurring failures. That involves training
a model. Our starting point is to see how far we can get with the model
we already have.
