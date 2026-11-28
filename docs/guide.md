# Snapshot Testing Guide

This guide explains the model behind `golden` and the workflow it supports. It
is adapted from the upstream documentation that defines our parity contract:

- insta's crate documentation, especially the "What are snapshot tests",
  "Updating snapshots", "Inline Snapshots", and "Settings" sections
  (`vendor/insta/insta/src/lib.rs`).
- insta-ruby's README, especially "When to reach for snapshots", "The
  workflow", and "Redactions" (`vendor/insta-ruby/README.md`).

All behavior described here is Golden's; where it differs from upstream, the
reason is recorded in the [parity plan](../plans/parity.md#intentional-divergences)
and [architecture notes](architecture.md#divergences-from-upstream).

## What snapshot tests are

Snapshot tests (also called approval tests) assert a value against a reference
value — the snapshot. Like `assert_equal`, they compare against something
fixed, but instead of a literal written by hand, the reference is a file
managed for you. That makes them practical when the expected value is large,
changes often, or would be tedious to construct manually.

You run the test; Golden compares the output with the stored snapshot. A match
passes. A difference fails with a diff, and the new output is staged so you can
review it and accept or reject the change.

A snapshot assertion is therefore two things at once:

1. a test that the output has not changed, and
2. a workflow for deliberately updating the reference when it should change.

## What Golden does

- Writes accepted output to `testdata/**/*.golden` files (configurable with
  `Golden.dir`).
- Stages differences as `*.golden.new` pending files instead of overwriting the
  baseline, so a passing suite can still be reviewed.
- Records metadata (source file and line, the captured expression, optional
  description and info) in `.golden.meta` JSON sidecars.
- Shows a unified diff on mismatch, with the snapshot summary (`Snapshot file`,
  `Snapshot`, `Source: path:line`, `Input file`, `Expression:`, description,
  and info) before the diff.
- Reviews pendings in an interactive TUI or through CLI commands, and reports
  them after the suite.
- Supports inline snapshots stored in the source file, patched on acceptance.
- Cleans up snapshots no test referenced, following cargo-insta's
  `--unreferenced` policy.

## When to reach for snapshots

Snapshots shine when you want to assert the whole thing without an assertion
for every detail:

- full JSON API responses and serialized payloads,
- rendered views, HTML, and templates,
- ASTs, compiler output, and generated code,
- CLI output, logs, and error messages,
- large configuration or report structures.

Snapshots are not a replacement for test doubles or record/replay tools. Those
control what goes *into* your code; snapshots assert what comes *out*. They
compose well: a cassette or fixture pins the input while a snapshot reviews the
output.

Prefer a focused assertion when the important part is one value (a status code,
an ID, a boolean) — a snapshot of the whole payload makes the intent harder to
see and the test noisier to review.

## The workflow

1. Write a test with one of the `Golden.assert_*` macros, or
   `Golden.assert_inline_snapshot` for an inline value.
2. Run the tests. A missing baseline or a changed value fails and writes a
   pending snapshot (`.golden.new`, or an entry in the inline registry).
3. Review the pending changes:

   ```bash
   golden review        # interactive TUI
   golden pending       # list them
   golden accept        # accept all
   golden reject        # discard all
   ```

4. Accepting promotes the pending file (and its metadata) to the baseline. The
   next run passes.
5. When the output changes again, the test fails with a diff and the cycle
   repeats.

Reviewing never re-runs your tests. Pending files are written at assertion time
during the test run, so `golden review` and `golden accept` are pure file
operations and stay fast even on a large suite. One change that touches many
snapshots is one review session, not many hand-edits.

`Golden.init` installs an end-of-run reporter (`Spec.after_suite`, or `at_exit`
outside specs) that prints any remaining pendings with a `golden review` hint.
It is advisory and never changes the exit status; set `GOLDEN_REPORT_PENDING=0`
to disable it.

### Automating acceptance

For a deliberate bulk update, bypass review in one run:

```bash
GOLDEN_UPDATE=1 crystal spec
```

or wrap a block in update mode:

```crystal
Golden.with_settings(update_mode: Golden::UpdateMode::Always) do
  Golden.assert_snapshot("report", output)
end
```

Always review the resulting diff before committing. In CI, `Auto` mode compares
strictly instead of staging, so new or changed output fails the build rather
than passing silently.

## Snapshot files

A snapshot named `name` lives under `Golden.dir` (default `testdata`), optionally
prefixed by `Golden.group`:

```text
testdata/
  MyClass/
    renders_index.golden          # accepted baseline
    renders_index.golden.meta     # JSON metadata sidecar
    renders_index.golden.new      # pending candidate (staged on mismatch)
    renders_index.golden.new.meta # metadata for the candidate
  .golden-inline.json             # pending inline snapshot registry
```

- `.golden` files contain only the snapshot content. Text snapshots store the
  processed string; `assert_json_snapshot` and `assert_yaml_snapshot` store
  pretty-printed JSON/YAML; `assert_binary_snapshot` stores base64.
- `.golden.meta` records `name`, `created_at`, `line`, and, when available,
  `source_file`, `expression`, `description`, `info`, and `input_file`.
- `.golden.new` is staging state, never a committed baseline.
- `.golden-inline.json` tracks inline snapshots that need review. It is
  transient and should not be committed.

Names can be suffixed (`name@unit.golden` with `snapshot_suffix`) and prefixed
with the macro's module (`Module/name.golden` with `prepend_module_to_snapshot`,
off by default in this shard). See the README's
[Snapshot Naming](../README.md#snapshot-naming) section.

## Updating snapshots

`Golden::UpdateMode` mirrors insta's `INSTA_UPDATE` modes, with Golden's file
layout:

| Mode | Behavior |
| --- | --- |
| `Auto` | default. Strict comparison in CI; otherwise stage pendings for review |
| `New` | stage a `.golden.new` when the baseline is missing or differs |
| `Unseen` | accept previously unseen snapshots directly; stage differences to existing ones |
| `Always` | overwrite baselines without comparing (bulk update) |
| `No` | never write; fail on mismatch or a missing baseline |

Set the mode with `Golden.settings.update_mode`, `Golden.update = true/false`
(Always/No), `Golden.with_settings(update_mode:)`, or `GOLDEN_UPDATE=1` for
Always. `Golden.init` reads the environment variable.

CI detection follows insta: `CI` set to `false`, `0`, or an empty string is not
CI; otherwise a set `CI` counts, and `TF_BUILD` is accepted as a fallback.
`Vercel`, `GitHub Actions`, and similar runners all set `CI`.

`GOLDEN_FORCE_PASS=1` keeps pending-mode runs green while still staging pendings
(it has no effect in `UpdateMode::No`, which never writes). Use it for
exploratory runs, not CI.

## Reviewing snapshots

The CLI is the review surface. It is described command by command in the
README's [Interactive Review](../README.md#interactive-review) and
[Pending Snapshots](../README.md#pending-snapshots) sections; the short version:

| Command | Purpose |
| --- | --- |
| `golden review` | TUI for file and inline pendings in one list |
| `golden pending [--json]` | list pending snapshots |
| `golden accept` / `golden reject` | apply or discard all pendings |
| `golden status` | counts for snapshots, pendings, metadata, and orphans |
| `golden clean [--dry-run]` | remove snapshots no test referenced |
| `golden show <snapshot>` | print a snapshot |
| `golden test-review` | run the suite, then open review on success |

Set `GOLDEN_PENDING_DIR` (or upstream's `INSTA_PENDING_DIR`) to keep pending
files outside the snapshot tree, for example when the snapshot directory is
read-only in CI. Paths mirror their snapshot-relative location.

Mismatch diffs use the `similar` shard by default. Set `GOLDEN_DIFF_TOOL` (or
`INSTA_DIFF_TOOL`) to render with an external tool such as `delta` or
`difftastic`; Golden falls back to the built-in diff if the tool fails.

## Inline snapshots

Inline snapshots keep the expected value next to the assertion instead of in a
`.golden` file:

```crystal
Golden.assert_inline_snapshot(output, "expected")
```

On mismatch Golden records a pending entry under `Golden.dir` and fails the
spec. Accepting patches the single-line string literal in place; rejecting
drops the entry without touching source. The patcher refuses ambiguous matches,
multi-line values, and paths outside the project root, leaving the pending entry
for a manual edit. See [Inline Snapshots in the README](../README.md#inline-snapshots)
and the [inline snapshot design](../plans/inline-snapshots.md).

## Filters and redactions

Volatile values (timestamps, IDs, generated paths) make snapshots fail on every
run. Clean them up before comparison:

- **Filters** rewrite the whole snapshot text: `Golden.add_filter(/.../, "...")`
  or `Golden.add_filter(&->(s : String) { ... })`.
- **Redactions** are regex substitutions: `Golden.add_redaction(/token=\w+/, "token=REDACTED")`.
- **Path redactions** rewrite JSON at jq-style selectors:
  `Golden.add_path_redaction("users.*.id", "[id]")`, including object keys via
  `$key`, computed values via `add_dynamic_redaction`, and helpers such as
  `rounded_redaction` and `sorted_redaction`.

Filters run after redactions: `process_output` strips ANSI codes when enabled,
applies redactions, then filters, and the configured serializer runs last.
Path redactions and JSON formatting happen inside the JSON/YAML macros before
that pipeline. See the README's
[Filters & Redactions](../README.md#filters--redactions) and
[Path-Based Redactions](../README.md#path-based-redactions) sections for the
selector grammar.

## Settings and configuration

Settings are bound to the current fiber. `Golden.with_settings` clones the
current settings, binds the clone for the block, and restores the previous
binding afterwards, so interleaved fibers cannot see each other's overrides.
This mirrors insta's per-thread `Settings::bind`; the difference is documented
in the [parity plan](../plans/parity.md#intentional-divergences).

Project-wide defaults belong in `.golden.yml`, loaded by `Golden.init`
(`auto_configure!`) from the project root:

```yaml
update_mode: "auto"
dir: "spec/testdata"
unreferenced: "warn"
filters:
  - pattern: "\\d{4}-\\d{2}-\\d{2}"
    replacement: "[DATE]"
redactions:
  - pattern: "token=\\w+"
    replacement: "token=REDACTED"
```

## Environment variables

| Variable | Effect | Upstream analogue |
| --- | --- | --- |
| `GOLDEN_UPDATE=1` | set `UpdateMode::Always` during `Golden.init` | `INSTA_UPDATE=always` |
| `GOLDEN_FORCE_PASS=1` | stage pendings without failing the run | `INSTA_FORCE_PASS` |
| `GOLDEN_REPORT_PENDING=0` | disable the end-of-run pending report | — (Ruby hooks only) |
| `GOLDEN_UNREFERENCED=MODE` | post-run policy: `auto`, `reject`/`error`, `delete`, `warn`, `ignore` | `INSTA_UNREFERENCED` |
| `GOLDEN_SNAPSHOT_REFERENCES_FILE=PATH` | record referenced snapshots across processes | `INSTA_SNAPSHOT_REFERENCES_FILE` |
| `GOLDEN_PENDING_DIR=DIR` | mirror pending snapshots outside the snapshot tree | `INSTA_PENDING_DIR` |
| `GOLDEN_DIFF_TOOL=CMD` | render mismatches with an external diff tool | `INSTA_DIFF_TOOL` |
| `CI`, `TF_BUILD` | CI detection for `Auto` and `UnreferencedMode::Auto` | same |

Each `GOLDEN_*` variable accepts the upstream `INSTA_*` name as a fallback, so a
project can share CI configuration while migrating.

## Unreferenced snapshots

A snapshot no assertion touched is usually dead. When
`GOLDEN_SNAPSHOT_REFERENCES_FILE` (or upstream's
`INSTA_SNAPSHOT_REFERENCES_FILE`) is set, assertions append each touched path to
that file; after the suite the configured policy applies: `delete` removes the
file and metadata, `reject` fails the run, `warn` prints, and `ignore` does
nothing (`auto` deletes locally and rejects in CI).

```bash
GOLDEN_UNREFERENCED=reject crystal spec
```

The equivalent manual API is `Golden.unreferenced_snapshots` and
`Golden.cleanup!`; `golden clean` and `golden status` expose the same state.
Because detection depends on recorded references, use the references file (or
`Golden.reset_tracking!` for in-process suites) rather than assuming every
`.golden` file is live.

## Differences from insta

Golden tracks insta as its parity contract but is not a byte-for-byte port. The
main intentional differences:

- snapshots are plain content files with JSON metadata sidecars, not YAML
  frontmatter containers; binary payloads stay base64 in the same file;
- the review TUI is part of the shard and supersedes `cargo insta review`;
- inline snapshots are patched line-by-line rather than through a parser;
- `prepend_module_to_snapshot` defaults to `false`;
- settings bind to fibers instead of threads.

The complete list, with rationale, lives in
[Intentional divergences](../plans/parity.md#intentional-divergences). Per-symbol
coverage is tracked in [`plans/inventory/`](../plans/inventory/).

## Further reading

- [README](../README.md) — installation and the full API surface
- [Architecture](architecture.md) — module map and snapshot lifecycle
- [Testing](testing.md) — how this shard's own specs are written
- [Development](development.md) — upstream pins and parity tooling
- [Resuming work](resuming.md) — session checklist
