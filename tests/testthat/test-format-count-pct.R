# fmt_count_pct() / .realign_count_pct() — uniform "n (xx.x)" widths.

NBSP <- intToUtf8(160L)
unbsp <- function(x) gsub(NBSP, " ", x, fixed = TRUE)

# ──────── fmt_count_pct: numeric inputs ───────────────────────────────

test_that("fmt_count_pct() produces 10-char-wide strings (NBSP padded)", {
  # Fractions (default)
  out <- fmt_count_pct(c(5L, 14L, 30L), c(0.053, 0.500, 1.000))
  expect_identical(nchar(out), c(10L, 10L, 10L))
})

test_that("fmt_count_pct() respects pct_unit = 'percent'", {
  out <- fmt_count_pct(c(5L, 14L, 30L), c(5, 50, 100),
                           pct_unit = "percent")
  expect_identical(nchar(out), c(10L, 10L, 10L))
  expect_match(out[3L], "100")             # 100% rendered without decimals
})

test_that("100% branch right-aligns the closing paren (width 10, ends with ')')", {
  # Use plain spaces so we can eyeball the result; the alignment is
  # independent of nbsp.
  out <- fmt_count_pct(c(5L, 14L, 30L), c(5, 50, 100),
                           pct_unit = "percent",
                           nbsp     = " ")
  expect_identical(out, c("  5  (5.0)", " 14 (50.0)", " 30  (100)"))
  # Every paren-bearing row ends with ')':
  expect_true(all(endsWith(out, ")")))
  # The ')' sits at column 10 on every row:
  expect_identical(regexpr("\\)", out, perl = TRUE), c(10L, 10L, 10L),
                   ignore_attr = TRUE)
})

test_that("fmt_count_pct() handles count = 0 (count-only branch)", {
  out_0 <- fmt_count_pct(0L, 0.0)
  expect_identical(nchar(out_0), 10L)
  # No parenthesis on the zero branch
  expect_false(grepl("\\(", out_0))
})

test_that("fmt_count_pct() prints the na token for a missing count (#350)", {
  # Was " NA       ", a side effect of sprintf("%3d", NA_integer_) rather than
  # anything anyone asked for.  The default is now an empty cell.
  expect_identical(fmt_count_pct(NA_integer_, NA_real_), "")
  expect_identical(fmt_count_pct(NaN, NaN), "")
  out <- unbsp(fmt_count_pct(NA_integer_, NA_real_, na = "-"))
  expect_identical(out, "  -       ")      # right edge on the ones digit
  expect_identical(nchar(out), 10L)
  expect_identical(nchar(unbsp(fmt_count_pct(NA_integer_, NA_real_,
                                                na = "-", pct_sign = TRUE))),
                   11L)
})

test_that("fmt_count_pct() keeps a real count whose percent is missing", {
  # A missing percent is not missing data -- the count still prints on its own.
  expect_identical(unbsp(fmt_count_pct(5L, NA_real_, na = "-")), "  5       ")
  expect_identical(unbsp(fmt_count_pct(5L, Inf,      na = "-")), "  5       ")
})

test_that("fmt_count_pct() shows Inf rather than hiding it as missing", {
  # An infinite count means a division by zero upstream; "-" would hide it.
  expect_identical(unbsp(fmt_count_pct(Inf, 0.5, na = "-")), "Inf       ")
})

test_that("fmt_count_pct() picks the < 10 vs >= 10 branch correctly", {
  small <- fmt_count_pct(1L, 5,    pct_unit = "percent")
  big   <- fmt_count_pct(7L, 33.3, pct_unit = "percent")
  expect_match(small, "\\(5\\.0\\)")        # one-digit pct -> X.Y
  expect_match(big,   "\\(33\\.3\\)")        # two-digit pct -> XX.Y
})

test_that("fmt_count_pct() supports plain spaces via nbsp = ' '", {
  out <- fmt_count_pct(7L, 0.333, nbsp = " ")
  expect_match(out, "  7 \\(33\\.3\\)")     # padding is regular spaces
})

test_that("fmt_count_pct() recycles length-1 against the other vector", {
  out <- fmt_count_pct(c(1L, 2L, 3L), 0.5)        # pct recycled
  expect_length(out, 3L)
  out <- fmt_count_pct(2L, c(0.10, 0.50, 0.95))   # count recycled
  expect_length(out, 3L)
})

test_that("fmt_count_pct() rejects mismatched non-recyclable lengths", {
  expect_error(fmt_count_pct(1:3, c(0.1, 0.2)), "same length")
})

# ──────── .realign_count_pct: string inputs ────────────────────────────────

test_that(".realign_count_pct() reformats matching cells; passes through others", {
  inp <- c("5 (33.3)", "12 (100.0)", "0 (0.0)", "not a count", "1 (5.0)")
  out <- rtfreporter:::.realign_count_pct(inp)
  # Lengths uniform for matching cells
  matching_idx <- c(1L, 2L, 3L, 5L)
  expect_identical(nchar(out[matching_idx]),
                   rep(10L, length(matching_idx)))
  # Non-matching cell passes through
  expect_identical(out[4L], "not a count")
})

test_that(".realign_count_pct() handles empty / NULL / non-character input gracefully", {
  expect_identical(rtfreporter:::.realign_count_pct(character(0)), character(0))
  expect_null(rtfreporter:::.realign_count_pct(NULL))
  # Numeric input is coerced
  expect_identical(rtfreporter:::.realign_count_pct(c(1L, 2L)), c("1", "2"))
})

# ──────── as_rtftables(align_count_pct = TRUE) integration ────────────────────

test_that("as_rtftables(align_count_pct = TRUE) realigns columns 2..N", {
  df <- data.frame(
    label = c("Sex", "  Female", "  Male"),
    a     = c("",        "16 (53.3)",  "14 (46.7)"),
    b     = c("",        "1 (5.0)",    "12 (100.0)"),
    stringsAsFactors = FALSE
  )
  pages <- as_rtftables(df, align_count_pct = TRUE)
  out_a <- pages[[1L]]$data$a
  # Count-percent cells are aligned: within a column every non-empty cell has
  # the same (content-adaptive) width, the count right-justified.
  non_empty <- nzchar(out_a)
  expect_equal(length(unique(nchar(out_a[non_empty]))), 1L)
  expect_true(grepl(")$", out_a[2L]))
})

test_that("as_rtftables(align_count_pct = FALSE) leaves columns untouched (default)", {
  df <- data.frame(
    label = c("Sex", "  F"),
    a     = c("",    "5 (33.3)"),
    stringsAsFactors = FALSE
  )
  pages <- as_rtftables(df)               # default = FALSE
  expect_identical(pages[[1L]]$data$a[2L], "5 (33.3)")
})

test_that("align_count_pct leaves an integer-only column untouched (#80)", {
  # A plain count column with no "n (xx.x)" cells must NOT be padded:
  # values like "3" must stay flush-left with no leading spaces inserted.
  df <- data.frame(
    label = c("Group", "  A", "  B"),
    n     = c("",      "3",   "12"),
    stringsAsFactors = FALSE
  )
  out <- as_rtftables(df, align_count_pct = TRUE)[[1L]]$data
  expect_identical(out$n, c("", "3", "12"))
})

test_that("align_count_pct reformats only 'integer (real)' cells (#148)", {
  # align_count_pct only reformats "integer (real)" count-percent cells (the
  # real part may end in "%").  A bare integer (a plain N) and a continuous
  # statistic like "75.2 (8.6)" (whose "count" is not a bare integer) must pass
  # through UNCHANGED, even when the column also contains count-percent cells.
  df <- data.frame(
    label = c("N", "  Mean (SD)", "Sex", "  Female", "  Male"),
    a     = c("86", "75.2 (8.6)", "", "16 (53.3%)", "8 (46.7%)"),
    stringsAsFactors = FALSE
  )
  out <- lapply(as_rtftables(df, align_count_pct = TRUE)[[1L]]$data, unbsp)
  expect_identical(out$a[1L], "86")           # bare N untouched
  expect_identical(out$a[2L], "75.2 (8.6)")   # continuous stat untouched
  expect_identical(out$a[3L], "")             # empty untouched
  # The count-percent cells ARE reformatted to a common width, count
  # right-justified (the 3-wide count field, so "8" -> "  8 (...)").
  expect_equal(nchar(out$a[4L]), nchar(out$a[5L]))
  expect_match(out$a[5L], "^\\s+8 ")
  expect_true(endsWith(out$a[4L], ")"))
})

test_that(".realign_count_pct() aligns percent-sign cells, keeping the %", {
  out <- rtfreporter:::.realign_count_pct(c("8 (28.6%)", "10 (35.7%)", "3 (100%)", "5 (5.0%)"),
                           nbsp = " ")
  # All re-padded to the same display width, '%' preserved, ')' last char.
  expect_true(all(nchar(out) == nchar(out[1L])))
  expect_true(all(endsWith(out, "%)")))
  expect_true(any(grepl("8 (28.6%)", out, fixed = TRUE)))
})

test_that("fmt_count_pct(pct_sign = TRUE) adds % and stays width-aligned", {
  a <- fmt_count_pct(c(5L, 14L, 30L), c(5, 50, 100),
                        pct_unit = "percent", nbsp = " ", pct_sign = TRUE)
  expect_true(all(nchar(a) == nchar(a[1L])))
  expect_true(all(endsWith(a, "%)")))
  # pct_sign = FALSE is unchanged (no %).
  b <- fmt_count_pct(14L, 50, pct_unit = "percent", nbsp = " ")
  expect_false(grepl("%", b))
})


# ──────── .realign_count_pct / as_rtftables: na = (#350) ──────────────────

test_that(".realign_count_pct() leaves NA alone by default", {
  out <- rtfreporter:::.realign_count_pct(c("5 (33.3)", NA))
  expect_identical(unbsp(out[1L]), "  5 (33.3)")
  expect_identical(out[2L], NA_character_)
})

test_that(".realign_count_pct() aligns the na token in the count field", {
  out <- unbsp(rtfreporter:::.realign_count_pct(c("5 (33.3)", NA, "12 (100.0)"), na = "-"))
  expect_identical(out[2L], "  -       ")
  expect_true(all(nchar(out) == 10L))
})

test_that(".realign_count_pct() follows the column's percent sign", {
  out <- unbsp(rtfreporter:::.realign_count_pct(c("5 (33.3%)", NA), na = "-"))
  expect_true(all(nchar(out) == 11L))    # the "%" widens every branch
})

test_that(".realign_count_pct() does not pad the token in a column with no counts", {
  # Nothing to line it up WITH, so the fixed 10-wide layout is not imposed.
  expect_identical(rtfreporter:::.realign_count_pct(c("text", NA), na = "-"), c("text", "-"))
})

test_that(".realign_count_pct() leaves non-missing text unchanged", {
  out <- rtfreporter:::.realign_count_pct(c("5 (33.3)", "NE", "NA (NA)"), na = "-")
  expect_identical(out[2:3], c("NE", "NA (NA)"))
})

test_that("as_rtftables(na =) substitutes with align_count_pct off", {
  df <- data.frame(P = c("a", "b"), A = c("5 (33.3)", NA),
                   stringsAsFactors = FALSE)
  body <- as_rtftables(df, na = "-")[[1L]]$data
  expect_identical(body$A, c("5 (33.3)", "-"))   # substituted, not padded
})

test_that("as_rtftables(na =) and align_count_pct compose", {
  df <- data.frame(P = c("a", "b"), A = c("5 (33.3)", NA),
                   stringsAsFactors = FALSE)
  body <- as_rtftables(df, align_count_pct = TRUE, na = "-")[[1L]]$data
  expect_identical(unbsp(body$A), c("  5 (33.3)", "  -       "))
})

test_that("as_rtftables(na =) reaches the row-label column too", {
  df <- data.frame(P = c("a", NA), A = c("5 (33.3)", "1 (2.0)"),
                   stringsAsFactors = FALSE)
  body <- as_rtftables(df, align_count_pct = TRUE, na = "-")[[1L]]$data
  expect_identical(body$P, c("a", "-"))          # column 1 is never padded
})

test_that("as_rtftables(na =) treats NaN as missing and leaves Inf visible", {
  df <- data.frame(P = c("a", "b", "c"), V = c(1, NaN, Inf),
                   stringsAsFactors = FALSE)
  body <- as_rtftables(df, na = "-")[[1L]]$data
  expect_identical(body$V, c("1", "-", "Inf"))
})

test_that("as_rtftables(na =) does not disturb collapse_repeats blanks", {
  # collapse_repeats writes NA per page AFTER the split to blank out repeated
  # values; those must stay blank, not become the token.
  df <- data.frame(G = c("A", "A", "B"), V = c("1", "2", "3"),
                   stringsAsFactors = FALSE)
  body <- as_rtftables(df, collapse_repeats = "G", na = "-")[[1L]]$data
  expect_identical(body$G, c("A", NA, "B"))
})

test_that("as_rtftables(na =) forwards to a cell_format that declares it", {
  df <- data.frame(P = c("a", "b"), A = c("1 (1.2%)", NA),
                   stringsAsFactors = FALSE)
  body <- as_rtftables(df, cell_format = fmt_count_paren, na = "-")[[1L]]$data
  expect_identical(unbsp(body$A), c("1 (1.2%)", "-       "))
})

test_that("as_rtftables(na =) validates its argument", {
  df <- data.frame(P = "a", A = "1", stringsAsFactors = FALSE)
  expect_error(as_rtftables(df, na = NA), "single string")
  expect_error(as_rtftables(df, na = c("-", "x")), "single string")
})

test_that("fmt_count_pct() refuses a fractional count (#765)", {
  expect_error(fmt_count_pct(5.7, 0.5), "whole numbers")
  expect_no_error(fmt_count_pct(c(5, NA), c(0.5, NA)))
})

test_that("FT-FM110 [FR-FM200]: the count_pct alignment keeps the percent's own decimals", {
  nb <- "\u00a0"
  df <- data.frame(l = c("a", "b", "c", "d"),
                   v = c("14 (16%)", "8 (9.3%)", "40 (48.8%)", "1 (6.25%)"),
                   stringsAsFactors = FALSE)
  got <- as_rtftables(df, align_count_pct = TRUE)[[1L]]$data$v
  # a source with one decimal: fmt_count_pct()'s text, as before
  expect_identical(got[3L], fmt_count_pct(40, 48.8, pct_unit = "percent", pct_sign = TRUE))
  expect_identical(got[2L], fmt_count_pct(8, 9.3, pct_unit = "percent", pct_sign = TRUE))
  # "16%" stays 16, not 16.0, padded to the same width
  want <- sub("(16.0%", paste0("(", nb, nb, "16%"),
              fmt_count_pct(14, 16, pct_unit = "percent", pct_sign = TRUE), fixed = TRUE)
  expect_identical(got[1L], want)
  expect_false(grepl("16.0", got[1L], fixed = TRUE))
  expect_identical(nchar(got[1L]), nchar(got[3L]))
  # two decimals are kept too
  expect_match(got[4L], "(6.25%)", fixed = TRUE)
})

# ──────── a whole number alone among count/percent cells (#1263) ───────────

test_that("FT-FM1263-1 [FR-FM262]: a whole number alone stands under the counts, padded to the widest cell; with a percent sign too", {
  f <- function(x, ...) unbsp(rtfreporter:::.realign_count_pct(x, ...))
  expect_identical(f(c("12 (15.4)", "0", "78", "78 (100.0)", "5 (6.4)")),
                   c(" 12 (15.4)", "  0       ", " 78       ", " 78  (100)", "  5  (6.4)"))
  expect_identical(f(c("12 (15.4%)", "0", "78", "78 (100%)")),
                   c(" 12 (15.4%)", "  0        ", " 78        ", " 78  (100%)"))
  # the same text as a zero written with its percent
  expect_identical(f(c("12 (15.4%)", "0")), f(c("12 (15.4%)", "0 (0.0%)")))
})

test_that("FT-FM1263-2 [FR-FM262]: counts of four digits widen the count field of the whole column", {
  f <- function(x, ...) unbsp(rtfreporter:::.realign_count_pct(x, ...))
  ones <- function(x) as.integer(regexpr("[0-9]( |$)", x))
  out <- f(c("1234 (56.7)", "12 (0.6)", "0", "2176", "-"), na = "-")
  expect_identical(out, c("1234 (56.7)", "  12  (0.6)", "   0       ", "2176       ", "   -       "))
  expect_identical(ones(out[1:4]), rep(4L, 4L))
  # the whole number alone is the only one of four digits
  expect_identical(f(c("12 (0.6)", "2176")), c("  12  (0.6)", "2176       "))
})

test_that("FT-FM1263-3 [FR-FM262]: other text, missing values, decimals and a column without count/percent cells are left as they are", {
  f <- function(x, ...) unbsp(rtfreporter:::.realign_count_pct(x, ...))
  x <- c("12 (15.4)", "-", "NE", NA, "", "3.5", "75.2 (8.63)", "18, 87", "<1")
  expect_identical(f(x)[-1L], x[-1L])
  expect_identical(f(c("0", "0", "78")), c("0", "0", "78"))
  expect_identical(f(c("78", "75.2 (8.63)", "74.0", "18, 87")), c("78", "75.2 (8.63)", "74.0", "18, 87"))
})

test_that("FT-FM1263-4 [FR-FM262]: a demographics column keeps its mean (SD) and range, its n and counts line up, on every page", {
  df <- data.frame(label = c("n", "Mean (SD)", "Median", "Range", "Female", "Male", "Other"),
                   a = c("78", "75.2 (8.63)", "76.0", "52, 89", "40 (51.3%)", "38 (48.7%)", "0"), stringsAsFactors = FALSE)
  p <- as_rtftables(df, align_count_pct = TRUE, split = "rows", split_rows = 6L)
  expect_length(p, 2L)
  expect_identical(unbsp(p[[1L]]$data$a), c(" 78        ", "75.2 (8.63)", "76.0", "52, 89", " 40 (51.3%)"))
  # page 2 has one count/percent cell, padded as on page 1
  expect_identical(unbsp(p[[2L]]$data$a), c(" 38 (48.7%)", "  0        "))
})
