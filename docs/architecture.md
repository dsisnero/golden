# Architecture

`golden` is a single Crystal shard with a small library surface, an interactive
review TUI, and a CLI binary.

## Source layout

```text
src/golden.cr         core: settings, update modes, filters/redactions,
                      comparators, serializers, config, pending lifecycle,
                      macros (assert_*), diff helpers
src/golden/cli.cr     Golden::CLI.dispatch — command parsing and text output
src/golden/review.cr  ReviewItem + InlineReviewItem + ReviewModel (Bubble Tea
                      TUI) and Golden.review!
src/golden_cli.cr     binary entry point (shard.yml target: golden)
examples/             runnable example specs
spec/                 characterization specs mirroring upstream behavior
testdata/             committed fixtures used by the specs
docs/                 user guide, architecture, testing, and parity notes
plans/                parity plan and inventory ledgers
vendor/insta          Rust upstream (git submodule, pinned)
vendor/insta-ruby     Ruby upstream reference (git submodule, pinned)
```

## Snapshot lifecycle

A snapshot name resolves to `#{dir}/#{group}/#{name}.golden` where `dir`
defaults to `testdata`. Several sibling artifacts exist:

| Path | Meaning |
| --- | --- |
| `<name>.golden` | accepted baseline (content only) |
| `<name>.golden.new` | pending candidate written on mismatch |
| `<name>.golden.meta` | JSON metadata sidecar: `name`, `created_at`, `line`, and optional `source_file`, `expression`, `description`, `info`, `input_file` |
| `<name>.golden.new.meta` | metadata staged with a pending candidate |

`Golden.require_equal` is the single write path used by all macros. It:

1. normalizes the output, then runs it through ANSI stripping (when enabled),
   redactions, and filters;

2. applies the serializer for the current settings, if any;

3. branches on the effective update mode:

   | Mode | Behavior |
   | --- | --- |
   | `Always` | overwrite `.golden` |
   | `No` | strict compare, raise on mismatch |
   | `New` | stage `.golden.new` on missing or differing output, regardless of CI |
   | `Unseen` | `.golden` on first run, `.golden.new` on mismatch |
   | `Auto` | strict in CI (`CI=true`, `TF_BUILD`), otherwise `New`-style staging |

4. compares with the configured `Comparator` (default exact string equality);

5. on mismatch raises with the snapshot summary (file, name, source, input
   file, expression, description, and info) followed by a unified diff, unless
   `GOLDEN_FORCE_PASS=1`.

When `GOLDEN_PENDING_DIR` (or `INSTA_PENDING_DIR`) is set, step 3 writes the
pending candidate under that directory instead, at the snapshot's path
relative to `Golden.dir`; `promote_pending!` maps it back through
`golden_path_for_pending` before moving it, and `discard_pending!` deletes the
pending file and its sidecar where they are.

`Golden.init` also installs an end-of-run reporter, mirroring insta-ruby's
`RSpec.after(:suite)` / `Minitest.after_run` hook into
`PendingReporter.flush_and_report!`. When `spec` is loaded it registers
`Spec.after_suite`; otherwise it registers `at_exit`. The hook calls
`Golden.report_pending!`, which prints pending file snapshots and pending
inline entries to stderr with a `golden review` hint. It is advisory (no exit
status change), runs at most once, and is disabled with
`GOLDEN_REPORT_PENDING=0`.

Snapshot assertions also append each touched file to
`GOLDEN_SNAPSHOT_REFERENCES_FILE` when it is set (with
`INSTA_SNAPSHOT_REFERENCES_FILE` as a fallback), the protocol cargo-insta uses
to find files no test referenced. The same end-of-run hook applies
`Golden.unreferenced` (`auto`/`reject`/`delete`/`warn`/`ignore`, default
`ignore`) after reporting: `delete` removes the snapshot and its metadata
sidecar, `reject` raises `Golden::UnreferencedSnapshotsError` so the runner
exits non-zero, and the references file is removed afterwards.

Writes are atomic: content goes to a temporary file in the target directory and
is then renamed over the destination, so an interrupted run cannot leave a
partially written baseline.

## Settings

`Golden::Settings` is a plain object holding the update mode, snapshot dir,
filters, redactions, comparator, serializer, metadata fields, and naming flags.
One instance is the global fallback; `with_settings` and `allow_duplicates`
clone the effective settings, push the clone onto a per-fiber stack keyed by
`Fiber#object_id`, and pop it in `ensure`. The stack is mutex-guarded because
Crystal fibers may run on several threads. Every runtime read and every mutator
(`add_filter`, `add_redaction`, `add_path_redaction`, `clear_*`, `remove_*`,
`dir=`, `update=`) goes through `Golden.settings`, so scoped overrides cannot
leak between fibers. `Golden.settings=` replaces only the global fallback.
Upstream keeps settings in thread-local storage; the fiber binding is the
documented analogue (see
[../plans/parity.md](../plans/parity.md#intentional-divergences)).

## Review TUI

`ReviewItem` precomputes everything a review needs: new content, old content
when a baseline exists, a unified diff (via the `similar` shard), an inline
word-level diff, and metadata-derived source context. `InlineReviewItem` does
the same for records in the inline-pending registry; accepting one patches its
source literal through `Golden.accept_inline_entry`. `ReviewModel` is a
Bubble Tea model that presents the list, a diff viewport, a source-context
overlay, and a help overlay. `Golden.review!` builds the model (file pendings
and inline pendings in one list), runs the program, applies
accept/reject/skip decisions, and returns `Array(Tuple(String, String))` of
`{name, action}`. A decision is recorded once per item, so a failed inline
patch reports `failed: ...` without retrying or repeating in the same session.

`bubbles` is a development dependency that the TUI requires; the core library
and the non-TUI CLI commands work without it.

## CLI

`Golden::CLI.dispatch(args)` returns a `String` (printed by `src/golden_cli.cr`)
so every command is testable without a subprocess. Commands: `review`,
`accept`, `reject`, `pending`, `status`, `clean`, `show`, `test-review`.
Shared flags: `--snapshot DIR`, `--json`, `--dry-run`, `--spec-cmd CMD`.

## Testing surface

Specs are characterization tests for upstream behavior. They deliberately cover
the same public API as the Rust crate: update modes, filters and redactions,
metadata sidecars, orphan detection, glob batches, serializers, path
redactions, and review-state transitions. See [testing.md](testing.md).

## Divergences from upstream

- Inline snapshots use a line-based patcher instead of a parser. Rust uses the
  `syn` parser and insta-ruby uses Prism; Crystal has no equivalent source
  patcher, so the guardrails are specified in
  [inline-snapshots.md](../plans/inline-snapshots.md).
- The Rust CLI subcommands (`cargo insta ...`) map to the `golden` binary;
  `test-review` is the equivalent of `cargo insta test --review`.
- Charm's Go `x/exp/golden` inspired the original API but is not a parity
  target and is not vendored.
