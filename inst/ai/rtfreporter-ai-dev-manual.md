# rtfreporter — AI developer manual

**This manual documents the rtfreporter 0.9.0.9000 codebase.**
Check it matches the tree you are working in — `DESCRIPTION`'s `Version:`.
If they differ, trust the tree, not this file.
The manual of an installed version is `rtfreporter::rtfreporter_ai_manual(which = "dev")`.
The released versions' manuals: [0.9.0](https://github.com/ichirio/rtfreporter/blob/v0.9.0/inst/ai/rtfreporter-ai-dev-manual.md), [0.8.2](https://github.com/ichirio/rtfreporter/blob/v0.8.2/inst/ai/rtfreporter-ai-dev-manual.md), [0.8.1](https://github.com/ichirio/rtfreporter/blob/v0.8.1/inst/ai/rtfreporter-ai-dev-manual.md), [0.8.0](https://github.com/ichirio/rtfreporter/blob/v0.8.0/inst/ai/rtfreporter-ai-dev-manual.md).

**Repo:** <https://github.com/ichirio/rtfreporter> ·
**Docs:** <https://ichirio.github.io/rtfreporter/>

> **How to use this file.** Attach it at the start of a chat session and say:
> *"Use this manual when working on the rtfreporter codebase."*
> 日本語で質問しても構いません（本文は英語ですが、回答は質問の言語で返ります）。

> **Scope: working *on* the package** — changing `R/`, adding an adapter,
> writing tests, opening a PR. *Using* rtfreporter to produce reports is the
> companion **AI user manual**
> (`https://ichirio.github.io/rtfreporter/ai/rtfreporter-ai-user-manual.md`).
> Attach **one** of the two, not both: the user manual forbids touching
> internals, this one requires it.
>
> This file serves **both access levels** — outside contributors working from
> a fork, and repository collaborators pushing branches directly. The work is
> the same for both; only §10 differs, and it says which row applies to you.

---

## 0. Invariants — never break these

These are not style preferences. A change that violates one is wrong even if
the tests pass.

1. **S3 throughout.** Every object is a plain S3 list. No R6, no S4, no
   R7/S7. The last R6 path was deleted in v0.0.41; nothing in `R/` mentions
   R6 today. Objects stay `dput()`-able and `saveRDS()`-clean.
2. **No third-party runtime dependency.** `Imports:` holds only packages that
   ship with R (`graphics`, `grDevices`, `grid`, `methods`, `stats`, `tools`, `utils`). Every integration —
   gt, gtsummary, rtables/tern, flextable, huxtable, ggplot2 — lives in
   `Suggests:` and is reached through `.need_pkg()`. Never move one to
   `Imports:`.
3. **twips are the only internal length unit** (1 inch = 1440 twips). Font
   sizes are half-points. Convert at the boundary, never in the middle.
4. **ASCII-only in R code.** Use `\uXXXX` escapes for anything else.
   Non-ASCII is fine in comments and roxygen, not in code.
5. **`NAMESPACE` is hand-managed.** `devtools::document()` regenerates
   `man/*.Rd`; it must not rewrite `NAMESPACE`. Edit exports deliberately.
6. **Immutable helpers.** An internal mutator returns a *new* copy; it never
   modifies its argument in place.
7. **`"none"` means omit.** A border side of `"none"` emits no RTF command at
   all — not a zero-width border.
8. **One output style.** The package renders the conventional clinical TFL
   layout and nothing else. A feature that would not appear on a real
   clinical TFL is out of scope; say so rather than adding it.

---

## 1. Orientation

`DESCRIPTION` is at the repository root — **the repo is the package**.

```
R/            52 files, ~22k lines      man/          generated, committed
tests/testthat/  ~110 files             vignettes/    user guides
inst/resources/  RTF command templates  vignettes/articles/  site-only articles
inst/rtf-examples/  committed sample output    data-raw/  generators (never shipped)
pkgdown/assets/  static site files (this manual)
```

Authoritative prose, in order of usefulness:

| Topic | Document |
|---|---|
| Architecture, object model, pipeline | `vignettes/articles/architecture.Rmd` |
| Adding a table-object adapter | `vignettes/articles/extending-adapters.Rmd` |
| Workflow, branching, versioning, releases | `CONTRIBUTING.md` — its *Contributor vs Collaborator* table is the authority on the fork/direct split. `main` is protected: a PR needs the required checks to pass and one approving review. |
| Orientation + invariants | `AGENTS.md` |
| Why S3 and not R6 | `LEARNING.md` — the post-mortem: why the R6 scaffolds, the chained border builders and the shared mutable theme each failed to pay, including the one class that looked justified and still did not survive. |
| Public classes and their constructors | `vignettes/articles/architecture.Rmd` |

If a document and the code disagree, fix whichever is wrong — do not paper
over it.

---

## 2. The object model

```
rtf_document          public S3, built by the pipe API
  ├── contents[]      one entry per page: rtftable | rtfplot
  ├── titles[]        per-page title block (character vector)
  ├── footnotes[]     per-page footnote block
  └── sections[]      header/footer per page-range (via from_page)

rtftable              one table (single- or multi-data.frame)
  ├── data / data_list
  ├── col_header(_list)   character labels row | stacked spanning rows
  ├── col_spec            per-column align / bold / italic / indent / border
  ├── cell_styles         per-cell overrides, one element per body row
  ├── border              rtf_table_border (zones)
  └── width / height / padding / valign fields

rtfplot               one embedded PNG/JPEG figure
```

`rtf_document` is the public surface. Internally it becomes an `rtfreport`
via `.pipe_doc_to_rtfreport()`, is checked by `.rtfreport_validate()`, and is
handed to the renderer.

---

## 3. The rendering pipeline

```
rtf_document() |> rtf_section() |> rtf_tables() / rtf_figures()
        │
        ▼  .pipe_doc_to_rtfreport()      pipe API -> internal rtfreport
   rtfreport
        │  .rtfreport_validate()         auto-default section, checks
        ▼
   generate_rtfreport(doc, "out.rtf")    R/generate_rtfreport.R
        │  .render_rtftable() / .render_rtfplot()
        ▼
   .rtf text
```

The renderer is **pure string assembly**. Command templates live in
`inst/resources/rtf_commands.R`; size and spacing defaults in
`inst/resources/rtfreporter_defaults.R`, so they can be tuned without touching
code. Nothing in the renderer should compute layout policy — that belongs
upstream, in the object.

---

## 4. `as_rtftables()` — the hub, and the kwargs contract

`R/as_rtftables.R` is the single entry point from an external *table object*
to a list of `rtftable` pages. Every source is reduced to one intermediate,
the **kwargs list**, and the rest of the pipeline consumes it identically:

```r
list(
  data            = <data.frame>,   # REQUIRED: the rendered body (character cells are fine)
  col_header      = <chr vector | stacked spanning rows>,
  col_spec        = list(list(col = 1L, align = "left"), ...),
  cell_styles     = <list, one element per data row, or NULL>,
  titles_block    = <chr vector | NULL>,   # becomes the page title
  footnotes_block = <chr vector | NULL>    # becomes the page footnote
)
```

Everything else — sorting, pagination, slicing `cell_styles` per page,
replicating shared metadata onto every page, attaching the title/footnote
blocks as the `rtf_titles` / `rtf_footnotes` attributes `rtf_tables()` reads —
is `as_rtftables()`'s job. **An adapter never builds an `rtftable`.**

Order inside `as_rtftables()`, which matters when adding a hook:

```
extract (adapter)
  -> stub fold (stub = stub_spec(), listing = hook)
  -> sort (sort_by / sort_desc)        so grouping sees ordered rows
  -> paginate (.paginate_df())         drop_cols are still PRESENT here
  -> .apply_col_drop()                 removes them, reindexes every
                                       position-indexed argument
  -> rtftable() per page
```

That ordering is why a column can decide the page breaks and never be
printed. Any new position-indexed argument must be added to the reindexers in
`R/col_drop.R`, or it will silently point at the wrong column after a drop.

---

## 5. Adding a table-object adapter

Six steps (step 4 has four edits); the full version is `vignettes/articles/extending-adapters.Rmd`.

1. **Detector** — a cheap, side-effect-free predicate in
   `R/<pkg>_adapter.R`: `.is_mypkg_tbl <- function(x) inherits(x, "mypkg_table")`
   (S4: `isS4(x) && methods::is(x, "MyClass")`).
2. **Token resolution** — `read_meta =` lets users opt in/out of metadata.
   List the tokens and call `.resolve_meta_tokens(read, allowed, label)`
   (`R/as_rtftables.R`) as the other adapters do:
   `.MYPKG_TOKENS_ALL <- c("col_header", "alignment", ...)`.
3. **Extractor** — return the kwargs list of §4. Start it with
   `.need_pkg("mypkg", "Reading a mypkg table")` (`R/need_pkg.R`), not a bare
   `requireNamespace()`: missing stops, older than the `Suggests` minimum only
   warns, once per session.
4. **Wire it in** — add the detector in four places; none is optional:
   - `as_rtftables.default()`, list-input guard: needed only for a plain list
     (not a data frame, not S4), so it is not read as a list of items.
   - Same function, the `if (.is_gt_tbl(x)) ... else if` chain: a branch that
     sets `body`, `kw`, `cell_styles`, `titles_block`, `footnotes_block`. A
     class that is also a data frame (huxtable, rlistings) goes before
     `is.data.frame(x)`. Add the type to the final `stop()` message.
   - `as_rtftable()` in `R/as_rtftable.R`: it stops on a type it does not
     know, so add the detector to its test and message. The requirements that
     list the types (`FR-TB102`, `FR-TB106` in
     `inst/validation/requirements.csv`) change with it.
   - `.is_table_source()` in `R/content.R`: `rtf_tables(doc, x)` uses it. Without
     the detector `x` falls to `rtfplot()` as a figure (a data-frame class
     becomes a plain table, losing the metadata). `as_rtftables(x)` works
     either way, so also test `rtf_tables(doc, x)`.
5. **Declare** — `mypkg (>= x.y)` in `Suggests:` of `DESCRIPTION`; never
   `Imports:`. That entry is the only place a minimum version is written:
   `.need_pkg()` reads it at run time, so no version appears in R code.
6. **Tests and docs** — `tests/testthat/test-mypkg-adapter.R` with every test
   wrapped in `skip_if_not_installed("mypkg")`; FT/FR ids per test and the FRs
   in `inst/validation/requirements.csv` (CONTRIBUTING.md); document the new
   `read_meta` tokens and add the type where the supported types are listed
   (`?as_rtftables`, `?as_rtftable`, `?rtf_tables`, `README.md`,
   `_pkgdown.yml`); `devtools::document()`.

A package that depends on rtfreporter registers an `as_rtftables` S3 method
instead of adding a branch; see the article.

Existing adapters to copy from: `gt_adapter.R` (gt / gtsummary / tfrmt),
`rtables_adapter.R` (rtables / tern), `flextable_adapter.R`,
`huxtable_adapter.R`, `rlistings_adapter.R`.

---

## 6. The post-hoc verb pattern

`R/style_verbs.R` holds `style_header()` / `style_cols()` / `style_body()` /
`style_zone()` / `add_header_row()` / `set_col_header()`. Every one of them:

* is an **S3 generic with an `rtftable` method and a `list` method** — one
  call styles a single table or every page of an `as_rtftables()` result;
* is applied **eagerly** — there is no lazy layer machinery;
* merges **last-writer-wins, per side / per field** (the renderer's border
  rule, generalised).

The `list` method maps over pages via `.style_map_pages()`, which insists
every element is an `rtftable` and names the offending index if not. Add a new
verb by following that shape, not by inventing a second dispatch style.

Coordinate systems differ and the difference is deliberate:

| Entry point | Positions refer to |
|---|---|
| `rtftable(col_header = )` / `as_rtftables(col_header = )` | the **source body**, before `drop_cols` / the `stub` fold |
| `set_col_header()`, `style_*()` | the **final printed table** |

`rtf_columns()` lists the final names; `header_map()` shows where each header
cell actually landed. Use them in tests instead of reaching into `$col_header`.

---

## 7. Code conventions

**Naming.** Exported functions are `snake_case` and mostly `rtf_*` /
`as_rtf*` / `style_*` / `fmt_*`. Internals are `.dot_prefixed` and are never
exported. Package-local constants are `.SCREAMING_SNAKE`.

**Errors.** One shape throughout — backtick the argument, say what was got,
say what to do, and suppress the call:

```r
stop(sprintf(
  "`%s(rows = )` positions must be in 1..%d.", verb, total), call. = FALSE)
```

A long message may continue onto further lines to name the fix. Messages are
part of the API: several tests match on them, so changing one means updating
its test deliberately, not incidentally.

**Optional packages.** `.need_pkg("gt")` — missing is an error, too old is a
warning and the call proceeds. Minimum versions come from rtfreporter's own
`DESCRIPTION` at run time, so a version literal is never repeated in R code.

**Defaults.** Configurable defaults are ordinary options under
`rtfreporter.*`, seeded by `.onLoad()` without clobbering a site's existing
values. The single source of truth is `.rtfreporter_factory_defaults()` in
`R/defaults.R`. Resolution order: explicit argument → option → factory
default. Do not add a second defaults mechanism.

**Deprecation.** `.deprecate_once()` (in `R/rtf_border.R`) warns once per
session. Deprecate in a minor, remove only in a major.  (Nothing is deprecated
in 0.9.0: it removed the lot, #788 and #975.)

---

## 8. Tests

```r
devtools::test()          # all must pass before merge
devtools::test_active_file()
lintr::lint_package()     # must be clean; config in .lintr (lints R/ only)
```

* testthat **edition 3**, one `test-<topic>.R` per source area.
* Fixtures are local `.` -prefixed helpers at the top of the file
  (`.sv_df()`, `.sv_tbl()`), not shared globals.
* For rendering behaviour, **render and match the RTF text** rather than
  inspecting the object — that is what `.sv_rtf()` / `.sv_row_counts()` do.
  A test that only checks the object can pass while the output is wrong.
* Guard every optional-package test with `skip_if_not_installed()`.
* When you fix a bug, add the failing case **and** the neighbouring cases
  that already worked, so the next change cannot re-break the boundary.
* **No withr** (it is not a dependency): use `tempfile()`, `dir.create()` and
  `on.exit(unlink(...))`.
* While you work, run the tests of the area you changed and `lintr` on the
  changed files; before you push, the four pre-push checks (§14).
* Run tests where they are; never copy them into a temporary folder
  (`testthat` would read that folder's `setup*.R`).
* Point `R_USER_CONFIG_DIR`, `R_USER_DATA_DIR` and `R_USER_CACHE_DIR` at a work
  folder, never at the user's own.
* Run the tests in one R session too (`testthat::test_dir()` on the installed
  package), not only one file at a time: per-file runs miss interference
  between tests.
* Split a source file before it passes 2,000 lines.
* **Fictional data only.**  No company, study or patient data in code, tests,
  fixtures, examples, issues or pull requests, and none sent to an AI service.

---

## 9. Documentation

* **roxygen** above the function; `devtools::document()` regenerates
  `man/*.Rd` and **both are committed in the same PR**.
* **Explain features directly.** Do not compare with other packages; naming
  one is fine where it is the actual subject (an adapter reading a gt table,
  a ggplot2 figure).
* **`NAMESPACE` is hand-edited.** Never let a tool rewrite it.
* `_pkgdown.yml` has a `reference:` section listing every topic — a new
  exported function must be added to it or the pkgdown build fails on an
  unlisted topic.
* Articles live in `vignettes/articles/` (site only); user-facing vignettes in
  `vignettes/`. Several articles have a `-ja` Japanese twin — update both.
* A PR never edits `NEWS.md`, `CHANGELOG.md` or `Version:`; the PR
  description's *User-visible change (for NEWS)* field carries the change (§14).
* Regenerate committed examples from the working tree, never from an
  installed build: `Rscript data-raw/gen_tlg_catalog_rtf.R` from the package
  root (the generators `source("data-raw/_load.R")`, which uses
  `pkgload::load_all()`). An installed build lagging the tree is how six
  examples once shipped with a literal `{orientation_cmd}` in the preamble.

---

## 10. Workflow

```
issue ─▶ agree approach ─▶ topic branch ─▶ PR ─▶ green CI ─▶ review ─▶ merge
```

Everyone follows the same lifecycle, the same branch names and the same
version rule. **One thing differs — where the branch lives — and it follows
from write access.** Check it before generating any `git push` or
`gh pr create`:

```bash
gh api repos/ichirio/rtfreporter --jq .permissions.push   # true = Collaborator
```

| | **Contributor** (`push: false`) | **Collaborator** (`push: true`) |
|---|---|---|
| Push the branch to | **your fork** (`git remote add upstream` the canonical repo, keep your `main` pristine and fast-forward it from upstream) | `ichirio/rtfreporter` directly |
| Open the PR | `gh pr create --repo ichirio/rtfreporter --base main --head <you>:<branch>` | `gh pr create --base main` |
| Apply labels | a Collaborator does it for you | yourself |
| Releases — minor/major bump, tag, GitHub Release | not available | Collaborators only |

**Stop at "the PR is open."** Reviewing, approving and merging are human
decisions: `main` requires an approving review, and GitHub does not accept a
self-approval, so an agent cannot complete a merge legitimately on its own.
Report that the PR is ready and green, and wait to be asked — never merge on
your own initiative, and never reach for an administrative override to get
past a protection rule unless the repository owner has told you to in this
session.

* **Every change starts as an issue.** For the maintainers' own agent:
  `exec:agent` on an issue means an agent may implement it; `exec:human` /
  `exec:hold` / no label mean it may not — report the issue and stop. An
  outside contributor needs no `exec:*` or `priority:*` label and may take any
  issue a maintainer has pointed them to.
* **Branch name:** `<type>/<issue>-<slug>` — `feat` `fix` `docs` `chore`
  `refactor` `test` `perf` `ci`. Bare issue number, no `#`.
  Example: `fix/453-named-label-row-guard`.
* **PR body** carries `Closes #N` (or `Refs #N` for one cut of an umbrella
  issue, which stays open as a tracker with a checklist).
* **Version:** the standard R scheme — a release is `X.Y.Z`, development is
  `X.Y.Z.9000`, and the three-component part names the **last release**. A PR
  never edits `Version:`, `NEWS.md` or `CHANGELOG.md`: the maintainers write
  NEWS and bump the version when they tag or release, and `version-guard`
  accepts a PR with no version change. Touching `X`, `Y` or `Z`, or
  lowering the version, fails `version-guard` unless the PR carries the
  `release` label. Digits and dots only — `0.8.0-rc` is a malformed R version.
* **Releases.** A release ships whatever is on `main`, so a release carrying a
  feature is a MINOR — there is no patch that contains a feature. When a fix
  must ship but the feature on `main` is not ready to freeze, the answer is a
  hotfix cut from the release **tag**, after which `main` must be moved to
  `X.Y.(Z+1).9000` or it is left lower than the version just released. While
  `MAJOR` is 0 the package is not formally released, so a MINOR may remove
  public API; from v1.0.0 that needs a major. `CONTRIBUTING.md` has both
  procedures — follow them rather than improvising a number.
* **CI:** the required checks must pass (`R-CMD-check` matrix with 0 errors /
  0 warnings, `pkgdown`, `test-coverage`); `version-guard` and `lint` also
  run. A first-time contributor's workflows wait for a maintainer's approval,
  and CI runs when the PR is opened, not on pushes to a fork's branches.
* **Before pushing:** `devtools::document()`, then the four checks in §14.

---

### Git work for a contributor

If you are an agent working for a contributor, you do the git work as well.
Their fork is `origin`; `https://github.com/ichirio/rtfreporter.git` is `upstream`
(`git remote add upstream <url>`, one time only). Check with `git remote -v`
before you start. Run `git status` first; if the working tree has uncommitted
changes, commit them or ask, and never discard them.

#### Update the fork's main

Do this before every new piece of work. A fork does not update itself. Keep
`main` pristine: never commit to it.

```bash
git checkout main
git fetch upstream
git merge --ff-only upstream/main
git push origin main
```

Then cut the topic branch: `git checkout -b <type>/<issue>-<slug>`.

#### If the fork's main has gone stale or has its own commits

If `git merge --ff-only` fails, `main` has commits upstream does not have.
Stop and tell the contributor which commits (`git log upstream/main..main`).
The reset below discards them, so run it only after they agree, and keep the
work on a branch first:

```bash
git branch my-old-work main
git fetch upstream
git checkout main
git reset --hard upstream/main
git push origin main --force-with-lease
```

This is the only time `main` is ever force-pushed.

#### Rebase a topic branch on upstream/main

Do this when the branch has fallen behind, or when CI or a reviewer asks for it.

```bash
git fetch upstream
git checkout <topic-branch>
git rebase upstream/main
```

If there are conflicts, git stops at each one:

1. `git status` lists the conflicted files. Open each one and keep both
   sides' intent: upstream's change and the contributor's.
2. If you cannot tell what a side intended, read its commit
   (`git log -p upstream/main -- <file>`). If you still cannot tell, run
   `git rebase --abort` and ask. Don't guess.
3. `git add <file>`, then `git rebase --continue`. Repeat until it finishes.
   Never edit `Version:` or `NEWS.md` to settle a conflict; take upstream's.

Then run the tests of the area you changed again, because a rebase changes the
code under them. Only when they pass:

```bash
git push --force-with-lease origin <topic-branch>
```

- `--force-with-lease` on the topic branch only: a rebase rewrites its history,
  so a plain push is refused.
- Never use plain `--force`. If `--force-with-lease` is refused, someone else
  pushed to the branch: fetch and look at what they pushed before going on.
- Never force-push `main`, except for the stale-fork reset above.

#### When CI or a review asks for a rebase

- "This branch is out of date" or "has conflicts": rebase as above and push. The
  pull request updates by itself; don't open a new one, and don't close it.
- CI failed: read the failed step's log first. If the failure comes from your
  change, fix it in a new commit on the branch. Rebase only if upstream
  has moved past a fix you need.
- A review asked for changes: add commits on the branch and reply on the pull
  request. Don't rewrite history that the reviewer has already read, unless
  they asked for a rebase or squash.
- Stop and ask the contributor if a rebase would drop commits you didn't
  write, or if conflicts reach beyond the files they changed.

## 11. Source-file map

| Area | Files |
|---|---|
| Public pipe API | `pipe-composition.R` |
| Objects | `rtftable.R`, `rtfplot.R`, `rtfreport.R`, `rtf_page.R` |
| Renderer | `generate_rtfreport.R` (+ `inst/resources/rtf_commands.R`) |
| The hub | `as_rtftables.R`, `as_rtftable.R` |
| Adapters | `gt_adapter.R`, `rtables_adapter.R`, `flextable_adapter.R`, `huxtable_adapter.R`, `rlistings_adapter.R` |
| Column headers | `col_header.R`, `col_header_values.R`, `col_resolve.R`, `header_source.R` |
| Stub / hierarchy | `stub.R`, `stub_spec.R`, `stub_vars.R` |
| Listings | `listing.R`, `listing_fit.R` |
| Pagination | `paginate.R`, `paginate_cols.R`, `col_drop.R`, `sort_body.R` |
| Blank rows | `blank_rows.R`, `set_blank_rows.R` |
| Styling & borders | `style_verbs.R`, `element_style.R`, `rtf_border.R`, `rtf_table_style.R` |
| Widths & text metrics | `block_width.R`, `text_width.R`, `decimal_split.R` |
| Formatting | `format_count_pct.R`, `num_format.R`, `cell_format.R`, `catx.R`, `collapse_repeats.R` |
| Assembly | `assemble_rtf.R`, `assemble_spec.R`, `rtf_replace_text.R` |
| Tables from an ARD | `ard_tables.R` (immediate), `table_plan.R` (the plan) |
| Infrastructure | `defaults.R`, `zzz.R`, `need_pkg.R`, `dots_check.R`, `font_table.R` |

---

## 12. The plan engine — tables from an ARD (`ard_tables.R`, `table_plan.R`)

Two layers, and the second one is built on the first:

* **`ard_tables.R`, the immediate functions.** `normalize_ard()` flattens a
  cards ARD. It turns the group pairs into key columns, adds `.kind`
  (`continuous` / `categorical`, decided from the row contents), `.label`,
  `.depth` and `.overall`, and keeps the column variable's own tabulation
  as `.key_own` rows. `widen_ard()` fills the templates and pivots the
  columns. `pull_ard()`, `list_ard_keys()`, `cell_rows()` and
  `overall_row()` are helpers around them.
* **`table_plan.R`, the deferred form.** `table_plan()` stores the data
  **untouched** plus `roles`. Each `plan_*()` verb appends one layer,
  `list(kind, fields, site)`, through `.plan_layer()`. `site` is the
  author's call, so an error at the end can say which line declared it
  (`.plan_blame()`). `.plan_layer()` also gives the plan a **fresh cache
  environment**: a derived plan must never see its parent's cached columns.

**Resolution (`plan_apply()`)**

1. `stage = "auto"` goes as far as the plan declares (`.plan_reach()`): any
   display layer means pages, otherwise the table data frame.
2. The source kind (`.plan_source_kind()`) is judged from the **columns**
   alone, never a class or an attribute: `ard` (refused by `table_plan()`),
   `normalized`, `long` (keys plus `stat_name` / `stat`, from dplyr) or
   `wide`. A listing (`plan_listing()`) skips the ARD half entirely.
3. `"input"` is the long frame with the roles applied. `.plan_spread_args()`
   and the merged `cells` / `digits` layers become one `widen_ard()` call;
   `"table"` is its result. `"args"` returns `list(widen =, rtf =)` without
   running anything.
4. `.plan_to_pages()` runs the display half in a **fixed order**:
   `fmt_numeric()` (digits on a finished table) → `stub_cols()` when
   `plan_stub(before = TRUE)` → `as_rtftables()` → the widths →
   `set_col_header()` → `set_decimal_split()` → the `plan_cell_style()`
   styles in the order written → `plan_after()` functions →
   `paginate_cols()` → the title and footnote blocks.

**Rules to keep**

* **Last wins, per field** (`.plan_merge()`). `levels` and `labels` merge
  one key at a time. The same key twice in **one** call is an error (a typo),
  not a layering.
* **One job per verb, and no new vocabulary.** A verb's arguments are the
  names of the function that does the job (`widen_ard()`, `as_rtftables()`,
  `stub_cols()`, `set_col_header()`, `paginate_cols()`, `listing_spec()`).
  A new capability goes into that function first, then the verb passes it on.
  `table_plan()` takes the roles and nothing else.
* **Read nothing the author did not state.** Not the ARD's attributes, and
  not the `context` strings as meaning. A header population the ARD does not
  state becomes `NA` plus one warning listing the cells. **Never guess a
  number**, because a guessed N looks exactly like a right one.
* **cards stays in Suggests.** Guard with `.need_pkg()`, and in tests with
  `skip_if_not_installed("cards")`.
* **Declarations over `plan_after()`.** tflspec turns a plan into an Excel
  workbook (`tfl_as_table_spec()`) and back (`tfl_table_plan()`). A layer it
  can read survives that round trip. A `plan_after()` function does not. A
  new verb or argument should be one tflspec can write down, so tell its
  maintainer.
* **No aliases for renamed verbs or arguments** before CRAN. Rename, and fix
  every caller in the same PR.

**Tests** (`test-ard-tables.R`, `test-table-plan.R`)

* A verb is tested against **the same call written by hand**:
  `plan_apply(plan)` must `expect_equal()` the `as_rtftables()` /
  `widen_ard()` call it stands for. That is how "the verb only passes its
  arguments on" is checked.
* An error test checks the message says **what to write instead** (the
  verb or argument to use), not only that it fails.
* Behaviour that shows in the output is rendered and matched as RTF text.
  The users' sample reports written as plans must stay byte-identical to
  their hand-written programs. Re-run them after a change
  to resolution order or defaults.
* The AI user manual's §17 is executed by `test-ai-user-manual.R`, and
  every argument named in the manual's code is checked against `formals()`.
  A renamed argument fails there until the manual is updated.

---

## 13. Traps that have actually bitten

| Trap | What to do |
|---|---|
| A new position-indexed argument silently misaligns after `drop_cols` | add it to the reindexers in `col_drop.R` |
| A header written for the whole table, applied after `paginate_cols()` | set it **before** the column split, or pass `paginate_cols(col_header = )` |
| A guard that checks length but ignores `names()` | see #453 — decide on the shape the caller actually wrote |
| Committed examples regenerated from an installed build | always run the `data-raw/` generators from the package root |
| A new export missing from `_pkgdown.yml` `reference:` | the pkgdown workflow fails on an unlisted topic |
| Moving an optional package to `Imports:` "just to simplify" | it breaks invariant 2; use `.need_pkg()` |
| Fixing a doc without its `-ja` twin | the Japanese article silently goes stale |
| Trusting a prose document over the code | prose drifts; `R/`, `NAMESPACE` and `DESCRIPTION` do not. When they disagree, fix the document. |
| Non-ASCII slipping into R code | `R CMD check` flags it; use `\uXXXX` |
| A plan verb grew an argument its underlying function lacks | add it to the function first; the verb only passes it on (§12) |
| A derived plan reused its parent's cached columns | `.plan_layer()` replaces the cache; never share it between plan values |

**When something is not covered here:** read the article named in §1 rather
than inferring from the code alone — several decisions are recorded only in
prose, with the reasoning that makes them worth keeping.

---

## 14. Working on the repository: the rules

Each bullet is a summary; the file it names is the authority. Read that file
for the detail — this section deliberately does not copy it.

* **Code of Conduct** (`CODE_OF_CONDUCT.md`). Contributor Covenant 2.1, for
  issues, PRs, reviews and discussions alike. Keep every message factual and
  courteous; reports go to the maintainer address given in that file.
* **Issue → PR** (`CONTRIBUTING.md`, §10). Issue first, agree the approach,
  one topic branch off the latest `main`, PR against `main`. Never push to
  `main`, never merge. Issue, PR and commit text is in English.
* **PR template** (`.github/PULL_REQUEST_TEMPLATE.md`). Fill every section,
  do not delete them: *Summary* (what and why), *Related issue*
  (`Closes #N`), *Type of change* (fix / feature / breaking + migration /
  docs-tests-internal), *User-visible change (for NEWS)* (below),
  *Requirements, tests and regression* (every
  behaviour change needs a requirement in `inst/validation/requirements.csv`
  and a test named with its FT id (or an existing test mapped in
  `inst/validation/traceability_matrix.csv`, each mapping checked in
  `inst/validation/traceability_review.csv`), a deviation with its reason in
  `inst/validation/deviations.csv` where a test is not possible, and
  `validation/trace.R` and the three `test-validation*.R` tests passing; see
  *Quality assurance* in `CONTRIBUTING.md`), the *Checklist* (tests, roxygen + committed
  `man/*.Rd`, the four checks, no edit to `NEWS.md` or `Version:`,
  ASCII-only, no new hard dependency) and *Notes for reviewers*. Tick only
  what you did; name any check you could not run.
* **Issue templates** (`.github/ISSUE_TEMPLATE/`). *Bug report* (`[Bug] `,
  label `bug`): expected vs. actual, a minimal reprex with its output, the
  `.rtf` or a screenshot for rendering problems, `sessionInfo()`. *Feature
  request* (`[Feature] `, label `enhancement`): the real TFL deliverable,
  proposed behaviour, alternatives, and the scope note (invariant 8).
  `config.yml` sends usage questions to Discussions.
* **Pre-push checks — all four, every push.** The same four
  are listed in `CONTRIBUTING.md`; the maintainer requires all of them.
  Report the results in the PR body.

  ```bash
  R CMD build . && R CMD check --as-cran rtfreporter_*.tar.gz  # 0 errors / 0 warnings
  NOT_CRAN=true Rscript -e 'devtools::test()'   # full suite, nothing skipped on CRAN grounds
  Rscript -e 'pkgdown::check_pkgdown()'         # when exports, Rd or _pkgdown.yml change
  Rscript -e 'lintr::lint_package()'            # must be clean
  ```

* **Record the change in the PR description.**  A PR never edits `NEWS.md`,
  `CHANGELOG.md` or `Version:`, and there is no separate memo file.  Fill the
  template's *User-visible change (for NEWS)* field without being asked: one or
  two bullets in NEWS style (what a user can now do, or what is fixed, named by
  its function or argument), or "none" for an internal change; then "Breaking:
  no", or "Breaking: yes" with the migration.  The maintainers write `NEWS.md`
  from the merged PRs at release.  For example:

  ```markdown
  ## User-visible change (for NEWS)

  - `rtfplot()` and `rtf_figures()` take `render_format = "emf"`: a plot object is
    drawn as EMF with devEMF (in Suggests), at `render_width` x `render_height`
    inches.

  Breaking: no
  ```
* **Versioning** (`CONTRIBUTING.md` *Versioning & releases*, §10). The
  maintainers bump the version when they tag or release. The stamp at the top of this manual
  must equal `DESCRIPTION` (`test-ai-manual-version.R`); a PR leaves both
  alone.
* **`cran-comments.md`** (root, `.Rbuildignore`d). The note to CRAN's
  reviewers sent with a submission: check results (and why each NOTE is
  acceptable), test environments, and reviewer notes (examples write only
  to `tempdir()`, suggested packages are guarded, nothing reaches the
  network). It changes with a CRAN release, not an ordinary PR — but if
  your change adds a NOTE or breaks one of those reviewer notes, say so in
  the PR so it is updated before the next submission.
* **Other agent instructions** (`AGENTS.md`,
  `.github/copilot-instructions.md`). Short pointers to this manual and
  `CONTRIBUTING.md`; if one disagrees with this manual, fix it in your PR.
