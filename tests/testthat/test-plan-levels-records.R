# A records plan's plan_levels(): a column for every level it names, an
# empty one where no record has it (#1204, FR-PL1015).

lr_recs <- function() {
  data.frame(
    USUBJID = c("01", "02", "01", "02"),
    VISIT = factor(c("Week 1", "Week 1", "Week 4", "Week 4"),
                   levels = c("Week 1", "Week 2", "Week 4")),
    AVAL = c(5.1, 6.2, 5.3, 6.4))
}
lr_plan <- function() {
  table_plan(lr_recs(), cols = "VISIT", rows = list(subject = ~ "{USUBJID}"), value = "AVAL") |>
    plan_cells(default = "{value}")
}
lr_msgs <- function(expr) {
  out <- character()
  withCallingHandlers(expr, message = function(m) {
    out <<- c(out, conditionMessage(m))
    invokeRestart("muffleMessage")
  })
  out
}

test_that("FT-PL1204-1 [FR-PL1015]: (#1204) a level no record has is an empty column in its place; without plan_levels() nothing changes", {
  t0 <- plan_apply(lr_plan(), "table")
  expect_identical(names(t0), c("subject", "Week 1", "Week 4"))
  t <- suppressMessages(plan_apply(plan_levels(lr_plan(), VISIT = c("Week 1", "Week 2", "Week 4")), "table"))
  expect_identical(names(t), c("subject", "Week 1", "Week 2", "Week 4"))
  expect_true(all(is.na(t[["Week 2"]])))
  expect_identical(t[["Week 4"]], t0[["Week 4"]])
})

test_that("FT-PL1204-2 [FR-PL1015]: (#1204) a misspelt level: one message names it, no warning", {
  p <- plan_levels(lr_plan(), VISIT = c("Week 1", "Week 3", "Week 4"))
  expect_no_warning(msgs <- lr_msgs(t <- plan_apply(p, "table")))
  expect_length(msgs, 1L)
  expect_match(msgs, 'VISIT: "Week 3" (an empty column)', fixed = TRUE)
  expect_identical(names(t), c("subject", "Week 1", "Week 3", "Week 4"))
})

test_that("FT-PL1204-3 [FR-PL1015]: (#1204) a page key's level with no record makes no page, the key hidden", {
  recs <- data.frame(USUBJID = rep(c("01", "02"), 2),
                     PARAMCD = rep(c("ALT", "AST"), each = 2),
                     VISIT = "Week 1", AVAL = 1:4)
  p <- table_plan(recs, cols = "VISIT", rows = c(page = "PARAMCD", subject = ~ "{USUBJID}"),
                  value = "AVAL") |>
    plan_cells(default = "{value}") |>
    plan_levels(PARAMCD = c("ALT", "ALP", "AST")) |>
    plan_paginate_group("page") |>
    plan_hide("page")
  msgs <- lr_msgs(pg <- plan_apply(p))
  expect_identical(names(pg), c("ALT", "AST"))
  expect_length(msgs, 1L)
  expect_match(msgs, 'PARAMCD: "ALP" (no row, no page)', fixed = TRUE)
})

test_that("FT-PL1204-4 [FR-PL1015]: (#1204) under plan_append() the column the records lack is in its place", {
  skip_if_not_installed("cards")
  lv <- c("TMAX", "CMAX", "LAMZ", "AUC")
  recs <- data.frame(USUBJID = rep(c("01", "02"), each = 3),
                     PARAMCD = factor(rep(c("TMAX", "CMAX", "AUC"), 2), levels = lv),
                     AVAL = c(1, 10, 100, 2, 20, 200))
  full <- rbind(recs, data.frame(USUBJID = c("01", "02"),
                                 PARAMCD = factor("LAMZ", levels = lv), AVAL = c(0.1, 0.2)))
  ard <- normalize_ard(cards::ard_summary(full, by = PARAMCD, variables = AVAL,
                                          statistic = ~ cards::continuous_summary_fns("mean")))
  summ <- table_plan(ard, cols = "PARAMCD", rows = c(block = ~ "Mean")) |>
    plan_cells(continuous = c(Mean = "{mean}"))
  lis <- table_plan(recs, cols = "PARAMCD", rows = list(subject = ~ "{USUBJID}"), value = "AVAL") |>
    plan_cells(default = "{value}") |>
    plan_levels(PARAMCD = lv)
  t <- suppressMessages(plan_apply(plan_append(lis, summ), "table"))
  expect_identical(names(t), c("label", "TMAX", "CMAX", "LAMZ", "AUC", ".part"))
})
