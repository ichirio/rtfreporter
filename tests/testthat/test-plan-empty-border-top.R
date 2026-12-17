# plan_empty(border_top = ): a rule on top of the sentence's row, on an
# empty table only.  Invented counts.

.bt_ard <- function(n = c(0, 0)) {
  data.frame(ARM = c("Placebo", "Active"), variable = "DTHFL", variable_level = "Y",
             .label = "Y", .kind = "categorical", stat_name = "n", stat = n,
             stringsAsFactors = FALSE)
}

.bt_plan <- function(d = .bt_ard(), ...) {
  table_plan(d, cols = "ARM") |>
    plan_cells(categorical = "{n}", notes = FALSE) |>
    plan_empty("None.", when = "all_zero", ...)
}

# the table rows of the RTF a plan's pages write (\trowd lines, the
# header's and footer's left out)
.bt_rows <- function(p) {
  f <- tempfile(fileext = ".rtf")
  on.exit(unlink(f), add = TRUE)
  doc <- rtf_document() |>
    rtf_section(page = 1, secinfo = list(header = NULL, footer = NULL)) |>
    rtf_tables(plan_apply(p, "pages"))
  generate_rtfreport(doc, f, overwrite = TRUE)
  x <- readLines(f, warn = FALSE)
  grep("^\\\\trowd", x, value = TRUE)
}
# the row holding the sentence, and the row above it
.bt_at <- function(rows, text = "None.") which(grepl(text, rows, fixed = TRUE))[1L]
.bt_top <- function(row) grepl("\\clbrdrt", row, fixed = TRUE)
# the rule on the sentence's row, or on the leading blank row just above it
.bt_ruled <- function(rows) {
  i <- .bt_at(rows)
  .bt_top(rows[i]) || (i > 1L && grepl("\\trgaph0", rows[i - 1L], fixed = TRUE) &&
                         .bt_top(rows[i - 1L]))
}

test_that("FT-PL1208-1 [FR-PL1008]: (SR1269) the sentence alone has a rule on top: with a header, with none, under a leading blank row", {
  # the sentence alone (no column header, FR-PL1010): the rule under the
  # titles, on the sentence's row
  r <- .bt_rows(.bt_plan(position = "replace"))
  expect_identical(.bt_at(r), 1L)
  expect_true(.bt_top(r[1L]))
  # blank first and last rows: the leading blank row takes the rule; the
  # sentence's row has none of its own
  r <- .bt_rows(.bt_plan(position = "replace") |> plan_blanks(first = TRUE, last = TRUE))
  i <- .bt_at(r)
  expect_false(.bt_top(r[i]))
  expect_true(.bt_top(r[i - 1L]))
  expect_false(grepl("None.", r[i - 1L], fixed = TRUE))
  # FALSE: no rule
  r <- .bt_rows(.bt_plan(position = "replace", border_top = FALSE))
  expect_false(.bt_top(r[.bt_at(r)]))
})

test_that("FT-PL1208-2 [FR-PL1008]: (SR1269) a listing of no record and a paged table; the rows kept only with TRUE", {
  none <- data.frame(USUBJID = character(), AETERM = character())
  lp <- table_plan(none) |> plan_listing(listing_col("USUBJID"), listing_col("AETERM")) |>
    plan_empty("None.")
  # (a listing's leading blank row takes it)
  expect_true(.bt_ruled(.bt_rows(lp)))
  # a paged table: the sentence alone on its page
  r <- .bt_rows(.bt_plan(position = "replace") |> plan_paginate_rows(max_rows = 1))
  expect_true(.bt_top(r[.bt_at(r)]))
  # position last, the 0 rows kept: no rule by default; TRUE draws it
  # between the rows and the sentence
  r <- .bt_rows(.bt_plan())
  i <- .bt_at(r)
  expect_gt(i, 1L)
  expect_false(.bt_top(r[i]))
  r <- .bt_rows(.bt_plan(border_top = TRUE))
  expect_true(.bt_top(r[.bt_at(r)]))
})

test_that("FT-PL1208-3 [FR-PL1008]: (SR1269) a table that is not empty is unchanged; the argument is checked", {
  some <- .bt_ard(c(1, 0))
  plain <- table_plan(some, cols = "ARM") |> plan_cells(categorical = "{n}", notes = FALSE)
  want <- .bt_rows(plain)
  expect_identical(.bt_rows(.bt_plan(some, position = "replace", border_top = TRUE)), want)
  expect_identical(.bt_rows(.bt_plan(some, position = "replace")), want)
  # a later call keeps it
  p <- .bt_plan(position = "replace", border_top = FALSE) |> plan_empty(footnote = "f")
  r <- .bt_rows(p)
  expect_false(.bt_top(r[.bt_at(r)]))
  expect_error(plan_empty(plain, border_top = "yes"),
               "plan_empty(border_top = ) is TRUE, FALSE, or NULL", fixed = TRUE)
  expect_error(plan_empty(plain, border_top = NA), "is TRUE, FALSE, or NULL", fixed = TRUE)
})

test_that("FT-PL1208-4 [FR-PL1009]: (SR1267) the sentence alone is one cell across the table; beside other rows it stays in the label column", {
  ncell <- function(row) lengths(regmatches(row, gregexpr("\\cellx", row, fixed = TRUE)))
  # five arms and a header: the label column is narrow, the sentence spans
  arms <- paste("Arm", LETTERS[1:5])
  five <- data.frame(ARM = arms, variable = "DTHFL", variable_level = "Y", .label = "Y",
                     .kind = "categorical", stat_name = "n", stat = 0, stringsAsFactors = FALSE)
  p <- .bt_plan(five, position = "replace")
  r <- .bt_rows(p)
  i <- .bt_at(r)
  expect_identical(ncell(r[i]), 1L)
  right <- function(row) max(as.integer(regmatches(row, gregexpr("(?<=\\\\cellx)[0-9]+", row, perl = TRUE))[[1L]]))
  # (its right edge the table's: the rows' with the 0 rows kept)
  expect_identical(right(r[i]), right(.bt_rows(.bt_plan(five))[1L]))
  # no header, and a listing of no record: one cell too
  r <- .bt_rows(.bt_plan(five, position = "replace") |> plan_col_header(list()))
  expect_identical(ncell(r[.bt_at(r)]), 1L)
  none <- data.frame(USUBJID = character(), AETERM = character())
  r <- .bt_rows(table_plan(none) |> plan_listing(listing_col("USUBJID"), listing_col("AETERM")) |>
                  plan_empty("None."))
  expect_identical(ncell(r[.bt_at(r)]), 1L)
  # what reads the pages back: the text in the first column, as before
  pg <- plan_apply(p, "pages")
  pg <- if (inherits(pg, "rtftable")) pg else pg[[1L]]
  expect_identical(pg$data[[1L]][1L], "None.")
  # beside the 0 rows (position last): a cell a column, as before
  r <- .bt_rows(.bt_plan(five))
  expect_identical(ncell(r[.bt_at(r)]), 6L)
})

test_that("FT-PL1208-5 [FR-PL1009]: (SR1267, SR1269) a sentence alone below another row (a label row) still spans, with its rule", {
  p <- .bt_plan(position = "replace")
  invisible(plan_apply(p, "pages"))
  expect_true(plan_is_empty(p))
  # a page whose sentence is row 2, under a label row
  pg <- rtftable(data.frame(label = c("Deaths", "None."), A = c("", ""), B = c("", ""),
                            stringsAsFactors = FALSE))
  pg <- rtfreporter:::.plan_empty_rule(p, pg)
  expect_true(isTRUE(pg$cell_styles[[2L]]$span_row))
  expect_null(pg$cell_styles[[1L]]$span_row)
  f <- tempfile(fileext = ".rtf")
  on.exit(unlink(f), add = TRUE)
  generate_rtfreport(rtf_document() |>
                       rtf_section(page = 1, secinfo = list(header = NULL, footer = NULL)) |>
                       rtf_tables(list(pg)), f, overwrite = TRUE)
  r <- grep("^\\\\trowd", readLines(f, warn = FALSE), value = TRUE)
  i <- .bt_at(r)
  expect_identical(lengths(regmatches(r[i], gregexpr("\\cellx", r[i], fixed = TRUE))), 1L)
  expect_true(.bt_top(r[i]))
  # FALSE: the span, no rule
  p0 <- .bt_plan(position = "replace", border_top = FALSE)
  invisible(plan_apply(p0, "pages"))
  pg0 <- rtfreporter:::.plan_empty_rule(p0, rtftable(data.frame(
    label = c("Deaths", "None."), A = c("", ""), stringsAsFactors = FALSE)))
  expect_true(isTRUE(pg0$cell_styles[[2L]]$span_row))
  expect_null(pg0$cell_styles[[2L]]$span_border)
})

test_that("FT-PL1208-6 [FR-PL1010]: (SR1267, SR1269) the sentence alone has no column header; beside other rows, and on a table not empty, the header stays", {
  hdr <- function(rows) any(grepl("Placebo", rows, fixed = TRUE))
  # replace: the sentence alone, no header row, its titles kept
  r <- .bt_rows(.bt_plan(position = "replace"))
  expect_false(hdr(r))
  expect_identical(length(r), 1L)
  pg <- plan_apply(.bt_plan(position = "replace") |> plan_titles("Table 1"), "pages")
  pg <- if (inherits(pg, "rtftable")) pg else pg[[1L]]
  expect_identical(pg$col_header, list())
  # a listing of no record: no header either
  none <- data.frame(USUBJID = character(), AETERM = character())
  lr <- .bt_rows(table_plan(none) |> plan_listing(listing_col("USUBJID", label = "Subject"), listing_col("AETERM", label = "Term")) |>
                   plan_empty("None."))
  expect_false(any(grepl("Subject", lr, fixed = TRUE)))
  # (a narrow listing column does not wrap it: one row, one cell)
  lw <- .bt_rows(table_plan(none) |> plan_listing(listing_col("USUBJID", width = 5), listing_col("AETERM")) |>
                   plan_empty("None at all."))
  i <- which(grepl("None at all.", lw, fixed = TRUE))
  expect_length(i, 1L)
  expect_identical(lengths(regmatches(lw[i], gregexpr("\\cellx", lw[i], fixed = TRUE))), 1L)
  # position last (the 0 rows kept) and a table not empty: the header stays
  expect_true(hdr(.bt_rows(.bt_plan())))
  expect_true(hdr(.bt_rows(.bt_plan(.bt_ard(c(1, 0)), position = "replace"))))
})

test_that("FT-PL1208-7 [FR-PL1011]: (SR1276) the sentence alone is centred by default; align = sets it; beside other rows as before", {
  # the sentence's own cell: its alignment word before the text
  qc <- function(rows) grepl("\\qc\\li0\\ri0 None.", rows[.bt_at(rows)], fixed = TRUE)
  expect_true(qc(.bt_rows(.bt_plan(position = "replace"))))
  none <- data.frame(USUBJID = character(), AETERM = character())
  expect_true(qc(.bt_rows(table_plan(none) |> plan_listing(listing_col("USUBJID"), listing_col("AETERM")) |>
                            plan_empty("None."))))
  r <- .bt_rows(.bt_plan(position = "replace", align = "left"))
  expect_false(qc(r))
  expect_true(grepl("\\ql\\li0\\ri0 None.", r[.bt_at(r)], fixed = TRUE))
  # position last: the label column's own alignment
  expect_false(qc(.bt_rows(.bt_plan())))
  expect_error(plan_empty(.bt_plan(), align = "middle"), "plan_empty(align = )", fixed = TRUE)
})
