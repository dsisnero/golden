# Development

## Prerequisites

- Crystal `>= 1.19.1` (the local toolchain is 1.22.x)
- `shards`
- `ameba` (`shards install` installs it as a development dependency)
- Optional, only for parity inventory work: Ruby 3+, Python 3, and the
  cross-language-crystal-parity skill with its Chiasmus tree-sitter toolchain

```bash
make install   # shards install
make test      # crystal spec
```

## Repository structure

See [architecture.md](architecture.md) for the module map and snapshot
lifecycle. In short: `src/golden.cr` is the library, `src/golden/cli.cr` the
command dispatcher, `src/golden/review.cr` the TUI, `src/golden_cli.cr` the
binary entry point.

## Upstream source of truth

| Upstream | Path | Pin | Role |
| --- | --- | --- | --- |
| [`mitsuhiko/insta`](https://github.com/mitsuhiko/insta) (Rust) | `vendor/insta` | `1.48.0` @ `3d62572f910cd19eba45673b37ad91293d82b689` | parity contract |
| [`marcoroth/insta-ruby`](https://github.com/marcoroth/insta-ruby) (Ruby) | `vendor/insta-ruby` | `v0.3.0` @ `500434be4370d68bc9bb224f25c541dde7b59df9` | secondary reference |

Both are git submodules. `.gitmodules` also declares `vendor/x` (Charm's Go
`x`), which is not checked out and is not part of parity work.

Refresh deliberately, never incidentally:

```bash
git -C vendor/insta fetch --tags
git -C vendor/insta checkout <tag-or-sha>
git add vendor/insta
```

After a bump:

1. update the pin table above, `AGENTS.md`, and `docs/resuming.md`;
2. re-base the parity ledger (`plans/inventory/*`) instead of appending rows;
3. record the old→new release notes in `plans/inventory/v<NN>_delta_triage.tsv`;
4. run `make inventory` and refresh the **Where we are** block in
   `plans/parity.md`.

## Day-to-day workflow

1. Pick the next feature from `plans/parity.md`.
2. Read the upstream module under `vendor/insta` and its nearest tests.
3. Add or port a failing spec in `spec/` first.
4. Implement the smallest change that turns it green.
5. Run `make format`, `make lint`, `make test`.
6. Update the plan and inventory, commit atomically with a `port: ...` message.

Full checklist: [resuming.md](resuming.md). Commit and review rules:
[pr-workflow.md](pr-workflow.md).

## Releases

Crystal shards are distributed from git tags, so a release is a commit plus an
annotated tag:

1. Bump `version:` in `shard.yml` and `Golden::VERSION` in `src/golden.cr` to
   the same value.
2. Move `## Unreleased` in `CHANGELOG.md` to `## <version> (YYYY-MM-DD)` and
   refresh the release bullets.
3. Refresh `plans/parity.md` (**Where we are** + release note) and any doc that
   states the current version.
4. Run `make format-check && make lint && make test && make inventory`.
5. Commit, tag `v<version>`, and push the commit and tag:

   ```bash
   git tag -a v<version> -m "golden <version>"
   git push origin main
   git push origin v<version>
   ```

6. Verify `git status` is clean and the tag is on `origin`.

## Configuration for consumers

Projects using the shard can create `.golden.yml` in their root:

```yaml
update_mode: "auto"
dir: "spec/testdata"
filters:
  - pattern: "\\d{4}-\\d{2}-\\d{2}"
    replacement: "[DATE]"
redactions:
  - pattern: "token=\\w+"
    replacement: "token=REDACTED"
```

`Golden.init` loads `GOLDEN_UPDATE` and auto-discovers the config file; see the
[README](../README.md) for the full public API and the
[Snapshot Testing Guide](guide.md) for update modes, CI behavior, and the
consumer environment variables.

## Environment variables

| Variable | Effect |
| --- | --- |
| `GOLDEN_UPDATE=1` | force update mode (writes `.golden` files) |
| `GOLDEN_FORCE_PASS=1` | write `.golden.new` on new snapshots instead of failing |
| `CI=true` / `TF_BUILD` | `Auto` mode compares strictly |
| `PORT_PARSER` | parser mode for `make inventory` (default `tree-sitter`) |
| `PARITY_SKILL_DIR` | overrides the installed parity skill path |

## Parity inventory

`plans/inventory/` tracks the Rust upstream (`vendor/insta`) at
`1.48.0` (`3d62572`), scoped to `insta/src` and `insta/tests`:

| File | Kind | Maintained by |
| --- | --- | --- |
| `rust_port_inventory.tsv` | curated ledger | hand-edited, status + `crystal_refs` |
| `rust_source_parity.tsv` | generated source manifest | `make inventory-refresh` |
| `rust_test_parity.tsv` | generated test manifest | `make inventory-refresh` |

`make inventory` runs the canonical checkers from the installed
cross-language-crystal-parity skill over all three. The curated ledger currently
reads: 136 `ported`, 0 `partial`, 0 `missing`, 418 `skipped`. Most `skipped`
rows are insta's content/serialization engine, cargo/nextest internals, and
documented divergences, which Crystal replaces with stdlib or does not expose.
Phases 1–6 are complete; the release history and current focus live in
`plans/parity.md`.

`vendor/insta-ruby` stays a behavior reference only (no Ruby ledger). If Ruby
parity becomes a contract, add a `ruby_port_inventory.tsv` and extend the
`inventory` target with the same scope/parser policy.

## Known gaps

- Inline snapshots are complete (4.1a–4.1e): assertions record pendings,
  update mode and `Golden.accept_inline!`/the CLI patch single-line literals,
  unsafe edits are refused, and `golden review` lists inline pendings and
  patches them on accept. See
  [../plans/inline-snapshots.md](../plans/inline-snapshots.md).
- The parity ledger is pinned to insta `1.48.0`. Bumping the vendored release
  requires re-basing the ledger rather than appending rows (see above); there
  is no unreleased upstream delta recorded yet.
- The skill's adversarial signoff still times out on this checkout; use
  `make inventory` plus `make test` until that is resolved (see
  [resuming.md](resuming.md)).
