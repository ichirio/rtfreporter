.os_file <- function(dir, name, size, font = "Arial", ft = list(list(name = "Arial"))) {
  p <- file.path(dir, name)
  rtf_document(font_table = ft, style = rtf_style(font = font, font_size_half_points = size)) |>
    rtf_tables(as_rtftables(data.frame(a = c("Cough", "Headache"), b = 1:2))) |>
    rtf_titles("Title") |>
    generate_rtfreport(p, overwrite = TRUE)
  p
}

test_that("FT-AS7308 [FR-AS275]: a later file keeps its own text size in a book: 9 pt then 7 pt and 7 pt then 9 pt", {
  d <- tempfile("own"); dir.create(d); on.exit(unlink(d, recursive = TRUE), add = TRUE)
  f9 <- .os_file(d, "f9.rtf", 18L); f7 <- .os_file(d, "f7.rtf", 14L)
  b1 <- file.path(d, "b1.rtf"); b2 <- file.path(d, "b2.rtf")
  assemble_rtf(c(f9, f7), b1); assemble_rtf(c(f7, f9, f7), b2)
  x1 <- readLines(b1); x2 <- readLines(b2)
  expect_equal(x1[grepl("^\\\\fs[0-9]+", x1)], "\\fs14")
  expect_equal(x2[grepl("^\\\\fs[0-9]+", x2)], c("\\fs18", "\\fs14"))
  # the line comes inside the part, after its page set-up, before its first paragraph
  k <- which(x1 == "\\fs14")
  expect_match(x1[k - 1L], "^\\{\\\\footer|^\\{\\\\header|^\\\\sbkpage")
  expect_match(x1[k + 1L], "^\\\\pard")
  expect_equal(sum(grepl("\\widowctrl\\fs18", x1, fixed = TRUE)), 1L)
})

test_that("FT-AS7308-2 [FR-AS275]: a book of files of one size and one font has no size line and no change to its font table", {
  d <- tempfile("own"); dir.create(d); on.exit(unlink(d, recursive = TRUE), add = TRUE)
  f1 <- .os_file(d, "f1.rtf", 18L); f2 <- .os_file(d, "f2.rtf", 18L)
  b <- file.path(d, "b.rtf"); assemble_rtf(c(f1, f2), b)
  x <- readLines(b)
  expect_false(any(grepl("^\\\\fs[0-9]+", x)))
  expect_equal(x[2L], readLines(f1)[2L])
})

test_that("FT-AS7308-3 [FR-AS275]: a later file's fonts are the book's: its font numbers are written as the book's table, and its default font is set", {
  d <- tempfile("own"); dir.create(d); on.exit(unlink(d, recursive = TRUE), add = TRUE)
  fa <- .os_file(d, "fa.rtf", 18L)
  fb <- .os_file(d, "fb.rtf", 14L, ft = list(list(name = "Courier New")))
  expect_match(readLines(fb)[2L], "\\f0\\fnil\\fcharset0 Courier New;}{\\f1\\fnil\\fcharset0 Arial;}", fixed = TRUE)
  b <- file.path(d, "b.rtf"); assemble_rtf(c(fa, fb), b)
  x <- readLines(b)
  expect_equal(x[2L], "{\\fonttbl{\\f0\\fnil\\fcharset0 Arial;}{\\f1\\fnil\\fcharset0 Courier New;}}")
  part <- x[(which(x == "\\sect")[1L] + 1L):length(x)]
  # fb's text in Arial (its \f1) is now \f0; the part's default, Courier, is \f1
  expect_true(any(grepl("\\f0 Cough", part, fixed = TRUE)))
  expect_false(any(grepl("\\f1 Cough", part, fixed = TRUE)))
  expect_true("\\fs14\\f1" %in% part)
  # a third file like the first sets the book's font and size back
  assemble_rtf(c(fa, fb, fa), b, overwrite = TRUE)
  x <- readLines(b)
  expect_equal(x[grepl("^\\\\fs[0-9]+", x)], c("\\fs14\\f1", "\\fs18\\f0"))
})

test_that("FT-AS7308-4 [FR-AS275]: a cover and a table of contents in front do not change which size a part has", {
  d <- tempfile("own"); dir.create(d); on.exit(unlink(d, recursive = TRUE), add = TRUE)
  f9 <- .os_file(d, "f9.rtf", 18L); f7 <- .os_file(d, "f7.rtf", 14L)
  b <- file.path(d, "b.rtf")
  assemble_rtf(c(f9, f7), b, cover = list(title = "Book"), toc = "auto")
  x <- readLines(b)
  expect_equal(x[grepl("^\\\\fs[0-9]+", x)], "\\fs14")
  expect_equal(x[grepl("\\widowctrl", x, fixed = TRUE)], "\\paperw15840\\paperh12240\\landscape\\margl1080\\margr1080\\margt1080\\margb1080\\headery1080\\footery1080\\widowctrl\\fs18")
})
