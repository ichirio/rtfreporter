# A page band line that wraps, on a full page (#1207)

.bw_render <- function(footer, n, max_rows = 40L) {
  df  <- data.frame(Subject = sprintf("XYZ-001-%03d", seq_len(n)))
  doc <- rtf_document(page = rtf_page(orientation = "portrait")) |>
    rtf_section(footer = rtf_footer(list(c(l = footer)))) |>
    rtf_tables(as_rtftables(df, max_rows = max_rows, split = "group_force"),
               titles = "Listing 16.2.7")
  f <- tempfile(fileext = ".rtf")
  on.exit(unlink(f))
  generate_rtfreport(doc, f)
}

test_that("FT-DC6807 [FR-DC391]: a footer line that may wrap is said once, with the full pages and no figure; a short table or a line that fits says nothing", {
  long <- paste0("/home/user/studies/XYZ-001/", strrep("deliverables/", 12), "L-16-2-7.R")
  # long footer, full pages (100 rows at 40 a page: pages 1 and 2 are full)
  expect_message(.bw_render(long, 100L),
                 "the page footer's line 1 may take 3 lines; full pages 1, 2",
                 fixed = TRUE)
  expect_message(.bw_render(long, 100L), "shorten the line or lower `max_rows`", fixed = TRUE)
  # long footer, a short table: no full page
  expect_no_message(.bw_render(long, 10L))
  # a footer that fits, full pages
  expect_no_message(.bw_render("Program: L-16-2-7.R", 100L))
})
