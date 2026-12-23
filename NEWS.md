# rtfreporter (development version)

## Output can change

- `as_rtftables()` with a list now passes `first_rows` on (#1177). 0.9.0 took
  `first_rows` and then dropped it, so a list call paged as if it had not been
  given. Now the first element of the list takes it, as a single table does;
  the others do not. A list call with `page_by` or a function as `split` still
  ignores `first_rows`, as before, and does not stop. The other arguments
  (`split`, `max_rows`, `na`, ...) reach each element as they did; an argument
  you did not write is now seen by the element as left out, so each element
  uses its own default.
- A listing whose values contain line breaks keeps each record whole across a
  page break (#1051). A record is not cut between its lines (unless it is
  longer than a page), so pages can break at other rows than in 0.9.0 and may
  hold fewer lines. This is for listings from the rlistings package.
- Every RTF file now carries a style sheet with one Normal style and the
  `\adeff` / `\stshf*` font words in its header (#1110, #1224). The text of the
  file changes, also for documents with one font; what you see changes only at
  the document's last paragraph mark (see "RTF header" below).

## New

- `plan_is_empty()` tells whether a plan's table came out empty under
  `plan_empty()` (#1143).
- `plan_empty()`:
  - `when = "all_zero"`: a summary table whose counts are all 0 is empty
    (#1206);
  - `when = TRUE` or `FALSE`: your own judgment of whether the table is empty
    (#1210);
  - `border_top =` puts a rule above the sentence, and `align =` sets where the
    sentence stands (#1208). A sentence that stands alone is now one cell across
    the table with a rule under the titles and no column header.
- `plan_total(over = , row_label = )`: total over several column keys at once,
  and give the Total row its own label (#1172).
- A 0-row ARD with `plan_empty()` is a table: the column headers and the
  sentence (#1175, #1179, #1181, #1227). Without `plan_empty()` it stops as
  before. It also works with `plan_total()`, `plan_compare()`, `plan_levels()`,
  `plan_append()` parts, `plan_paginate_group()` and `plan_paginate_rows()`.
  With `plan_empty()` on a 0-row data frame, a `cols` or `rows` key that is not
  a column is made empty, so a misspelled key is not caught then (#1215).
- `plan_levels()` on a records plan (`table_plan(value = )`): a value you name
  for a column key that no record has is an empty column in its place. One
  message names such values; for a row or page key a value with no record gives
  no row and no page (#1204).
- `plan_total()` works with `plan_stat_groups()`'s `.stat_group` as a column
  key (#1212).
- `plan_col_header(values = list(n = "page"))` with
  `plan_paginate_rows(page_by = )` and one key: each page reads its own N
  (#1211).
- gt tables: `summary_rows()` and `grand_summary_rows()` rows now come across
  into the body (#1160, #1187).
- A message when a header or footer line may be longer than its cell: the line
  wraps, and a full page may then put its last rows on an extra, unnumbered
  page. It names the line and the full pages, and asks you to look at them and,
  if one has spilled, to shorten the line or lower `max_rows`; it gives no
  figure, because the widths are estimates. The pages are left as they are
  (#1207).

## Changed

- RTF header: the document now has a style sheet whose Normal style names the
  document's font per script (Latin, East Asian) and its size, and `\adeff`,
  `\stshfdbch`, `\stshfloch`, `\stshfhich`, `\stshfbi` take the default font's
  index also for a document of one font. So the last, empty paragraph mark takes
  the document's font and size and not Word's own Normal (#1110, #1224).
- `plan_total(direction = "cols")` and `"both"` with two column keys now work
  (they stopped before): a shift table's arms with their categories, the Total
  row in its block, first or last by `position`. The arms' N rows (BIGN) are no
  Total row and give no extra page (#1103, #1109).
- `normalize_ard()` on an ARD of only `cards::ard_total_n()` stops with a
  message that says to bind it with the table's statistics (#1092).
- A list, or an element that is not one text, inside a cell-template chain
  stops with a message naming the element (#1129).
- The "declared by" line in plan errors names the verb that set the layer, also
  when it was built with `do.call()` (#1147).
- `plan_empty()` with `plan_append()`: a part whose data has no row adds no row
  when the first plan is empty; the first plan's sentence stands for the whole
  (#1227).

## Fixed

- `plan_digits()` reaches the template of a guarded cell
  (`c(n == 0 ~ "0", "{n} ({p})")`), also in a row's own chain (#1153).
- A column header cell that spans an inner column key is one cell per value
  under each outer value (arm by sex: F and M under each arm); it stopped with
  an overlap before (#1171).
- `plan_col_header()`: a header cell over a group that has only one column (an
  arm with a single column) now prints the group's N instead of `N=NA` when the
  numbers are given for the group; a number for the cell's own key still wins
  (#1237).
- `plan_compare()` on an ARD with rows but no comparison record still makes its
  columns, empty, so a header over them resolves (#1181).
- `as_rtftables(list(plan))` works with a `table_plan` in the list (#1181).
- The condition for "every row filtered out" keeps its `simpleError` class and
  gets its own class `rtfreporter_all_rows_filtered` (#1181).
- `rtftable(list(df1, df2))`: `style_header()` styles the header that is built,
  and `blank_rows = -1` is after the last row of each data frame, not only the
  last (#1198).
- gt tables with two stub columns keep the footnote marks of their body cells;
  a mark in a right-aligned column is followed by a no-break space
  (#1160, #1187, #1189).
- `as_rtftables()` on an rlistings listing with no row gives a page of its
  header, with its titles, instead of stopping (#1232).
- `plan_append()` with an empty first part (`plan_empty(position = "replace")`)
  and a later part that has rows gives the later part's pages, with no
  sentence, instead of stopping with "no rows for ... NA"; when every part is
  empty it is the sentence alone (#1233).

# rtfreporter 0.9.0

Initial CRAN release.

rtfreporter writes the tables, listings and figures of a clinical study
report as RTF files.  It needs R 4.3 or later.

- Tables from an analysis results dataset (ARD, as built by cards and
  cardx): `table_plan()` maps the ARD to rows and columns, and the
  `plan_*()` verbs set formats, labels, totals, comparisons, sorting,
  styles and pagination.
- Tables made with gt, gtsummary, rtables, tfrmt, flextable or huxtable, or
  a data frame, come in through `as_rtftables()`.
- Listings: `plan_listing()` and `listing_spec()` lay out, wrap and page a
  listing by subject.
- Figures: `rtfplot()` and `rtf_figures()` place ggplot2 plots, image files
  or drawings as PNG or EMF.
- Pages: `rtf_document()`, `rtf_section()` and their parts set the page,
  fonts (including East Asian fonts), headers, footers, titles, footnotes,
  borders and page-number fields; `generate_rtfreport()` writes the file.
- Assembling: `assemble_rtf()` and `assemble_folder()` join RTF files into
  one document with a cover, table of contents and page numbers.
- Validation material: `rtfreporter_validation_kit()` copies templates for
  a company's own validation, and the package ships its requirements,
  traceability matrix and quality plan in `inst/validation`.
