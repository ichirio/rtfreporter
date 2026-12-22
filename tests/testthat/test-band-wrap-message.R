# A page band line that wraps, on a page too tall for it (#1207)

# The message of one render, or "" when there is none.
.bw_render <- function(footer, n, max_rows, orientation = "portrait",
                       header = NULL, font = NULL, fs = NULL, paper = "letter") {
  df  <- data.frame(Subject = sprintf("XYZ-001-%03d", seq_len(n)))
  old <- options(rtfreporter.font_size_half_points = fs %||% 18L)
  on.exit(options(old), add = TRUE)
  doc <- rtf_document(
    font_table = if (!is.null(font)) list(list(name = font)),
    page = rtf_page(paper_size = paper, orientation = orientation)) |>
    rtf_section(header = header, footer = rtf_footer(list(c(l = footer)))) |>
    rtf_tables(as_rtftables(df, max_rows = max_rows, split = "group_force"),
               titles = "Listing 16.2.7")
  f <- tempfile(fileext = ".rtf")
  on.exit(unlink(f), add = TRUE)
  msg <- ""
  withCallingHandlers(
    generate_rtfreport(doc, f),
    message = function(m) {
      msg <<- paste0(msg, conditionMessage(m))
      invokeRestart("muffleMessage")
    })
  msg
}

# By how much the message says to lower max_rows: the largest figure in it, or NA.
.bw_by <- function(msg) {
  m <- regmatches(msg, gregexpr("by [0-9]+", msg))[[1L]]
  if (length(m)) max(as.integer(sub("by ", "", m))) else NA_integer_
}

# A path of `k` "deliverables/" below a fixed start: 27 + 13 k + 10 characters.
.bw_path <- function(k) {
  paste0("/home/user/studies/XYZ-001/", strrep("deliverables/", k), "L-16-2-7.R")
}

# For each max_rows in `rows`: the figure the message gives, NA where none.
# One table of exactly one full page (a last page of fewer rows may be too tall
# on its own, which is as it should be, and would make the run uneven).
.bw_scan <- function(rows, ...) {
  vapply(rows, function(r) .bw_by(.bw_render(..., n = r, max_rows = r)), 1L)
}

# The messages on a scan are one run of max_rows values (a page too tall only
# because the band wraps), the figure counts up by one inside it (so it is the
# least that silences it), and lowering max_rows by it gives a value with no
# message.
.bw_expect_exact <- function(rows, by, info) {
  has <- !is.na(by)
  expect_true(any(has), info = info)
  inside <- which(has)
  expect_identical(inside, seq(min(inside), max(inside)), info = info)
  expect_identical(by[inside], seq_along(inside), info = info)
  lowered <- rows[inside] - by[inside]
  expect_false(any(lowered %in% rows[has]), info = info)
}

test_that("FT-DC6807 [FR-DC391]: a band line that wraps is said when it makes a page too tall; the figure is the least that silences it; a page that fits, or is too tall without the wrap, says nothing", {
  # Portrait Letter, 9 pt Courier New: the body is 15840 - 1080 - (1080 + the
  # footer's height) twips.  A row is 230, the title line 204 (9 pt, 1.133),
  # so M rows and the header row need 204 + 230 (M + 1).  A footer of 6 lines
  # is 6 * 204 = 1224: the room is 12456, which M = 52 fits (12394) and
  # M = 53 does not (12624).  With a one-line footer the room is 13450: M = 56
  # fits, M = 57 does not.  Heights are rounded so that a doubtful page gets
  # the message: one too many does less harm than one too few.
  six <- .bw_path(39L)
  rows <- 44:62
  by <- .bw_scan(rows, six)
  expect_match(.bw_render(six, 130L, 54L), "footer's line 1 may take 6 lines", fixed = TRUE)
  expect_identical(rows[!is.na(by)], 53:56)
  expect_identical(by[!is.na(by)], 1:4)
  .bw_expect_exact(rows, by, "portrait, 6-line footer")
  # a footer of 3 lines (612 twips, room 13068): M = 54 fits (13084 - 230),
  # M = 55 is 16 twips too tall, 56 more, and 57 is too tall without the wrap
  three <- .bw_path(12L)
  expect_identical(.bw_render(three, 130L, 54L), "")
  expect_identical(.bw_by(.bw_render(three, 130L, 55L)), 1L)
  expect_identical(.bw_by(.bw_render(three, 130L, 56L)), 2L)
  expect_identical(.bw_render(three, 130L, 57L), "")
  # a footer that fits says nothing, whatever the rows
  expect_no_message(.bw_render("Program: L-16-2-7.R", 130L, 56L))
  # a table with no full page says nothing
  expect_identical(.bw_render(six, 40L, 56L), "")
})

test_that("FT-DC6807 [FR-DC391]: the same holds on other pages, fonts and sizes, with a header band, and both bands", {
  cases <- list(
    list(info = "landscape, 3-line footer", footer = .bw_path(20L),
         orientation = "landscape", rows = 30:48),
    list(info = "A4 portrait, 8 pt Arial", footer = .bw_path(30L), paper = "A4",
         font = "Arial", fs = 16L, rows = 50:90),
    list(info = "Times New Roman 11 pt", footer = .bw_path(24L), font = "Times New Roman",
         fs = 22L, rows = 30:62),
    list(info = "a header line that wraps", footer = "Program: L-16-2-7.R",
         header = rtf_header(list(c(l = .bw_path(30L)))), rows = 44:70),
    list(info = "header and footer wrap", footer = .bw_path(20L),
         header = rtf_header(list(c(l = .bw_path(20L)))), rows = 40:66))
  for (cs in cases) {
    args <- c(list(footer = cs$footer, rows = cs$rows), cs[c("orientation", "header", "font", "fs", "paper")])
    args <- args[!vapply(args, is.null, NA)]
    by <- do.call(.bw_scan, args[c("rows", setdiff(names(args), "rows"))])
    .bw_expect_exact(cs$rows, by, cs$info)
  }
  # a header line that wraps is named as the header's: 5 lines, so the room is
  # 15840 - (1080 + 5 * 204) - 1310 = 12430, and 54 rows need 12624
  expect_match(.bw_render("x", 130L, 54L, header = rtf_header(list(c(l = .bw_path(30L))))),
               "the page header's line 1 may take", fixed = TRUE)
})

test_that("FT-DC6807 [FR-DC391]: landscape 9 pt with a footer of two lines says nothing at the usual max_rows (#1207)", {
  # 12240 - 1080 - (1080 + 408) = 9672 twips of room: 40 rows and the header need 9634
  two <- .bw_path(8L)
  expect_match(.bw_render(two, 130L, 40L, orientation = "landscape"), "", fixed = TRUE)
  for (r in c(25L, 30L, 36L, 40L)) {
    expect_identical(.bw_render(two, 130L, r, orientation = "landscape"), "", info = r)
  }
})
