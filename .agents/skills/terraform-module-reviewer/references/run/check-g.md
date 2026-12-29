# Run Summary: Check G

> **Part of:** [terraform-module-reviewer](../../SKILL.md), [Check G](../check-g-behaviour.md)
> **Purpose:** The index a run reads for Check G, as [Reading by Depth](../../SKILL.md#reading-by-depth) says: each `rule_id`, when it applies, the provider facts it needs as [rule-facts.md](../rule-facts.md) gives them, and the sections that hold its text. It holds no rule text; the sections are operative.

When unsure whether a row's **Applies when** holds, it holds.

With `G-ladder` out of scope in `depth.json`, only the claim reading [Reading by Depth](../../SKILL.md#reading-by-depth) describes runs, and no row below and no section of [verification-ladder.md](../verification-ladder.md) is read.

Open [quoted-claims.md](../quoted-claims.md) only when the task's untrusted block has a title, description or comment that makes a claim, starting at [Marked Items](../quoted-claims.md#marked-items); otherwise no claim is read from prose and nothing of it is opened.

## Read First

When any row below applies: [Reads, Fails When and Severity](../check-g-behaviour.md#reads-fails-when-and-severity).

## Rules

| `rule_id` | Applies when | Provider facts | Sections |
|-----------|--------------|----------------|----------|
| `claim.fix-not-effective` | The verification record has a `claim` line. | none | [Check G](../check-g-behaviour.md#reads-fails-when-and-severity) |
| `claim.refuted` | The verification record has a `claim` line. | none | [Check G](../check-g-behaviour.md#reads-fails-when-and-severity) |
| `compat.expression-behaviour-changed` | The change edits an expression in a resource, data, module, local, variable, output or provider block, or a file an HCL read site names, or the record has a `trigger` or `change` line. | page; page entry when: The change adds a name to a `lifecycle` `ignore_changes` list of a block of the type. | [Check G](../check-g-behaviour.md#reads-fails-when-and-severity) |
| `review.verification-incomplete` | The verification record has a `behaviour:` line. | none | [Check G](../check-g-behaviour.md#reads-fails-when-and-severity) |

## Other Sections

| Section | Open when |
|---------|-----------|
| [Explaining the Differences](../check-g-behaviour.md#explaining-the-differences) | A `trigger` line ends with `complete` or carries `outstanding`. |
| [Worked Example: A List of Subnet Ids](../check-g-behaviour.md#worked-example-a-list-of-subnet-ids) | The change edits a list or set of identifiers. |
| [Worked Example: A Region Now Passed to a Data Source](../check-g-behaviour.md#worked-example-a-region-now-passed-to-a-data-source) | The change sets a direct argument of a resource or data block to a bare variable reference where the base set none. |
| [Worked Example: A Key a Dynamic Block Dropped](../check-g-behaviour.md#worked-example-a-key-a-dynamic-block-dropped) | The change makes a nested or `dynamic` block, a child module call or a local pass on an input or a key of one that the base dropped. |
| [Worked Example: An ARN Built From the Wrong Name](../check-g-behaviour.md#worked-example-an-arn-built-from-the-wrong-name) | The change edits an output value, or a local an output reads. |
| [Suggested Fixes](../check-g-behaviour.md#suggested-fixes) | Check G reports a finding. |
| [Triggers](../verification-ladder.md#triggers) | The record has a `behaviour:` or `trigger` line. |
| [Levels](../verification-ladder.md#levels) | The record has a `trigger` or `claim` line. |
| [The Claims File](../verification-ladder.md#the-claims-file) | The record has a `claim` line. |
| [Ladder Record Observations](../verification-ladder.md#ladder-record-observations) | The record has a `change` line. |
| [States](../verification-ladder.md#states) | The record has a `trigger` or `claim` line. |
| [Evidence to Verdict](../verification-ladder.md#evidence-to-verdict) | The record has a `trigger` or `claim` line. |
