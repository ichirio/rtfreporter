# as_rtftables() on a list hands every one of its own arguments on to each
# element; `first_rows` used to be validated and then dropped.

.alf_df <- function() data.frame(a = paste0("r", 1:12), b = 1:12)

.alf_rows <- function(p) vapply(p, function(z) NROW(z$data), 1L)

test_that("list input keeps first_rows, as the single table does", {
  d <- .alf_df()
  one <- as_rtftables(d, split = "rows", split_rows = 5, first_rows = 3)
  lst <- as_rtftables(list(t1 = d), split = "rows", split_rows = 5,
                      first_rows = 3)
  expect_identical(unname(.alf_rows(lst)), unname(.alf_rows(one)))
  expect_identical(unname(.alf_rows(lst))[1], 3L)
})

test_that("every formal of as_rtftables.default reaches the list recursion", {
  fm <- names(formals(as_rtftables.default))
  body_txt <- paste(deparse(body(as_rtftables.default)), collapse = "\n")
  expect_match(body_txt, "mget(setdiff(names(formals()), c(\"x\", \"...\"))",
               fixed = TRUE)
  d <- .alf_df()
  direct <- as_rtftables(d, split = "rows", split_rows = 4, first_rows = 2,
                         na = "-", cont_label = " (more)")
  via <- as_rtftables(list(d), split = "rows", split_rows = 4, first_rows = 2,
                      na = "-", cont_label = " (more)")
  expect_identical(unname(.alf_rows(via)), unname(.alf_rows(direct)))
  expect_true("first_rows" %in% fm)
})

test_that("an ARD with every row filtered out stops with a classed condition", {
  ae <- data.frame(ARM = c("Placebo", "Active"), .label = "Headache",
                   .kind = "categorical", stat_name = "n", stat = c(1, 2))
  expect_error(widen_ard(ae, cols = "ARM", cells = list(categorical = "{n}"),
                         filter = list(conds = list(quote(n >= 5)), any = TRUE, parents = "keep")),
               class = "rtfreporter_all_rows_filtered")
  cnd <- tryCatch(
    widen_ard(ae, cols = "ARM", cells = list(categorical = "{n}"),
              filter = list(conds = list(quote(n >= 5)), any = TRUE, parents = "keep")),
    condition = identity)
  expect_identical(class(cnd), c("rtfreporter_all_rows_filtered", "simpleError",
                                 "error", "condition"))
})

test_that("list input with page_by or a custom split drops first_rows, as 0.9.0 did", {
  d1 <- data.frame(g = rep(c("a", "b"), each = 4), v = 1:8)
  d2 <- d1
  d2$v <- d2$v * 2L
  expect_error(as_rtftables(d1, page_by = "g", first_rows = 3), "first_rows")
  ref <- as_rtftables(list(d1, d2), page_by = "g")
  expect_identical(as_rtftables(list(d1, d2), page_by = "g", first_rows = 3), ref)
  sp <- function(x, ...) list(x)
  expect_identical(as_rtftables(list(d1, d2), split = sp, first_rows = 3),
                   as_rtftables(list(d1, d2), split = sp))
})

test_that("list input gives first_rows to the first element only", {
  d1 <- .alf_df()
  d2 <- .alf_df()
  d2$b <- d2$b * 2L
  one <- as_rtftables(d1, split = "rows", split_rows = 5, first_rows = 3)
  rest <- as_rtftables(d2, split = "rows", split_rows = 5)
  both <- as_rtftables(list(d1, d2), split = "rows", split_rows = 5,
                       first_rows = 3)
  expect_identical(unname(.alf_rows(both)),
                   unname(c(.alf_rows(one), .alf_rows(rest))))
  expect_identical(both[[length(one) + 1L]]$data, rest[[1L]]$data)
})
