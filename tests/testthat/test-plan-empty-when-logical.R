# plan_empty(when = TRUE / FALSE): the caller's own judgment of an empty
# table or listing (FR-PL1012).  Invented counts.

.wl_ard <- function(n = c(0, 0)) {
  data.frame(ARM = rep(c("Placebo", "Active"), each = 3L), variable = "DTHFL",
             variable_level = "Y", .label = "Y", .kind = "categorical",
             stat_name = rep(c("n", "N", "p"), 2L),
             stat = c(n[1L], 5, n[1L] / 5, n[2L], 6, n[2L] / 6),
             stringsAsFactors = FALSE)
}

.wl_plan <- function(d, ...) {
  table_plan(d, cols = "ARM", rows = list(group = "variable")) |>
    plan_cells(categorical = "{n}", notes = FALSE) |>
    plan_empty(...)
}

test_that("FT-PLWHEN-1 [FR-PL1012]: when = TRUE is empty whatever the counts; FALSE never, even with all counts 0", {
  # counts not 0, when = TRUE: the sentence alone, as with all_zero
  yes <- .wl_plan(.wl_ard(c(1, 2)), text = "None.", when = TRUE, position = "replace")
  tab <- plan_apply(yes, "table")
  expect_identical(nrow(tab), 1L)
  expect_true("None." %in% unlist(tab))
  expect_true(plan_is_empty(yes))
  # the same form as all_zero on a table of 0 counts
  az <- plan_apply(.wl_plan(.wl_ard(), text = "None.", when = "all_zero", position = "replace"), "table")
  expect_identical(tab, az)
  # all counts 0, when = FALSE: the table as without plan_empty()
  no <- .wl_plan(.wl_ard(), text = "None.", when = FALSE, position = "replace")
  plain <- table_plan(.wl_ard(), cols = "ARM", rows = list(group = "variable")) |>
    plan_cells(categorical = "{n}", notes = FALSE)
  expect_identical(plan_apply(no, "table"), plan_apply(plain, "table"))
  expect_false(plan_is_empty(no))
})

test_that("FT-PLWHEN-2 [FR-PL1012]: a listing takes when = TRUE / FALSE; NA or two values stop", {
  d <- data.frame(USUBJID = character(), AEDECOD = character(), stringsAsFactors = FALSE)
  lst <- function(x, when) {
    table_plan(x) |>
      plan_listing(listing_col("USUBJID"), listing_col("AEDECOD")) |>
      plan_empty("None.", when = when)
  }
  p <- lst(d, FALSE)
  out <- plan_apply(p)
  expect_false(any(grepl("None.", unlist(out), fixed = TRUE)))
  expect_false(plan_is_empty(p))
  rec <- data.frame(USUBJID = "S1", AEDECOD = "Headache", stringsAsFactors = FALSE)
  q <- lst(rec, TRUE)
  expect_true(any(grepl("None.", unlist(plan_apply(q)), fixed = TRUE)))
  expect_true(plan_is_empty(q))
  expect_error(.wl_plan(.wl_ard(), when = NA), "one TRUE or FALSE", fixed = TRUE)
  expect_error(.wl_plan(.wl_ard(), when = c(TRUE, FALSE)), "one TRUE or FALSE", fixed = TRUE)
})
