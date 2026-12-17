# plan_total() with plan_stat_groups()'s `.stat_group` as a column key
# (#1212): `.stat_group` is made in widen_ard(), so it is no key a Total is
# read for; each group gets its Total column.  Fictional ARD built by hand.

.tsg_ard <- function(stats) {
  st <- expand.grid(stat_name = stats, ARM = c("A", "B", NA),
                    .label = c("x", "y"), stringsAsFactors = FALSE)
  st$variable <- "V"
  st$.kind <- "categorical"
  st$stat <- seq_len(nrow(st))
  st
}

test_that("FT-PL1212-1 [FR-PL1013]: (#1212) plan_total() with .stat_group as a column key: a Total column per group, at its position, over = and three groups", {
  run <- function(cols, groups, ...) {
    st <- .tsg_ard(unname(unlist(groups)))
    cells <- c(list(categorical = sprintf("{%s}", groups[[1L]])),
               stats::setNames(as.list(sprintf("{%s}", unlist(groups[-1L]))),
                               names(groups)[-1L]))
    p <- table_plan(st, cols = cols, rows = c(group = "variable"))
    p <- do.call(plan_stat_groups, c(list(p), groups))
    p <- do.call(plan_cells, c(list(p), cells)) |> plan_total(...)
    as.data.frame(plan_apply(p, "table"))
  }
  two <- list(subjects = "n", events = "n_event")
  val <- c("A____subjects", "A____events", "B____subjects", "B____events")
  tot <- c("Total____subjects", "Total____events")

  tab <- run(c("ARM", ".stat_group"), two)
  expect_identical(setdiff(names(tab), c("group", "label")), c(val, tot))
  # the overall rows (no ARM): records 5, 6 and 11, 12
  expect_identical(as.character(tab$Total____subjects), c("5", "11"))
  expect_identical(as.character(tab$Total____events), c("6", "12"))

  tab <- run(c("ARM", ".stat_group"), two, position = "first")
  expect_identical(setdiff(names(tab), c("group", "label")), c(tot, val))

  tab <- run(c("ARM", ".stat_group"), two, over = "ARM")
  expect_identical(setdiff(names(tab), c("group", "label")), c(val, tot))

  three <- list(subjects = "n", events = "n_event", pct = "p")
  tab <- run(c("ARM", ".stat_group"), three)
  expect_identical(setdiff(names(tab), c("group", "label")),
                   paste(rep(c("A", "B", "Total"), each = 3L),
                         c("subjects", "events", "pct"), sep = "____"))
  expect_identical(as.character(tab$Total____pct), c("9", "18"))

  # .stat_group outside the arm: each group's Total under it
  tab <- run(c(".stat_group", "ARM"), two)
  expect_identical(setdiff(names(tab), c("group", "label")),
                   c("subjects____A", "subjects____B", "subjects____Total",
                     "events____A", "events____B", "events____Total"))
})
