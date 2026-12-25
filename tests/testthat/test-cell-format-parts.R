# fmt_parts() / cell_format = "parts" (#1220): the digits of a column that
# mixes cell forms line up.  Plain spaces (nbsp = " ") so the expected cells
# can be read.

.parts <- function(x, ...) fmt_parts(x, nbsp = " ", ...)

test_that("FT-FM5709 [FR-FM256]: within a form each number is decimal-aligned, the padding before the (", {
  expect_identical(.parts(c("1/75 (1.3)", "39/75 (52.0)", "120/131 (91.6)")),
                   c("  1/ 75  (1.3)", " 39/ 75 (52.0)", "120/131 (91.6)"))
  expect_identical(.parts(c("18.2 (15.2, 19.6)", "8.4 (6.1, 10.0)")),
                   c("18.2 (15.2, 19.6)", " 8.4  (6.1, 10.0)"))
  # decimals of one number position line up although the counts differ
  expect_identical(.parts(c("129.7 (16.19)", "6.30 (1.13)")),
                   c("129.7  (16.19)", "  6.30  (1.13)"))
  # spaces already in a cell are not kept
  expect_identical(.parts(c("\u00a02\u00a0(\u00a02.4)", "30 (36.6)")),
                   c(" 2  (2.4)", "30 (36.6)"))
})

test_that("FT-FM5710 [FR-FM257]: the first number of every form has its units digit in one column, one width", {
  expect_identical(.parts(c("2 (2.4)", "30 (36.6)", "0", "100 (100.0)")),
                   c("  2   (2.4)", " 30  (36.6)", "  0        ", "100 (100.0)"))
  expect_identical(.parts(c("75", "129.7 (16.19)", "-0.4 (10.99)", "95, 171")),
                   c(" 75          ", "129.7 (16.19)", " -0.4 (10.99)", " 95, 171     "))
  expect_identical(.parts(c("18.2 (15.2, 19.6)", "NE (21.3, NE)")),
                   c("18.2 (15.2, 19.6)", "NE   (21.3, NE)  "))
  expect_identical(.parts(c("6.30 (1.13)", "(4.08, 8.53)", "(-2.71, 1.75)")),
                   c("  6.30 (1.13)", " (4.08, 8.53)", "(-2.71, 1.75)"))
  expect_identical(.parts(c("0.0905", "<0.001", "0.034")),
                   c(" 0.0905", "<0.001 ", " 0.034 "))
  # the default pads with the non-breaking space, every space of the cell
  def <- fmt_parts(c("5", "12 (3.4)"))
  expect_identical(def, c("\u00a05\u00a0\u00a0\u00a0\u00a0\u00a0\u00a0", "12\u00a0(3.4)"))
})

test_that("FT-FM5711 [FR-FM258]: a number with fewer decimals is padded after it: <1%, >99%, 100", {
  expect_identical(.parts(c("12 (42.5%)", "3 (<1%)", "70 (>99%)")),
                   c("12  (42.5%)", " 3  (<1  %)", "70 (>99  %)"))
  expect_identical(.parts(c("30 (36.6)", "100 (100)")),
                   c(" 30  (36.6)", "100 (100  )"))
})

test_that("FT-FM5712 [FR-FM259]: cells that do not start with a number are returned unchanged", {
  x <- c("Mean (SD)", "", "  ", "n/a", "C1D1 3", "12 (3.4)", "3 (1.0)")
  out <- .parts(x)
  expect_identical(out[1:5], x[1:5])
  expect_identical(out[6:7], c("12 (3.4)", " 3 (1.0)"))
  expect_identical(.parts(c("Total", "n")), c("Total", "n"))
  expect_identical(fmt_parts(character(0)), character(0))
  expect_identical(.parts(c(NA, "5")), c("", "5"))
  expect_identical(.parts(c(5, 12)), c(" 5", "12"))
})

test_that("FT-FM5713 [FR-FM260]: the na token sits like a bare count, under the units digits", {
  expect_identical(.parts(c("12 (15.0)", NA, "3 (3.8)"), na = "-"),
                   c("12 (15.0)", " -       ", " 3  (3.8)"))
  expect_identical(.parts(c(NA, NaN), na = "-"), c("-", "-"))
  expect_error(fmt_parts("1", na = NA), "`na` must be a single string", fixed = TRUE)
  expect_error(fmt_parts("1", nbsp = 1), "`nbsp` must be a single string", fixed = TRUE)
})

test_that("FT-FM5714 [FR-FM261]: \"parts\" names fmt_parts() as a cell format; without it the cells are as before", {
  expect_identical(rtfreporter:::.builtin_cell_format("parts"), fmt_parts)
  expect_identical(rtfreporter:::.builtin_cell_format("fmt_parts"), fmt_parts)
  df <- data.frame(stat = c("n", "Mean (SD)", "Median"),
                   A = c("75", "129.7 (16.19)", "128.0"),
                   stringsAsFactors = FALSE)
  fl <- rtfreporter:::.resolve_cell_format("parts", ncol(df))
  got <- rtfreporter:::.apply_cell_format(df, fl)
  expect_identical(got$stat, df$stat)
  expect_identical(got$A, fmt_parts(df$A))
  t1 <- as_rtftables(df, cell_format = "parts")
  t0 <- as_rtftables(df)
  b1 <- t1[[1L]]$data$A; b0 <- t0[[1L]]$data$A
  expect_identical(b1, fmt_parts(df$A))
  expect_identical(b0, df$A)
  # the same through a plan
  pg <- plan_apply(table_plan(df) |> plan_columns(cell_format = "parts"))
  expect_identical(pg[[1L]]$data$A, fmt_parts(df$A))
})

test_that("FT-FM5715 [FR-FM262]: an NE that a closing bracket follows at once takes no padding; the numbers' rows line up", {
  expect_identical(.parts(c("18.2 (15.2, 19.6)", "NE (NE, NE)", "8.4 (6.1, 10.0)")),
                   c("18.2 (15.2, 19.6)", "NE   (NE  , NE)  ", " 8.4  (6.1, 10.0)"))
  expect_identical(.parts(c("18.2 (15.2, 19.6)", "18.2 (NE, 19.6)", "8.4 (6.1, 10.0)")),
                   c("18.2 (15.2, 19.6)", "18.2 (NE  , 19.6)", " 8.4  (6.1, 10.0)"))
  # such an NE is no part of the slot's width: the numbers' rows stand as without it
  a <- c("1.0 (2.0, 3.0)", "25.0 (14.5, 9.0)")
  expect_identical(.parts(c(a, "5.0 (4.0, NE)"))[1:2], .parts(a))
  # a whole number before the bracket is still padded; NR and - are no number
  expect_identical(.parts(c("30 (36.6)", "100 (100)")), c(" 30  (36.6)", "100 (100  )"))
  expect_identical(.parts(c("18.2 (15.2, 19.6)", "NR", "-")), c("18.2 (15.2, 19.6)", "NR", "-"))
})
