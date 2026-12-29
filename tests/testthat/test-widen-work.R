# widen_ard() is what a table of several parts waits for at each preview
# (#1274): it reads each record as plain vectors and builds its long frame
# once, so the data frames it makes do not grow with the rows.

work_ard <- function(n) {
  d <- expand.grid(TRT = c("A", "B"), variable_level = sprintf("s%03d", seq_len(n)),
                   stringsAsFactors = FALSE)
  d$variable <- "V"
  d$context <- "categorical"
  d$stat_name <- "n"
  d$stat <- seq_len(nrow(d))
  d$stat_fmt <- as.character(d$stat)
  d$.label <- d$variable_level
  d$.kind <- "categorical"
  class(d) <- c("ard_long", "data.frame")
  d
}

# how many data frames one call builds
frames_made <- function(expr) {
  made <- 0L
  suppressMessages(trace("data.frame", function() made <<- made + 1L,
                         print = FALSE, where = baseenv()))
  on.exit(suppressMessages(untrace("data.frame", where = baseenv())))
  force(expr)
  made
}

test_that("widen_ard() makes no data frame a cell or a row", {
  one <- function(n) {
    d <- work_ard(n)
    frames_made(widen_ard(d, cols = "TRT", rows = list(k = ~"{variable_level}"),
                          cells = "{n}"))
  }
  expect_identical(one(40L), one(4L))
  rows <- function(n) {
    d <- work_ard(n)
    frames_made(widen_ard(d, cols = "TRT", stats = "rows",
                          rows = c(k = "variable_level")))
  }
  expect_identical(rows(40L), rows(4L))
})

test_that("a row template and its guards read one record at a time", {
  seen <- list()
  note <- function(x) {
    seen[[length(seen) + 1L]] <<- x
    FALSE
  }
  d <- work_ard(3L)
  d$SITE <- factor(rep(c("x", "y", "z"), each = 2L), levels = c("z", "y", "x"))
  out <- widen_ard(d, cols = "TRT", cells = "{n}", rows = list(
    k = (note(paste(SITE, collapse = "+")) || TRUE) ~ "{SITE} {variable_level}",
    j = (if (.label == "s001") TRUE else FALSE) ~
      "first {.label}"))
  # the user's function: once a row of the ARD, with that row's value alone
  expect_identical(unlist(seen), rep(c("x", "y", "z"), each = 2L))
  expect_identical(as.character(out$k), c("x s001", "y s002", "z s003"))
  expect_identical(as.character(out$j), c("first s001", NA, NA))
  expect_identical(out$B, c("2", "4", "6"))
})

test_that("a row template of plain columns is not read record by record", {
  read <- 0L
  real <- rtfreporter:::.ard_label_text
  local_mocked_bindings(.ard_label_text = function(...) {
    read <<- read + 1L
    real(...)
  }, .package = "rtfreporter")
  d <- work_ard(3L)
  d$SITE <- factor(rep(c("x", "y", "z"), each = 2L), levels = c("z", "y", "x"))
  d$SITE[5:6] <- NA
  out <- widen_ard(d, cols = "TRT", cells = "{n}", rows = list(
    k = ~"{SITE}: {variable_level} {SITE}", c = ~"Summary"))
  expect_identical(read, 0L)
  expect_identical(as.character(out$k),
                   c("x: s001 x", "y: s002 y", NA))
  expect_identical(out$c, rep("Summary", 3L))
  # a statistic's name is one record's: read one at a time, as a condition is
  widen_ard(d, cols = "TRT", cells = "{n}", rows = list(k = ~"{n}"))
  expect_identical(read, 6L)
})

test_that("cell_rows() lines come out as named, rows numbered", {
  out <- widen_ard(work_ard(1L), cols = "TRT",
                   cells = cell_rows("Count" = "{n}", "Again" = "{n}"))
  expect_identical(out$label, c("Count", "Again"))
  expect_identical(out$A, c("1", "1"))
  expect_identical(row.names(out), c("1", "2"))
})
