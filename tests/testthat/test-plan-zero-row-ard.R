# An ARD of an empty subset has no row: with plan_empty() the table is its
# column headers and the sentence (#1175, #1179); comparison columns with no
# comparison record, a plan in a list, and the classed condition (#1181).

.zr_ard <- function() {
  data.frame(group1 = "ARM", group1_level = I(list("Placebo")),
             variable = "AEDECOD", variable_level = I(list("Headache")),
             context = "hierarchical", stat_name = "n", stat_label = "n",
             stat = I(list(1)), stringsAsFactors = FALSE)
}

.zr_rtf <- function(pages) {
  f <- tempfile(fileext = ".rtf")
  on.exit(unlink(f), add = TRUE)
  doc <- rtf_document() |>
    rtf_section(page = 1, secinfo = list(
      header = rtf_header(c(l = "Study X")), footer = rtf_footer(c(r = "Page footer")))) |>
    rtf_tables(pages)
  generate_rtfreport(doc, f, overwrite = TRUE)
  paste(readLines(f, warn = FALSE), collapse = "\n")
}

test_that("FT-PL1175-1 [FR-PL1017]: (#1175, #1179) a 0-row ARD with plan_empty() is its headers and the sentence, titles and footnotes kept; without plan_empty() it stops", {
  long <- normalize_ard(.zr_ard()[0L, ], keys = "ARM")
  expect_identical(nrow(long), 0L)
  expect_identical(names(long), names(normalize_ard(.zr_ard(), keys = "ARM")))
  p <- table_plan(long, cols = "ARM") |>
    plan_cells(categorical = "{n}") |>
    plan_levels(ARM = c("Placebo", "Active")) |>
    plan_total() |>
    plan_compare(risk_diff = "{estimate}") |>
    plan_empty("No subject had an event.") |>
    plan_titles("Table 1 Adverse events") |>
    plan_footnotes("Fictional data.")
  tbl <- plan_apply(p, "table")
  expect_identical(names(tbl), c("label", "Placebo", "Active", "Total", "risk_diff"))
  expect_identical(tbl$label, "No subject had an event.")
  pg <- plan_apply(p |> plan_col_header(header = rtf_col_header(
    list(col_cell(c(2L, 4L), "Arm"), col_cell(5L, "Diff")))))
  expect_length(pg, 1L)
  txt <- .zr_rtf(pg)
  for (s in c("No subject had an event.", "Table 1 Adverse events",
              "Fictional data.", "Study X", "Page footer")) {
    expect_true(grepl(s, txt, fixed = TRUE), info = s)
  }
  # no plan_levels(): the label column alone
  q <- table_plan(long, cols = "ARM") |> plan_cells(categorical = "{n}") |>
    plan_empty("None.")
  expect_identical(names(plan_apply(q, "table")), "label")
  # without plan_empty() it stops, as before
  expect_error(table_plan(long, cols = "ARM") |> plan_cells(categorical = "{n}") |>
                 plan_apply("table"), "The long frame has no rows")
})

.zr_cmp <- function() {
  data.frame(TRT = c("A", "B", NA), variable = "ALT", stat_name = c("n", "n", "p.value"),
             stat = c(20, 18, 0.01), context = c("summary", "summary", "stats_t_test"),
             CMP = c(NA, NA, "A vs B"), .kind = "continuous", stringsAsFactors = FALSE)
}

.zr_cmp_plan <- function(d, ...) {
  table_plan(d, cols = "TRT", rows = c(param = "variable"), label = c(row = "stat_name")) |>
    plan_cells(c(n = "{n:.0f}"), notes = FALSE) |>
    plan_levels(TRT = c("A", "B"), CMP = "A vs B") |>
    plan_compare(p = "{p.value:.3f}", ...)
}

test_that("FT-PL1181-1 [FR-PL1018]: (#1181) rows but no comparison record: plan_compare()'s columns are there, empty, where records put them", {
  d <- .zr_cmp()
  nocmp <- d[1:2, ]
  for (pos in c("last", "first")) {
    full <- suppressMessages(plan_apply(.zr_cmp_plan(d, position = pos), "table"))
    none <- suppressMessages(plan_apply(.zr_cmp_plan(nocmp, position = pos), "table"))
    expect_identical(names(none), names(full), info = pos)
    expect_true(all(is.na(none$p)), info = pos)
  }
  # by = : named from plan_levels(), and that level is no absent value then
  msg <- character()
  by_tbl <- withCallingHandlers(
    plan_apply(.zr_cmp_plan(nocmp, by = "CMP"), "table"),
    message = function(m) { msg <<- c(msg, conditionMessage(m)); invokeRestart("muffleMessage") })
  expect_identical(names(by_tbl), c("param", "row", "A", "B", "A vs B"))
  expect_false(any(grepl("CMP", msg, fixed = TRUE)))
  # a header naming the column resolves
  pg <- suppressMessages(plan_apply(.zr_cmp_plan(nocmp) |> plan_col_header(
    header = rtf_col_header(list(col_cell(3L, "A"), col_cell(4L, "B"), col_cell(5L, "P"))))))
  expect_identical(names(pg[[1L]]$data), c("param", "row", "A", "B", "p"))
  # widen_ard() itself, and a name the table has still stops
  w <- widen_ard(nocmp, cols = "TRT", rows = c(param = "variable"), label = c(row = "stat_name"),
                 cells = c(n = "{n:.0f}"), notes = FALSE,
                 compare = list(cols = list(p = "{p.value:.3f}")))
  expect_identical(names(w), c("param", "row", "A", "B", "p"))
  expect_error(widen_ard(nocmp, cols = "TRT", rows = c(param = "variable"),
                         label = c(row = "stat_name"), cells = c(n = "{n:.0f}"),
                         notes = FALSE, compare = list(cols = list(row = "{p.value:.3f}"))),
               "already")
})

test_that("FT-PL1181-2 [FR-PL1019]: (#1181) plan_apply() keeps the class of an ARD with every row filtered out, with the declaring layers", {
  ae <- data.frame(ARM = c("Placebo", "Active"), .label = "Headache",
                   .kind = "categorical", stat_name = "n", stat = c(1, 2))
  p <- table_plan(ae, cols = "ARM") |> plan_cells(categorical = "{n}") |>
    plan_filter(n >= 5)
  cnd <- tryCatch(plan_apply(p, "table"), error = identity)
  expect_identical(class(cnd), c("rtfreporter_all_rows_filtered", "simpleError",
                                 "error", "condition"))
  expect_match(conditionMessage(cnd), "declared by:", fixed = TRUE)
  # any other error stays a plain one
  clash <- table_plan(.zr_cmp(), cols = "TRT", rows = c(param = "variable"),
                      label = c(row = "stat_name")) |>
    plan_cells(c(n = "{n:.0f}"), notes = FALSE) |>
    plan_compare(row = "{p.value:.3f}")
  cnd2 <- tryCatch(plan_apply(clash, "table"), error = identity)
  expect_identical(class(cnd2), c("simpleError", "error", "condition"))
})

test_that("FT-TB1181-1 [FR-TB641]: (#1181) as_rtftables() on a list hands on only the arguments the caller wrote", {
  p <- table_plan(.zr_cmp(), cols = "TRT", rows = c(param = "variable"),
                  label = c(row = "stat_name")) |>
    plan_cells(c(n = "{n:.0f}"), notes = FALSE)
  expect_identical(as_rtftables(list(p)), as_rtftables(p))
  expect_error(as_rtftables(list(p), max_rows = 2),
               "a table_plan takes no other argument; got `max_rows`.", fixed = TRUE)
  # an element reads its own defaults as the single table does
  d <- data.frame(a = paste0("r", 1:6), b = 1:6)
  expect_identical(unname(as_rtftables(list(d, d), max_rows = 4)),
                   unname(c(as_rtftables(d, max_rows = 4), as_rtftables(d, max_rows = 4))))
  sp <- as_rtftables(list(d), split = "rows", split_rows = 2, max_rows = 4)
  expect_identical(unname(sp), unname(as_rtftables(d, split = "rows", split_rows = 2,
                                                   max_rows = 4)))
})
