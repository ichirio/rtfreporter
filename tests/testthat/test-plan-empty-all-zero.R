# plan_empty(when = "all_zero"): a summary table (no overall row) is empty
# when every count is 0 in every column -- the n of its categorical rows,
# the N of its continuous ones.  Invented counts.

.az_ard <- function(age_n = c(0, 0), dth_n = c(0, 0), dth_den = c(5, 6),
                    age = TRUE, dth = TRUE) {
  arms <- c("Placebo", "Active")
  out <- NULL
  if (age) {
    out <- rbind(out, data.frame(
      ARM = rep(arms, each = 2L), variable = "AGE", variable_level = NA_character_,
      .label = "Age", .kind = "continuous", stat_name = rep(c("N", "mean"), 2L),
      stat = c(age_n[1L], if (age_n[1L]) 50 else NaN, age_n[2L], if (age_n[2L]) 52 else NaN),
      stringsAsFactors = FALSE))
  }
  if (dth) {
    out <- rbind(out, data.frame(
      ARM = rep(arms, each = 3L), variable = "DTHFL", variable_level = "Y",
      .label = "Y", .kind = "categorical", stat_name = rep(c("n", "N", "p"), 2L),
      stat = c(dth_n[1L], dth_den[1L], dth_n[1L] / dth_den[1L],
               dth_n[2L], dth_den[2L], dth_n[2L] / dth_den[2L]),
      stringsAsFactors = FALSE))
  }
  out
}

.az_tab <- function(d, ...) {
  table_plan(d, cols = "ARM", rows = list(group = "variable")) |>
    plan_cells(continuous = c(n = "{N}", Mean = "{mean}"), categorical = "{n}",
               notes = FALSE) |>
    plan_empty(...) |>
    plan_apply("table")
}

test_that("FT-PL1206-1 [FR-PL1007]: when = \"all_zero\": every n and N 0 is empty, the sentence alone with replace; one count not", {
  zero <- .az_tab(.az_ard(), text = "None.", when = "all_zero", position = "replace")
  expect_identical(nrow(zero), 1L)
  expect_true("None." %in% unlist(zero))
  # the categorical N (the denominator) is no count: 5 and 6 above
  # continuous only, categorical only
  expect_identical(nrow(.az_tab(.az_ard(dth = FALSE), text = "None.", when = "all_zero",
                                position = "replace")), 1L)
  expect_identical(nrow(.az_tab(.az_ard(age = FALSE), text = "None.", when = "all_zero",
                                position = "replace")), 1L)
  # one non-zero n, or one non-zero N: the ordinary table
  base <- .az_tab(.az_ard(dth_n = c(1, 0)))
  expect_identical(.az_tab(.az_ard(dth_n = c(1, 0)), when = "all_zero", position = "replace"), base)
  expect_identical(nrow(.az_tab(.az_ard(age_n = c(0, 1)), when = "all_zero")),
                   nrow(.az_tab(.az_ard(age_n = c(0, 1)))))
  # position last: the 0 rows, then the sentence
  last <- .az_tab(.az_ard(), text = "None.", when = "all_zero")
  expect_identical(nrow(last), nrow(.az_tab(.az_ard())) + 1L)
  # "auto" (no overall row, rows left) is not this: the table as it was
  plain <- table_plan(.az_ard(), cols = "ARM", rows = list(group = "variable")) |>
    plan_cells(continuous = c(n = "{N}", Mean = "{mean}"), categorical = "{n}",
               notes = FALSE) |>
    plan_apply("table")
  expect_identical(.az_tab(.az_ard(), position = "replace"), plain)
})

test_that("FT-PL1206-2 [FR-PL1007]: when = \"all_zero\": no count statistic is not empty; plan_is_empty() agrees", {
  # continuous rows with no N: nothing to judge by, so not empty
  d <- .az_ard(dth = FALSE)
  d <- d[d$stat_name != "N", ]
  t <- table_plan(d, cols = "ARM", rows = list(group = "variable")) |>
    plan_cells(continuous = c(Mean = "{mean}"), notes = FALSE)
  expect_identical(plan_apply(t |> plan_empty(when = "all_zero"), "table"), plan_apply(t, "table"))
  p <- table_plan(.az_ard(), cols = "ARM", rows = list(group = "variable")) |>
    plan_cells(continuous = c(n = "{N}"), categorical = "{n}", notes = FALSE) |>
    plan_empty(when = "all_zero")
  invisible(plan_apply(p, "table"))
  expect_true(plan_is_empty(p))
  q <- table_plan(.az_ard(dth_n = c(0, 2)), cols = "ARM", rows = list(group = "variable")) |>
    plan_cells(continuous = c(n = "{N}"), categorical = "{n}", notes = FALSE) |>
    plan_empty(when = "all_zero")
  invisible(plan_apply(q, "table"))
  expect_false(plan_is_empty(q))
})

test_that("FT-PL1243 [FR-PL1007]: plan_empty()'s sentence goes in the label column, also when plan_labels(variable = ) names a column of the table", {
  d <- .az_ard()
  p <- table_plan(d, cols = "ARM", rows = "variable") |>
    plan_cells(continuous = c(n = "{N}", Mean = "{mean}"), categorical = "{n}", notes = FALSE) |>
    plan_labels(variable = c(AGE = "Age", DTHFL = "Death")) |>
    plan_empty(text = "None.", when = "all_zero")
  r <- plan_apply(p, "table")
  expect_identical(r$label[nrow(r)], "None.")
  expect_false("None." %in% r$variable)
})
