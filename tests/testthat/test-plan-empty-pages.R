# plan_empty() on a table of no record with the page verbs: the row keys
# stay columns, a part of plan_append() with no row adds none, and the
# sentence alone has no page heading (#1227).

.ep_ard <- function() {
  data.frame(TRT = c("A", "B"), PARAMCD = "ALT", variable = "ANRIND", .label = "LOW",
             .kind = "categorical", stat_name = "n", stat = c(1, 2), context = "tabulate",
             stringsAsFactors = FALSE)
}

.ep_group <- function(d, ...) {
  table_plan(d, cols = "TRT", rows = c(param = "PARAMCD")) |>
    plan_cells(categorical = "{n}") |>
    plan_empty("None.", position = "replace") |>
    plan_paginate_group(col = "param", keep = FALSE, heading = "Parameter: {value}",
                        heading_at = "title", ...)
}

test_that("FT-PL1227-1 [FR-PL1021]: (#1227) a 0-row ARD keeps its row keys, so plan_paginate_group() pages it", {
  d0 <- .ep_ard()[0L, ]
  expect_identical(names(plan_apply(.ep_group(d0), "table")), c("param", "label"))
  pg <- plan_apply(.ep_group(d0))
  expect_length(pg, 1L)
  expect_identical(pg[[1L]]$data$label, "None.")
  # with levels, as with every row filtered out
  lv <- plan_apply(.ep_group(d0) |> plan_levels(TRT = c("A", "B")), "table")
  fl <- plan_apply(.ep_group(.ep_ard()) |> plan_filter(n >= 5), "table")
  expect_identical(names(lv), names(fl))
  # no rows key: the label alone, as before
  q <- table_plan(d0, cols = "TRT") |> plan_cells(categorical = "{n}") |> plan_empty("None.")
  expect_identical(names(plan_apply(q, "table")), "label")
})

test_that("FT-PL1227-2 [FR-PL1023]: (#1227) the sentence alone has no page heading; a table with rows keeps it", {
  d0 <- .ep_ard()[0L, ]
  expect_identical(names(plan_apply(.ep_group(d0))), "")
  expect_identical(names(plan_apply(.ep_group(.ep_ard()) |> plan_filter(n >= 5))), "")
  expect_identical(names(plan_apply(.ep_group(.ep_ard()))), "Parameter: ALT")
  # plan_paginate_rows(page_by = , heading = ) too
  r <- table_plan(d0, cols = "TRT", rows = c(param = "PARAMCD")) |>
    plan_cells(categorical = "{n}") |>
    plan_empty("None.", position = "replace") |>
    plan_paginate_rows(page_by = "param", heading = "{param}", heading_at = "title")
  expect_identical(names(plan_apply(r)), "")
  # the sentence beside other rows (position = "last"): the heading stays
  s <- table_plan(.ep_ard(), cols = "TRT", rows = c(param = "PARAMCD")) |>
    plan_cells(categorical = "{n}") |>
    plan_empty("None.", when = TRUE) |>
    plan_paginate_group(col = "param", keep = FALSE, heading = "Parameter: {value}")
  expect_identical(names(plan_apply(s)), "Parameter: ALT")
})

.ep_records <- function() {
  data.frame(SUBJ = c("S1", "S1", "S2", "S2"), TIME = c("1h", "2h", "1h", "2h"),
             TRT = "A", VAL = c("1.0", "2.0", "1.5", "2.5"), stringsAsFactors = FALSE)
}

.ep_summary <- function() {
  data.frame(TRT = "A", TIME = c("1h", "2h"), variable = "VAL", .label = "n",
             .kind = "continuous", stat_name = "N", stat = c(2, 2), context = "summary",
             stringsAsFactors = FALSE)
}

.ep_append <- function(rec, smry, ...) {
  table_plan(rec, cols = "TIME", rows = c(subject = "SUBJ"), value = "VAL") |>
    plan_append(table_plan(smry, cols = "TIME", rows = c(block = "variable")) |>
                  plan_cells(continuous = "{N}"), name = "summary") |>
    plan_paginate_rows(page_by = "TRT", heading = "{TRT}", heading_at = "title") |>
    plan_titles("Table 2") |>
    plan_footnotes("Fictional data.") |>
    plan_empty("None.", position = "replace", ...)
}

test_that("FT-PL1227-3 [FR-PL1022]: (#1227) with plan_empty(), a part of no row adds none; the sentence stands alone on the whole", {
  rec0 <- .ep_records()[0L, ]
  smry0 <- .ep_summary()[0L, ]
  pg <- plan_apply(.ep_append(rec0, smry0))
  expect_length(pg, 1L)
  expect_identical(names(pg), "")
  expect_true("None." %in% unlist(pg[[1L]]$data, use.names = FALSE))
  expect_identical(pg[[1L]]$col_header, list())
  # without plan_empty() a part of no row still stops on its page keys
  p <- table_plan(.ep_records(), cols = "TIME", rows = c(subject = "SUBJ"), value = "VAL") |>
    plan_append(table_plan(smry0, cols = "TIME", rows = c(block = "variable")) |>
                  plan_cells(continuous = "{N}"), name = "summary") |>
    plan_paginate_rows(page_by = "TRT")
  expect_error(plan_apply(p), "The long frame has no rows")
  # with records the table is as without plan_empty()
  full <- plan_apply(.ep_append(.ep_records(), .ep_summary()), "table")
  expect_true(all(c("S1", "S2") %in% unlist(full, use.names = FALSE)))
  expect_false("None." %in% unlist(full, use.names = FALSE))
})

test_that("FT-PL1233-1 [FR-PL1024]: (#1233) an empty first part with a later part that has rows gives the later part's pages, with no sentence; when every part is empty it is the sentence alone", {
  rec <- .ep_records()
  rec$PARAMCD <- "ALT"
  smry <- .ep_summary()
  smry$PARAMCD <- "ALT"
  mk <- function(r, s) {
    table_plan(r, cols = "TIME", rows = c(subject = "SUBJ"), value = "VAL") |>
      plan_append(table_plan(s, cols = "TIME", rows = c(block = "variable")) |>
                    plan_cells(continuous = "{N}"), name = "summary") |>
      plan_paginate_rows(page_by = "PARAMCD") |>
      plan_empty("None.", position = "replace")
  }
  p <- mk(rec[0L, ], smry)
  tbl <- plan_apply(p, "table")
  expect_false("None." %in% unlist(tbl, use.names = FALSE))
  expect_identical(unique(tbl$.part), "summary")
  pg <- plan_apply(p)
  expect_length(pg, 1L)
  expect_identical(names(pg), "ALT")
  expect_false("None." %in% unlist(pg[[1L]]$data, use.names = FALSE))
  expect_true(all(c("1h", "2h") %in% names(pg[[1L]]$data)))
  expect_false(plan_is_empty(p))
  # with records the table is as before; with none anywhere, the sentence alone
  full <- plan_apply(mk(rec, smry), "table")
  expect_true(all(c("S1", "S2") %in% unlist(full, use.names = FALSE)))
  none <- plan_apply(mk(rec[0L, ], smry[0L, ]))
  expect_length(none, 1L)
  expect_true("None." %in% unlist(none[[1L]]$data, use.names = FALSE))
})
