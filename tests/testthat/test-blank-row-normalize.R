# rtftable(blank_row_normalize=): render-time blank-row handling (#136).
#   "detect"   -- an all-NA/"" data row -> single full-width blank row
#   "collapse" -- a run of >= 2 consecutive blank rows -> one
# Default c("detect", "collapse").

# Count single-column blank rows emitted by .blank_row_rtf() (\trgaph0\trleft0).
.count_blank_rows <- function(txt) {
  m <- gregexpr("\\\\trgaph0\\\\trleft0", txt)[[1L]]
  if (length(m) == 1L && m[[1L]] == -1L) 0L else length(m)
}

.render1 <- function(df, ...) {
  doc <- rtf_document() |>
    rtf_section(page = 1, secinfo = list(header = NULL, footer = NULL)) |>
    rtf_tables(rtftable(df, ...))
  .render_to_string(doc)
}

.empty_mix <- function() {
  data.frame(
    A = c("x", "", "y", "", "", "z"),
    B = c("1", "", "2", "", "", "3"),
    stringsAsFactors = FALSE)
}


# ── argument resolution / validation ─────────────────────────────────────────

test_that("blank_row_normalize is stored resolved; none/NULL disable; bad token errors", {
  df <- data.frame(A = "x", stringsAsFactors = FALSE)
  expect_equal(rtftable(df)$blank_row_normalize, c("detect", "collapse"))
  expect_equal(rtftable(df, blank_row_normalize = "none")$blank_row_normalize,
               character(0))
  expect_equal(rtftable(df, blank_row_normalize = NULL)$blank_row_normalize,
               character(0))
  expect_equal(rtftable(df, blank_row_normalize = character(0))$blank_row_normalize,
               character(0))
  expect_equal(rtftable(df, blank_row_normalize = "detect")$blank_row_normalize,
               "detect")
  expect_error(rtftable(df, blank_row_normalize = "bogus"),
               "subset of")
})


# ── "detect": all-empty data row -> single full-width blank row ───────────────

test_that("detect turns all-empty data rows into single-column blank rows", {
  df <- .empty_mix()
  # detect only (no collapse): rows 2, 4, 5 each become a blank row -> 3.
  expect_equal(.count_blank_rows(.render1(df, blank_row_normalize = "detect")), 3L)
  # none: all-empty rows stay as data rows -> 0 blank rows emitted.
  expect_equal(.count_blank_rows(.render1(df, blank_row_normalize = "none")), 0L)
})

test_that("an all-empty data row is rendered with a single cell, not one per column", {
  df <- data.frame(A = c("x", ""), B = c("1", ""), stringsAsFactors = FALSE)
  txt <- .render1(df, blank_row_normalize = "detect")
  # The blank row template has exactly one \cellx, the data row has two.
  expect_match(txt, "\\\\trgaph0\\\\trleft0")            # blank row present
})


# ── "collapse": consecutive blank rows reduced to one ────────────────────────

test_that("collapse reduces a run of detected blanks to a single blank row", {
  df <- .empty_mix()
  # detect + collapse (default): row 2 (1) + the 4-5 run collapsed (1) = 2.
  expect_equal(.count_blank_rows(.render1(df)), 2L)
  expect_equal(
    .count_blank_rows(.render1(df, blank_row_normalize = c("detect", "collapse"))),
    2L)
})

test_that("collapse also merges an explicit separator next to a detected blank", {
  # Row 2 is all-empty (detected). A separator after row 2 would sit adjacent to
  # it; collapse must merge them into one blank row.
  df <- data.frame(A = c("x", "", "y"), B = c("1", "", "2"),
                   stringsAsFactors = FALSE)
  txt <- .render1(df, blank_rows = 2L)                  # separator after row 2
  # detected blank (row 2) + separator after row 2 -> collapsed to 1.
  expect_equal(.count_blank_rows(txt), 1L)
})

test_that("collapse alone (no detect) does not invent blanks", {
  expect_equal(.count_blank_rows(.render1(.empty_mix(),
                                          blank_row_normalize = "collapse")), 0L)
})


# ── detect respects indentation: NBSP / non-empty cells are not 'empty' ──────

test_that("an NBSP-indented or partly-filled row is NOT treated as blank", {
  nbsp <- intToUtf8(160L)
  df <- data.frame(
    A = c("Group", paste0(nbsp, nbsp, "Sub"), "x"),   # indented, not empty
    B = c("", "", "1"),
    stringsAsFactors = FALSE)
  # No row is fully empty -> detect finds nothing.
  expect_equal(.count_blank_rows(.render1(df, blank_row_normalize = "detect")), 0L)
})


# ── pagination: normalization is per page (after the split) ───────────────────

test_that("blank_row_normalize flows from as_rtftables() through to each page", {
  df <- data.frame(
    grp = c("A", "A", "B", "B"),
    val = c("1", "", "2", ""),                          # a trailing empty per group
    stringsAsFactors = FALSE)
  pages <- as_rtftables(df, split = "rows", split_rows = 3L)
  # Each page's rtftable carries the default normalization.
  for (p in pages) expect_equal(p$blank_row_normalize, c("detect", "collapse"))
})


# ── the blank row's paragraph (#1219) ─────────────────────────────────────────

# a blank row is one body line high in a reader that takes an empty cell's
# paragraph at its own default: its cell carries what a data cell's does, the
# alignment, the indents and the table's font and size
.blank_rows_of <- function(txt) {
  rows <- strsplit(txt, "\\row", fixed = TRUE)[[1L]]
  rows[grepl("\\trgaph0\\trleft0", rows, fixed = TRUE)]
}

test_that("FT-BN1219: a blank row's cell has the paragraph settings and the body font size of a data cell", {
  df <- data.frame(A = c("x", "y"), B = c("1", "2"), stringsAsFactors = FALSE)
  # the document's size: written all the same, a data cell leaves it out
  blank <- .blank_rows_of(.render1(df, blank_rows = 1L))
  expect_length(blank, 1L)
  expect_match(blank, "cellx[0-9]+\\\\ql\\\\li0\\\\ri0\\\\fs18 \\\\cell$")
  # the table's own size
  blank <- .blank_rows_of(.render1(df, blank_rows = 1L, font_size_half_points = 16L))
  expect_match(blank, "\\ql\\li0\\ri0\\fs16 \\cell", fixed = TRUE)
  # with its own font: the font and size commands of the data cells
  txt <- .render1(df, blank_rows = 1L, font = "Courier New", font_size_half_points = 16L)
  fcmd <- sub("^.*\\\\ql\\\\li0\\\\ri0([^ ]*) x\\\\cell.*$", "\\1", txt)
  expect_match(fcmd, "\\fs16", fixed = TRUE)
  expect_match(.blank_rows_of(txt), paste0("\\ql\\li0\\ri0", fcmd, " \\cell"), fixed = TRUE)
  # a ruled blank row (inside_v lines: one cell a column) has it in every cell
  ruled <- .blank_rows_of(.render1(df, blank_rows = 1L,
    border = rtf_border(inside_v = rtf_border_line(), inside_h = rtf_border_line())))
  expect_equal(lengths(regmatches(ruled, gregexpr("\\ql\\li0\\ri0\\fs18 \\cell", ruled, fixed = TRUE))), 2L)
})
