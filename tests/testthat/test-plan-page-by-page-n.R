# plan_col_header(values = list(n = "page")) with the pages of
# plan_paginate_rows(page_by = <one key>) (#1211): each page reads its own N
# as with plan_paginate_group(), also the pages max_rows cuts from one value.
# The ARD of cards::ADSL (public CDISC pilot data).

.pbn_ard <- function() {
  adsl <- cards::ADSL
  normalize_ard(cards::bind_ard(
    cards::ard_tabulate(adsl, by = SEX, variables = ARM),
    cards::ard_tabulate(adsl, by = c(SEX, ARM), variables = c(AGEGR1, RACE)),
    cards::ard_tabulate(adsl, by = SEX, variables = c(AGEGR1, RACE))))
}

.pbn_headers <- function(pages) {
  vapply(pages, function(x) paste(unlist(x$col_header), collapse = "|"), "")
}

test_that("FT-PL1211-1 [FR-PL1014]: (#1211) plan_paginate_rows(page_by = ) pages read their own {n} as plan_paginate_group() pages do", {
  skip_if_not_installed("cards")
  base <- function(n) {
    table_plan(.pbn_ard(), cols = "ARM", rows = c(page = "SEX", group = "variable")) |>
      plan_cells(categorical = "{n} ({p:.1f%})") |>
      plan_total() |>
      plan_col_header(c("", "{col}\n(N={n}) {N}"), values = n)
  }
  by_group <- function(n) {
    suppressWarnings(suppressMessages(
      base(n) |> plan_paginate_group("page", keep = FALSE) |> plan_apply()))
  }
  by_rows <- function(n, max_rows = 100) {
    suppressWarnings(suppressMessages(
      base(n) |> plan_paginate_rows(page_by = "page", max_rows = max_rows) |>
        plan_hide("page") |> plan_apply()))
  }
  # 1 and 4: the same headers, the Total column included, the key hidden
  g <- by_group(list(n = "page", N = "page"))
  r <- by_rows(list(n = "page", N = "page"))
  expect_identical(unname(.pbn_headers(r)), unname(.pbn_headers(g)))
  expect_match(.pbn_headers(r)[[1L]], "Placebo\n(N=53)", fixed = TRUE)
  expect_match(.pbn_headers(r)[[2L]], "Placebo\n(N=33)", fixed = TRUE)
  expect_match(.pbn_headers(r)[[1L]], "Total\n(N=143)", fixed = TRUE)
  # 2: every page cut from one value has that value's N
  cut <- by_rows(list(n = "page", N = "page"), max_rows = 3)
  expect_gt(length(cut), 2L)
  expect_identical(unname(.pbn_headers(cut)),
                   unname(.pbn_headers(g)[sub("\\.\\.\\.[0-9]+$", "", names(cut))]))
  # 3: the other scopes mean the same as with plan_paginate_group()
  for (n in list(list(n = "table", N = "table"), list(n = TRUE, N = TRUE),
                 list(n = "page", N = "table"))) {
    expect_identical(unname(.pbn_headers(by_rows(n))),
                     unname(.pbn_headers(by_group(n))))
  }
  expect_identical(
    plan_header_tokens(base(list(n = "page", N = "page")) |>
                         plan_paginate_rows(page_by = "page", max_rows = 100) |>
                         plan_hide("page")),
    plan_header_tokens(base(list(n = "page", N = "page")) |>
                         plan_paginate_group("page", keep = FALSE)))
})

test_that("FT-PL1211-2 [FR-PL1014]: (#1211) a page cut from \"ALT2\" reads ALT2's N, not ALT's", {
  skip_if_not_installed("cards")
  # fictional records: ALT has 2 + 3 subjects, ALT2 4 + 5
  d <- data.frame(PARAM = rep(c("ALT", "ALT2"), c(5L, 9L)),
                  ARM = c(rep(c("A", "B"), c(2L, 3L)), rep(c("A", "B"), c(4L, 5L))),
                  GRADE = c("0", "1", "2", "0", "1", "0", "1", "2", "3", "0", "1", "2", "3", "0"))
  ard <- normalize_ard(cards::bind_ard(
    cards::ard_tabulate(d, by = PARAM, variables = ARM),
    cards::ard_tabulate(d, by = c(PARAM, ARM), variables = GRADE)))
  pages <- suppressWarnings(suppressMessages(
    table_plan(ard, cols = "ARM", rows = c(page = "PARAM", group = "variable")) |>
      plan_cells(categorical = "{n}") |>
      plan_col_header(c("", "{col} (N={n})"), values = list(n = "page")) |>
      plan_paginate_rows(page_by = "page", max_rows = 2) |>
      plan_hide("page") |> plan_apply()))
  h <- .pbn_headers(pages)
  alt <- startsWith(names(h), "ALT...") | names(h) == "ALT"
  expect_gt(sum(!alt), 1L)
  expect_true(all(grepl("A (N=2)", h[alt], fixed = TRUE) & grepl("B (N=3)", h[alt], fixed = TRUE)))
  expect_true(all(grepl("A (N=4)", h[!alt], fixed = TRUE) & grepl("B (N=5)", h[!alt], fixed = TRUE)))
})

test_that("FT-PL1211-3 [FR-PL1014]: (#1211) two page_by keys still read the table's numbers", {
  skip_if_not_installed("cards")
  ard <- .pbn_ard()
  p <- table_plan(ard, cols = "ARM", rows = c(page = "SEX", group = "variable")) |>
    plan_paginate_rows(page_by = c("page", "variable"), max_rows = 100)
  expect_null(rtfreporter:::.plan_page_col(p))
  expect_identical(rtfreporter:::.plan_page_col(
    table_plan(ard, cols = "ARM", rows = c(page = "SEX", group = "variable")) |>
      plan_paginate_rows(page_by = "page", max_rows = 100)), "SEX")
})
