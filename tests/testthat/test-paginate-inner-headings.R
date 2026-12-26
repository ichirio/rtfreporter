# A table of three row levels cut inside an inner group (#1260): the next page
# repeats every heading that goes on, and an inner heading keeps its rows.
nb <- strrep(intToUtf8(160L), 4L)
ih_body <- function(socs) {
  lab <- unlist(lapply(names(socs), function(s) c(s, unlist(lapply(names(socs[[s]]), function(p) {
    c(paste0(nb, p), if (socs[[s]][[p]]) paste0(nb, nb, "Grade ", seq_len(socs[[s]][[p]])))
  })))))
  data.frame(label = lab, a = sprintf("%d (%d%%)", seq_along(lab), seq_along(lab)), stringsAsFactors = FALSE)
}
ih_pages <- function(x, ...) {
  p <- as_rtftables(x, ...)
  if (inherits(p, "rtftable")) list(p) else p
}
ih_lab <- function(p) lapply(p, function(z) gsub(nb, "  ", as.data.frame(z$data)[[1L]], fixed = TRUE))
ih_gi <- ih_body(list("GI disorders" = c(Nausea = 3L, Vomiting = 3L), "Skin disorders" = c(Rash = 2L)))

test_that("FT-TB1260-1 [FR-TB642]: a cut inside an inner group repeats every heading that goes on, outer first, without numbers, in both splits", {
  for (split in c("group_force", "group_safe")) {
    p <- ih_pages(ih_gi, split = split, max_rows = 8L, min_group_rows = 1L)
    expect_identical(ih_lab(p)[[1L]][6:8], c("  Vomiting", "    Grade 1", "    Grade 2"), label = split)
    expect_identical(ih_lab(p)[[2L]][1:3], c("GI disorders (Cont.)", "  Vomiting (Cont.)", "    Grade 3"), label = split)
    expect_identical(p[[2L]]$data[[2L]][1:2], c("", ""), label = split)
  }
  # a page per group cut by max_rows, and the pages of a page_by value
  p <- ih_pages(ih_gi, split = "by_value", max_rows = 8L, min_group_rows = 1L)
  expect_identical(ih_lab(p)[[2L]], c("GI disorders (Cont.)", "  Vomiting (Cont.)", "    Grade 3"))
  two <- rbind(cbind(ih_gi, sex = "F"), cbind(ih_gi, sex = "M"))
  p <- ih_pages(two, page_by = "sex", drop_cols = "sex", split = "group_force", max_rows = 8L, min_group_rows = 1L)
  for (i in c(2L, 4L)) expect_identical(ih_lab(p)[[i]][1:3], c("GI disorders (Cont.)", "  Vomiting (Cont.)", "    Grade 3"))
  # cont_label = "" repeats the headings alone, as it does the outer one
  p <- ih_pages(ih_gi, split = "group_force", max_rows = 8L, min_group_rows = 1L, cont_label = "")
  expect_identical(ih_lab(p)[[2L]][1:2], c("GI disorders", "  Vomiting"))
  # a cut between two terms: the SOC alone goes on
  p <- ih_pages(ih_gi, split = "group_force", max_rows = 5L, min_group_rows = 1L)
  expect_identical(ih_lab(p)[[2L]][1:2], c("GI disorders (Cont.)", "  Vomiting"))
})

test_that("FT-TB1260-2 [FR-TB642 FR-TB643]: a term longer than a page goes on over several pages, each with its headings and at least one row, never above max_rows", {
  x <- ih_body(list("GI disorders" = c(Nausea = 9L)))
  for (split in c("group_force", "group_safe")) for (m in 1:7) {
    lab <- ih_lab(ih_pages(x, split = split, max_rows = m))
    expect_lte(max(lengths(lab)), m)
    expect_identical(unlist(lapply(lab, function(l) l[!grepl("(Cont.)", l, fixed = TRUE)])), gsub(nb, "  ", x$label, fixed = TRUE))
    expect_true(all(vapply(lab, function(l) any(!grepl("(Cont.)", l, fixed = TRUE)), NA)))
    if (m >= 4L) expect_true(all(vapply(lab[-1L], function(l) identical(l[1:2], c("GI disorders (Cont.)", "  Nausea (Cont.)")), NA)))
  }
})

test_that("FT-TB1260-7 [FR-TB642]: a page without room for all headings has the outer one alone, the next page with room says them again", {
  lab <- c("S", paste0(nb, "P"), paste0(nb, nb, "G1"), paste0(nb, nb, nb, c("H1", "H2")), paste0(nb, nb, "G2"))
  p <- ih_lab(ih_pages(data.frame(label = lab, a = "1", stringsAsFactors = FALSE), split = "group_force", max_rows = 3L, min_group_rows = 0L))
  expect_identical(p, list(c("S", "  P", "    G1"), c("S (Cont.)", "      H1", "      H2"), c("S (Cont.)", "  P (Cont.)", "    G2")))
})

test_that("FT-TB1260-3 [FR-TB643]: an inner heading with fewer than min_group_rows of its rows moves to the next page, its SOC with it when nothing else is left of that", {
  # Vomiting would stand alone at the foot
  p <- ih_lab(ih_pages(ih_gi, split = "group_force", max_rows = 6L))
  expect_identical(p[[1L]], c("GI disorders", "  Nausea", "    Grade 1", "    Grade 2", "    Grade 3"))
  expect_identical(p[[2L]][1:3], c("GI disorders (Cont.)", "  Vomiting", "    Grade 1"))
  p0 <- ih_lab(ih_pages(ih_gi, split = "group_force", max_rows = 6L, min_group_rows = 0L))
  expect_identical(p0[[1L]][6L], "  Vomiting")
  # SOC and its first term, one grade: both move
  x <- ih_body(list("Any event" = integer(0), "Skin disorders" = c(Rash = 3L, Pruritus = 3L)))
  p <- ih_lab(ih_pages(x, split = "group_force", max_rows = 4L))
  expect_identical(p[[1L]], "Any event")
  expect_identical(p[[2L]][1:2], c("Skin disorders", "  Rash"))
})

test_that("FT-TB1260-4 [FR-TB642 FR-TB643]: blank rows between the groups, counted or not, are no heading, and no page is above max_rows", {
  x <- ih_body(list("GI disorders" = c(Nausea = 4L, Vomiting = 4L), "Skin disorders" = c(Rash = 4L, Pruritus = 3L), "Eye disorders" = c(Dry = 2L)))
  for (split in c("group_force", "group_safe")) for (cnt in c(TRUE, FALSE)) for (m in 6:12) {
    p <- ih_pages(x, split = split, max_rows = m, blank_rows = "between_groups", count_blank_rows = cnt,
                  blank_row_first = TRUE, blank_row_end = TRUE)
    n <- vapply(p, function(z) nrow(z$data) + if (cnt) length(attr(z$data, "rtf_blank_rows") %||% z$blank_rows) else 0L, 0)
    expect_lte(max(n), m)
    lab <- ih_lab(p)
    # a page opening with grades says their term
    for (l in lab[-1L]) {
      k <- which(!grepl("(Cont.)", l, fixed = TRUE))[1L]
      if (startsWith(l[k], "    ")) expect_match(l[k - 1L], "^  [A-Z][a-z]+ [(]Cont[.][)]$")
    }
  }
})

test_that("FT-TB1260-5 [FR-TB642]: two levels, a label with blanks of its own among them, have no inner heading", {
  x <- data.frame(label = c("GI disorders", paste0(nb, c("Nausea", " Headache", "Vomiting", "  Dizziness", "Fatigue", "Rash"))),
                  a = as.character(1:7), stringsAsFactors = FALSE)
  p <- ih_lab(ih_pages(x, split = "group_force", max_rows = 4L, min_group_rows = 1L))
  expect_identical(lapply(p, function(l) grep("(Cont.)", l, fixed = TRUE, value = TRUE)), list(character(), "GI disorders (Cont.)"))
})

test_that("FT-TB1260-6 [FR-TB642]: first_rows that cuts inside an inner group: the next page repeats both headings", {
  p <- as_rtftables(ih_gi, split = "group_force", max_rows = 8L, first_rows = 7L)
  expect_identical(ih_lab(p)[[2L]][1:3], c("GI disorders (Cont.)", "  Vomiting (Cont.)", "    Grade 2"))
})

# the same through a plan: SOC, term and grade as row keys, the terms' and
# SOCs' own numbers on their headings
ih_plan <- function(...) {
  socs <- list("GI disorders" = c(Nausea = 4L, Vomiting = 4L), "Skin disorders" = c(Rash = 4L, Pruritus = 3L))
  d <- do.call(rbind, lapply(names(socs), function(s) rbind(
    data.frame(SOC = s, PT = NA, GRADE = NA),
    do.call(rbind, lapply(names(socs[[s]]), function(p)
      data.frame(SOC = s, PT = p, GRADE = c(NA, paste("Grade", seq_len(socs[[s]][[p]])))))))))
  d$TRT <- "Drug A"
  d$variable <- "AE"
  d$stat_name <- "n"
  d$stat <- seq_len(nrow(d))
  p <- table_plan(d, cols = "TRT", rows = c(soc = "SOC", pt = "PT"), label = c(grade = "GRADE")) |>
    plan_cells("{n}", notes = FALSE) |>
    plan_stub(name = "row_label", before = TRUE) |>
    plan_paginate_rows(split = "group_force", ...) |>
    plan_apply()
  lapply(p, function(z) data.frame(l = gsub(nb, "  ", z$data[[1L]], fixed = TRUE), n = z$data[[2L]], stringsAsFactors = FALSE))
}

test_that("FT-PL1260 [FR-PL1033]: plan_paginate_rows(cont_label = , min_group_rows = ) hold for every level of a three-level table; no row doubled or lost", {
  body <- function(p) unlist(lapply(p, function(x) x$l[!is.na(x$n) & nzchar(x$n)]))
  all_rows <- body(ih_plan(max_rows = 100L))
  expect_length(all_rows, 21L)
  # the text of one's own on both levels
  p <- ih_plan(max_rows = 9L, cont_label = " (continued)", min_group_rows = 2L)
  expect_identical(p[[2L]]$l[1:3], c("GI disorders (continued)", "  Vomiting (continued)", "    Grade 3"))
  expect_identical(body(p), all_rows)
  # 3 rows wanted: Vomiting would keep two, so it moves whole
  p <- ih_plan(max_rows = 9L, cont_label = " (continued)", min_group_rows = 3L)
  expect_identical(utils::tail(p[[1L]]$l, 1L), "    Grade 4")
  expect_identical(p[[2L]]$l[1:3], c("GI disorders (continued)", "  Vomiting", "    Grade 1"))
  expect_identical(body(p), all_rows)
  # no text: the headings alone, on both levels, without their numbers
  p <- ih_plan(max_rows = 9L, cont_label = "", min_group_rows = 2L)
  expect_identical(p[[2L]]$l[1:3], c("GI disorders", "  Vomiting", "    Grade 3"))
  expect_false(any(nzchar(p[[2L]]$n[1:2]) & !is.na(p[[2L]]$n[1:2])))
  expect_identical(body(p), all_rows)
  # 0: a heading may stand alone at the foot
  p <- ih_plan(max_rows = 7L, min_group_rows = 0L)
  expect_identical(utils::tail(p[[1L]]$l, 1L), "  Vomiting")
  expect_identical(p[[2L]]$l[1:3], c("GI disorders (Cont.)", "  Vomiting (Cont.)", "    Grade 1"))
  expect_identical(body(p), all_rows)
})
