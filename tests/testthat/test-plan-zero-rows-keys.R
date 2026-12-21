# rtfreporter#1215: on data with no row, a missing plain cols / rows key is
# made empty so plan_empty() prints its sentence; with rows it stops as before

zr_ard <- function() {
  adsl <- data.frame(TRT01A = c("Drug A", "Placebo"), SEX = c("F", "M"))
  normalize_ard(cards::ard_tabulate(adsl, by = TRT01A, variables = SEX))
}

test_that("FT-PL1215-1 [FR-PL1016]: (#1215) a 0-row ARD without the cols key prints plan_empty()'s sentence; with rows the key stops; a key that is no plain name still stops", {
  ard <- zr_ard()
  ard0 <- ard[0, setdiff(names(ard), c("TRT01A", "group1", "group1_level"))]
  p <- table_plan(ard0, cols = "TRT01A", rows = c(group = "variable")) |>
    plan_cells(categorical = "{n}") |>
    plan_empty("No subject had a record.")
  tab <- plan_apply(p, "table")
  expect_true(any(unlist(tab, use.names = FALSE) == "No subject had a record.", na.rm = TRUE))
  ard1 <- ard[, setdiff(names(ard), c("TRT01A", "group1", "group1_level"))]
  expect_error(table_plan(ard1, cols = "TRT01A", rows = c(group = "variable")),
               "no column .TRT01A. in the data")
  expect_error(table_plan(ard0, cols = "{TRT01A}", rows = c(group = "variable")),
               "no column .\\{TRT01A\\}. in the data")
})
