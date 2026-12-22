# A row label indented by fixed spaces hangs (a wrapped line starts under the text)

.hl_cells <- function(d, font = "Courier New", ..., col_spec = NULL) {
  col_spec <- col_spec %||% list(list(col = "Term"), list(col = "N", align = "center"))
  doc <- rtf_document(page = rtf_page(), style = rtf_style(font = font)) |>
    rtf_tables(rtftable(d, col_spec = col_spec, ...))
  f <- tempfile(fileext = ".rtf")
  on.exit(unlink(f))
  generate_rtfreport(doc, f)
  x <- readLines(f, warn = FALSE)
  # the first cell of each body row
  sub("^.*?(\\\\q[lcr]\\\\li[^\\\\]*(?:\\\\fi-?[0-9]+)?\\\\ri0[^ ]* .*?)\\\\cell.*$", "\\1",
      grep("\\\\u160\\?|Alanine|SOC", x, value = TRUE), perl = TRUE)
}

nb <- " "

test_that("FT-DC6810 [FR-DC394]: a left-aligned label that starts with blanks hangs by their width; the first line stays", {
  d <- data.frame(Term = c("SOC", paste0(strrep(nb, 4L), "Alanine aminotransferase increased")),
                  N = c("1", "2"))
  # Courier New 9 pt: a blank is 108 twips, four are 432
  x <- .hl_cells(d)
  expect_match(x[1L], "^\\\\ql\\\\li0\\\\ri0 SOC", perl = TRUE)
  expect_match(x[2L], "^\\\\ql\\\\li432\\\\fi-432\\\\ri0 (\\\\u160\\?){4}Alanine", perl = TRUE)
  # a proportional font: the width of its own space (Arial 0.278 em, Times 0.25 em)
  ar <- .hl_cells(d, "Arial")
  expect_match(ar[2L], "\\\\li200\\\\fi-200", perl = TRUE)
  ti <- .hl_cells(d, "Times New Roman")
  expect_match(ti[2L], "\\\\li180\\\\fi-180", perl = TRUE)
  # a font size of the table counts
  big <- .hl_cells(d, font_size_half_points = 24L)
  expect_match(big[2L], "\\\\li576\\\\fi-576", perl = TRUE)
})

test_that("FT-DC6810-2 [FR-DC394]: a label's own line break gets the indent once; the user's blanks after it are not added again", {
  d <- data.frame(Term = c(paste0(strrep(nb, 4L), "First\nsecond"),
                           paste0(strrep(nb, 4L), "First\n", strrep(nb, 4L), "second"),
                           paste0(strrep(nb, 2L), "First\n", strrep(nb, 4L), "second")),
                  N = c("1", "2", "3"))
  x <- .hl_cells(d)
  expect_match(x[1L], "First\\\\line second$", perl = TRUE)
  expect_match(x[2L], "First\\\\line second$", perl = TRUE)
  # a second line indented more than the first keeps its extra blanks
  expect_match(x[3L], "\\\\li216\\\\fi-216.*First\\\\line (\\\\u160\\?){2}second$", perl = TRUE)
})

test_that("FT-DC6810-3 [FR-DC394]: centred, right-aligned and decimal cells, headers and a cell without blanks are as before; an indent_twips adds", {
  d <- data.frame(Term = paste0(strrep(nb, 4L), "Alanine"), N = paste0(strrep(nb, 2L), "5"))
  x <- .hl_cells(d, col_spec = list(list(col = "Term", align = "center"),
                                    list(col = "N", align = "right")))
  expect_false(any(grepl("\\\\fi-", x)))
  y <- .hl_cells(d, col_spec = list(list(col = "Term", indent_twips = 100L), list(col = "N")))
  expect_match(y[1L], "^\\\\ql\\\\li532\\\\fi-432\\\\ri0 ", perl = TRUE)
  # a cell with no blanks in front
  z <- .hl_cells(data.frame(Term = "Alanine", N = "1"))
  expect_false(any(grepl("\\\\fi-", z)))
})

test_that("FT-DC6810-4 [FR-DC394]: \\fi stays set for later paragraphs, so the first cell after a hanging one says \\fi0, and the cells before and after that do not", {
  d <- data.frame(Term = c("SOC", paste0(strrep(nb, 4L), "Alanine"), "SOC 2"), N = c("1", "2", "3"))
  doc <- rtf_document(page = rtf_page()) |>
    rtf_tables(rtftable(d, col_spec = list(list(col = "Term"), list(col = "N", align = "center"))))
  f <- tempfile(fileext = ".rtf")
  on.exit(unlink(f))
  generate_rtfreport(doc, f)
  x <- readLines(f, warn = FALSE)
  rows <- grep("\\\\ql\\\\li", x, value = TRUE)
  rows <- rows[grepl("SOC|Alanine", rows)]
  expect_length(rows, 3L)
  expect_false(grepl("fi", rows[1L]))                       # before the hanging cell
  expect_match(rows[2L], "\\\\fi-432.*\\\\qc\\\\li0\\\\fi0\\\\ri0 ", perl = TRUE)
  # only the first cell after the hanging one: \fi0 holds from there on
  expect_false(grepl("fi", rows[3L]))
})
