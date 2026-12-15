# A table of a 0-row ARD (plan_empty()) has the columns the same plan gives
# the ARD with one row (#1179).

.pe_ard <- function() {
  d <- data.frame(TRT = c("A", "B", NA), variable = "ALT", stat_name = c("n", "n", "p.value"),
                  stat = c(20, 18, 0.01), context = c("summary", "summary", "stats_t_test"),
                  CMP = c(NA, NA, "A vs B"), .kind = "continuous",
                  stringsAsFactors = FALSE)
  d
}

.pe_plan <- function(d, ...) {
  table_plan(d, cols = "TRT", rows = c(param = "variable"), label = c(row = "stat_name")) |>
    plan_cells(c(n = "{n:.0f}"), notes = FALSE) |>
    plan_levels(TRT = c("A", "B"), CMP = "A vs B") |>
    plan_compare(p = "{p.value:.3f}", ...) |>
    plan_empty("None.")
}

.pe_names <- function(p) names(suppressMessages(plan_apply(p, "table")))

test_that("plan_compare(by = ) on a 0-row ARD names its columns as real tables do", {
  d <- .pe_ard()
  full <- .pe_names(.pe_plan(d, by = "CMP"))
  none <- .pe_names(.pe_plan(d[0L, ], by = "CMP"))
  expect_true("A vs B" %in% full)
  expect_identical(none[none %in% full], full[full %in% none])
  expect_true("A vs B" %in% none)
  expect_false("p" %in% none)
  # and it is no arm column
  p <- .pe_plan(d[0L, ], by = "CMP")
  expect_identical(.plan_compare_cols(p, data.frame(`A vs B` = 1, check.names = FALSE)),
                   "A vs B")
  # no level of `by` to name them: no column is made up
  q <- table_plan(d[0L, ], cols = "TRT", rows = c(param = "variable"),
                  label = c(row = "stat_name")) |>
    plan_cells(c(n = "{n:.0f}"), notes = FALSE) |>
    plan_levels(TRT = c("A", "B")) |>
    plan_compare(p = "{p.value:.3f}", by = "CMP") |>
    plan_empty("None.")
  expect_false("p" %in% .pe_names(q))
})

test_that("plan_compare(position = \"first\") on a 0-row ARD goes after the keys and label", {
  d <- .pe_ard()
  full <- .pe_names(.pe_plan(d, position = "first"))
  none <- .pe_names(.pe_plan(d[0L, ], position = "first"))
  expect_identical(which(none == "p"), which(full == "p"))
})

test_that("plan_compare() on a 0-row ARD stops on a name the table has, as with rows", {
  d <- .pe_ard()
  p <- function(x) table_plan(x, cols = "TRT", rows = c(param = "variable"),
                              label = c(row = "stat_name")) |>
    plan_cells(c(n = "{n:.0f}"), notes = FALSE) |>
    plan_levels(TRT = c("A", "B")) |>
    plan_compare(row = "{p.value:.3f}") |>
    plan_empty("None.")
  expect_error(suppressMessages(plan_apply(p(d), "table")), "already")
  expect_error(suppressMessages(plan_apply(p(d[0L, ]), "table")), "already")
})

test_that("plan_total() on a 0-row ARD with two column keys has the columns of the same plan on records", {
  d <- data.frame(TRT = rep(c("A", "B"), each = 3), V = rep(c("x", "y", NA), 2),
                  variable = "AE", stat_name = "n", stat = 1:6,
                  context = "summary", .kind = "categorical",
                  stringsAsFactors = FALSE)
  p <- function(x) table_plan(x, cols = c("TRT", "V"), rows = c(param = "variable"),
                              label = c(row = "stat_name")) |>
    plan_cells(c(n = "{n:.0f}"), notes = FALSE) |>
    plan_levels(TRT = c("A", "B"), V = c("x", "y")) |>
    plan_total(position = "last") |>
    plan_empty("None.")
  full <- .pe_names(p(d))
  none <- .pe_names(p(d[0L, ]))
  expect_true("A____Total" %in% full)
  expect_identical(none, full)
})

test_that("plan_compare(position = \"first\") with rows named in part is placed as with records", {
  d <- .pe_ard()
  d$AVISIT <- "V1"
  p <- function(x) table_plan(x, cols = "TRT", rows = c(param = "variable", "AVISIT"),
                              label = c(row = "stat_name")) |>
    plan_cells(c(n = "{n:.0f}"), notes = FALSE) |>
    plan_levels(TRT = c("A", "B"), CMP = "A vs B") |>
    plan_compare(p = "{p.value:.3f}", position = "first") |>
    plan_empty("None.")
  full <- .pe_names(p(d))
  none <- .pe_names(p(d[0L, ]))
  expect_identical(which(none == "p"), which(full == "p"))
})
