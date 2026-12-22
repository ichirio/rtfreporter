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
  # Portrait Letter, 9 pt Courier New.  Measured in LibreOffice (the PM, 12-22):
  # a row is 230 twips, a footer line 204, and a page holds 53 rows with a
  # 3-line footer and 51 with a 6-line one.  The model: the body's room is
  # 15840 - 1080 - (1080 + the footer group), the footer group being its lines,
  # the 15 of its top rule and an empty paragraph after its table (204); the
  # page needs the title line (204), the header row's two rules (15 + 15) and
  # 230 (M + 1).  3 lines: room 12849, M = 53 needs 12654 and M = 54 12884.
  # 6 lines: room 12237, M = 51 needs 12194 and M = 52 12424.  With a one-line
  # footer the room is 13231: M = 55 fits, M = 56 does not.  Heights are
  # rounded so that a doubtful page gets the message: one too many does less
  # harm than one too few.
  six <- .bw_path(39L)
  rows <- 44:62
  by <- .bw_scan(rows, six)
  expect_match(.bw_render(six, 130L, 54L), "footer's line 1 may take 6 lines", fixed = TRUE)
  expect_identical(rows[!is.na(by)], 52:55)
  expect_identical(by[!is.na(by)], 1:4)
  .bw_expect_exact(rows, by, "portrait, 6-line footer")
  # the PM's counts in LibreOffice: 51 rows fit and 52 spill (6 lines)
  expect_identical(.bw_render(six, 130L, 51L), "")
  expect_identical(.bw_by(.bw_render(six, 130L, 52L)), 1L)
  # a footer of 3 lines: 53 fit, 54 spill
  three <- .bw_path(12L)
  expect_identical(.bw_render(three, 130L, 53L), "")
  expect_identical(.bw_by(.bw_render(three, 130L, 54L)), 1L)
  expect_identical(.bw_by(.bw_render(three, 130L, 55L)), 2L)
  expect_identical(.bw_render(three, 130L, 56L), "")
  # The nine files the PM counted in LibreOffice, 12-22 (Word not checked):
  # rows a page spills onto an extra page = max_rows - the 53 (3 lines) or 51
  # (6 lines) that fit; 0 means no message.  The last case spilled 5 rows, but
  # 56 rows are too tall even with a one-line footer (#1107, not the band's
  # doing), so the message stays silent.
  measured <- data.frame(
    footer = c(rep(12L, 3L), rep(39L, 4L)),
    max_rows = c(53L, 54L, 55L, 51L, 52L, 53L, 56L),
    spill = c(0L, 1L, 2L, 0L, 1L, 2L, 0L))
  for (i in seq_len(nrow(measured))) {
    msg <- .bw_render(.bw_path(measured$footer[i]), 130L, measured$max_rows[i])
    if (measured$spill[i] == 0L) {
      expect_identical(msg, "", info = paste(measured[i, ], collapse = " "))
    } else {
      expect_identical(.bw_by(msg), measured$spill[i], info = paste(measured[i, ], collapse = " "))
    }
  }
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
  # a header line that wraps is named as the header's: 5 lines, so the body
  # starts at 1080 + 5 * 204 + 204 = 2304 and the room is 15840 - 2304 - 1529
  # = 12007, and 52 rows need 12424 (with a one-line header the room is 12797)
  expect_match(.bw_render("x", 130L, 52L, header = rtf_header(list(c(l = .bw_path(30L))))),
               "the page header's line 1 may take", fixed = TRUE)
})

test_that("FT-DC6807 [FR-DC391]: landscape 9 pt with a footer of two lines says nothing at the usual max_rows (#1207)", {
  # 12240 - 1080 - (1080 + 408 + 15 + 204) = 9453 twips of room: 39 rows, the
  # title and the header row need 9434, 40 rows 9664
  two <- .bw_path(8L)
  for (r in c(25L, 30L, 36L, 39L)) {
    expect_identical(.bw_render(two, 130L, r, orientation = "landscape"), "", info = r)
  }
})
