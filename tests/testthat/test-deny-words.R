# Source-tree hygiene: no deny-listed pattern anywhere in the package files.
# The patterns live in deny-words.txt (this directory), one regex per line.

test_that("no deny-listed pattern appears in the source tree", {
  skip_on_cran()
  root <- normalizePath(file.path(testthat::test_path(), "..", ".."),
                        mustWork = FALSE)
  dirs <- file.path(root, c("R", "man", "vignettes", "inst", "tests"))
  skip_if_not(all(file.exists(file.path(root, "DESCRIPTION"))) &&
                all(dir.exists(dirs[c(1L, 2L, 5L)])),
              "package source tree not available")
  dirs <- dirs[dir.exists(dirs)]

  deny_file <- file.path(root, "tests", "testthat", "deny-words.txt")
  skip_if_not(file.exists(deny_file), "deny-words.txt not available")
  pats <- trimws(readLines(deny_file, warn = FALSE))
  pats <- pats[nzchar(pats) & !startsWith(pats, "#")]
  expect_gt(length(pats), 0L)

  files <- list.files(dirs, recursive = TRUE, full.names = TRUE,
                      all.files = TRUE)
  files <- files[!dir.exists(files)]
  files <- files[normalizePath(files) != normalizePath(deny_file)]
  hits <- character()
  for (f in files) {
    # skip true binaries (a NUL byte in the first bytes), never by extension
    bytes <- readBin(f, "raw", n = min(8192L, file.size(f)))
    if (any(bytes == as.raw(0L))) next
    lines <- suppressWarnings(readLines(f, warn = FALSE, encoding = "UTF-8"))
    for (p in pats) {
      i <- which(grepl(p, lines, perl = TRUE, useBytes = TRUE, ignore.case = TRUE))
      if (length(i)) {
        hits <- c(hits, sprintf("%s:%d  [%s]", sub(paste0("^", root, "/"), "", f), i, p))
      }
    }
  }
  expect_identical(hits, character(),
                   info = paste(c("deny-listed pattern found:", hits), collapse = "\n"))
})
