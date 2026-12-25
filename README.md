# Juni

Juni is a general-purpose agent harness for the Mac. We're exploring how
a local language model can work independently on a project over time.
You should be able to pick up where you left off a week ago without
having to explain the whole project again.

Say you're comparing quotes for a renovation. A contractor sends a revised
quote. You'd like Juni to update the comparison and point out that the
lower price now leaves out the flooring. If you ask how it knows, it
should be able to show you the relevant lines in both quotes.

The same problem comes up in software development. If someone changes
the code while you're away, you'd want Juni to check whether last week's
diagnosis still holds before it starts editing files.

## How Juni fits together

Juni is written in Swift and works with [Mei](https://github.com/tijs/mei).
Mei runs the model on your Mac. Juni gives it tools and keeps track of
what it does. You decide which actions to allow.

[Freehand](https://arxiv.org/abs/2612.02442) got us interested in how much
of the work a model can organize for itself. [Mingbird](https://arxiv.org/abs/2610.02001)
looks at where smaller models need help. One useful distinction is between
choosing how to fix a bug and checking that the fix works. We can leave
the first to the model and run a test to check the second.

A model can only read so much at once. [Zap](https://github.com/tkellogg/zap)
and [Tether](https://github.com/igormcsouza/tether) influenced how we think
about what it can afford to forget. In the renovation example, Juni could
set the quotes aside after comparing them, provided it knows which
versions it used and where to find them again.

We'd also like Juni to learn from work you've checked. If you compare
quotes regularly, Juni might save your method for spotting missing items
as a set of instructions or a small program. [SkillOpt](https://microsoft.github.io/SkillOpt/)
and [Growing Harness](https://arxiv.org/abs/2609.26760) explore those two
approaches. What matters is whether the method helps with the next
quote, especially if it looks quite different.

## Trying Juni

Start with [a project you can reopen](docs/TOOLS.md). The walkthrough
compares two quotes, saves the work and picks it up after one offer changes.
Try it in a scratch folder and check the sources before relying on the result.

T3 is our first interactive client. It talks to Juni through the Agent
Client Protocol (ACP). You can also use Juni from the command line.
The [release notes](https://github.com/tijs/juni/releases) describe each milestone.

[Getting started](docs/USAGE.md) · [Compare two quotes](docs/DOCUMENTS.md) · [Research](docs/RESEARCH.md) · [MIT license](LICENSE)
