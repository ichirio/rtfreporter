# ============================================================================
#  Package-level help: four complete, runnable clinical recipes
# ============================================================================
#
#  The example audit behind #317: of 77 help topics, 39 had examples of ten
#  lines or fewer and only 10 ended in a rendered RTF.  Most pages showed a
#  call but never a result, and nothing showed that a demographics table and
#  an adverse-events table use almost disjoint arguments.
#
#  This topic is the answer.  Each recipe runs end to end -- data in, RTF out
#  -- and is written so it can be pasted whole.

#' Four complete recipes: DM, AE, PK and LB
#'
#' Copy-and-run examples for the four table shapes a clinical report is mostly
#' made of.  Each builds its data, its table and its document, and ends in a
#' rendered RTF.  They are deliberately shown together because **their
#' arguments barely overlap** -- what a demographics table needs, an adverse
#' events table does not, and vice versa.
#'
#' @section Which arguments each shape actually uses:
#'
#' \tabular{lllll}{
#'   **Setting** \tab **DM** \tab **AE** \tab **PK** \tab **LB** \cr
#'   `stub` (hierarchy)           \tab -- \tab yes \tab yes \tab -- \cr
#'   `group_col` / `group_by`     \tab yes \tab yes \tab yes \tab -- \cr
#'   `blank_rows`                 \tab -- \tab yes \tab yes \tab -- \cr
#'   `split` / `max_rows`         \tab yes \tab yes \tab yes \tab -- \cr
#'   `page_by` (a page per value) \tab -- \tab -- \tab -- \tab yes \cr
#'   `drop_cols` (hidden carrier) \tab -- \tab -- \tab -- \tab yes \cr
#'   `cell_format` (n, % aligned) \tab -- \tab yes \tab -- \tab yes \cr
#'   `set_col_header()` (N=xx)    \tab -- \tab yes \tab -- \tab yes \cr
#'   `set_decimal_split()`        \tab -- \tab -- \tab yes \tab -- \cr
#'   `paginate_cols()` (too wide) \tab -- \tab -- \tab yes \tab -- \cr
#'   `fmt_*()` before building    \tab -- \tab yes \tab yes \tab yes
#' }
#'
#' The single most common mistake is reaching for `stub` on a table that
#' has no hierarchy (DM), or omitting it on one that does (AE, PK).
#'
#' @section DM -- demographics:
#'
#' A flat table of characteristics.  No hierarchy, so **no stub**; the only
#' structure is that a page must not split a characteristic away from its
#' statistics, which `split = "group_safe"` guarantees.
#'
#' @section AE -- adverse events:
#'
#' A two-level hierarchy (system organ class / preferred term) folded into one
#' indented stub column, with a blank line between organ classes.  Because the
#' stub merges `SOC` and `PT`, group detection reads the **indentation**
#' (`group_by = "indent"`) rather than a column.  `cell_format =
#' "count_paren_bare"` lines the counts and the percentages up in columns (a
#' bare `"0"` on the count's digit), each arm's header carries its `N=xx`, and
#' the footnote block's top border draws the rule under the table.
#'
#' @section PK -- concentrations:
#'
#' Like AE in shape, but the values are numbers with differing decimal counts
#' and the visits run across the columns.  So it adds two things no other
#' shape needs: `set_decimal_split()` to line the decimal points up, and
#' `paginate_cols()` because the table is wider than the page.
#'
#' @section LB -- laboratory shift:
#'
#' One parameter per page: baseline category down, post-baseline category
#' across, by arm.  The parameter is a column that is never printed -- the
#' "carrier" idiom.  Name it in `page_by` **and** in `drop_cols`: the first
#' gives each parameter its own page, the second keeps it off the table.  The
#' page header writes the parameter's name with `{PARAM}`, the page's value
#' of that column.  Each arm's `N=xx` heads a "Worst Post-baseline" row over
#' its Low / Normal / High, then a Total column; a Total row closes the table.
#' The cells are n (%), lined up by `cell_format = "count_paren_bare"` on the
#' count columns.  The denominator is the subjects in the arm with a baseline
#' and at least one post-baseline value of the parameter -- the Total row's
#' Total, which can be smaller than N -- and a footnote says so.
#'
#' @name rtfreporter-recipes
#' @seealso [as_rtftables()] for the conversion, [rtf_tables()] for placement,
#'   [generate_rtfreport()] to render.  The `vignette("rtfreporter-quickstart")`
#'   walks through one report slowly.
#'
#' @examples
#' # ==========================================================================
#' # 1. DM -- demographics.  Flat table, grouped by characteristic.
#' # ==========================================================================
#' dm <- data.frame(
#'   Characteristic = c("Age (years)", "Age (years)", "Age (years)",
#'                      "Sex", "Sex"),
#'   Statistic      = c("n", "Mean (SD)", "Median", "Male, n (%)",
#'                      "Female, n (%)"),
#'   `Drug A`       = c("60", "54.2 (11.3)", "55.0", "31 (51.7%)",
#'                      "29 (48.3%)"),
#'   `Drug B`       = c("58", "56.8 (10.1)", "57.5", "27 (46.6%)",
#'                      "31 (53.4%)"),
#'   check.names = FALSE, stringsAsFactors = FALSE
#' )
#'
#' dm_doc <- rtf_document(page = rtf_page(orientation = "landscape")) |>
#'   rtf_tables(
#'     as_rtftables(dm,
#'                  group_col = "Characteristic",   # keep a characteristic whole
#'                  split     = "group_safe",
#'                  max_rows  = 20,
#'                  border    = "tfl"),
#'     titles = list(c("Table 14.1.1",
#'                     "Demographic and Baseline Characteristics",
#'                     "<Safety Analysis Set>"))
#'   )
#' f <- tempfile(fileext = ".rtf")
#' generate_rtfreport(dm_doc, f, overwrite = TRUE)
#'
#' # ==========================================================================
#' # 2. AE -- adverse events.  SOC / PT hierarchy folded into one stub column.
#' # ==========================================================================
#' ae <- data.frame(
#'   SOC = c(rep("Cardiac disorders", 2), rep("Gastrointestinal disorders", 3)),
#'   PT  = c("Atrial fibrillation", "Bradycardia",
#'           "Nausea", "Vomiting", "Diarrhoea"),
#'   `Drug A` = c("3 (5.0%)", "1 (1.7%)", "8 (13.3%)", "4 (6.7%)", "2 (3.3%)"),
#'   `Drug B` = c("2 (3.4%)", "0", "6 (10.3%)", "3 (5.2%)", "5 (8.6%)"),
#'   check.names = FALSE, stringsAsFactors = FALSE
#' )
#'
#' big_n <- c(`Drug A` = 60L, `Drug B` = 58L)     # treated subjects per arm
#' ae_hdr <- sprintf("%s\nN=%d\nn (%%)", names(big_n), big_n)
#' names(ae_hdr) <- names(big_n)                  # a named patch: these columns
#'
#' ae_pages <- as_rtftables(ae,
#'                  stub        = c("SOC", "PT"),  # the hierarchy DM does not have
#'                  group_by    = "indent",        # groups are found by indentation
#'                  blank_rows  = "between_groups",
#'                  split       = "group_safe",
#'                  max_rows    = 20,
#'                  cell_format = "count_paren_bare",  # n and (%) in columns
#'                  border      = "tfl") |>
#'   set_col_header(ae_hdr)                       # "Drug A" / "N=60" / "n (%)"
#'
#' ae_doc <- rtf_document(page = rtf_page(orientation = "landscape")) |>
#'   rtf_tables(ae_pages,
#'     titles = list(c("Table 14.3.1",
#'                     "Adverse Events by System Organ Class and Preferred Term",
#'                     "<Safety Analysis Set>"))) |>
#'   rtf_footnotes("Percentages use the number of treated subjects (N).",
#'                 border = rtf_border(top = TRUE))  # the rule under the table
#' generate_rtfreport(ae_doc, f, overwrite = TRUE)
#'
#' # ==========================================================================
#' # 3. PK -- concentrations.  Decimal alignment and a table wider than a page.
#' # ==========================================================================
#' pk <- data.frame(
#'   Time      = c(rep("1 h", 3), rep("2 h", 3)),
#'   Statistic = rep(c("n", "Mean", "SD"), 2),
#'   `Day 1`   = c("24", "1104.5", "233.41"),
#'   `Day 7`   = c("24", "88.012", "19.223"),
#'   `Day 14`  = c("24", "9.0125", "2.1044"),
#'   `Day 28`  = c("24", "1234.5", "301.22"),
#'   check.names = FALSE, stringsAsFactors = FALSE
#' )
#'
#' pk_pages <- as_rtftables(
#'   pk,
#'   stub       = c("Time", "Statistic"),
#'   group_by   = "indent",
#'   blank_rows = "between_groups",
#'   # ABSOLUTE widths: relative ones are normalised to the page, so the table
#'   # could never be too wide and paginate_cols() would have nothing to do
#'   column_widths_twips = c(2000L, rep(1800L, 4)),
#'   border     = "tfl"
#' )
#'
#' pk_pages <- pk_pages |>
#'   set_decimal_split(cols = 2:5) |>   # line the decimal points up
#'   paginate_cols(at = 4L, keep = 1L)  # split by COLUMN, repeat the stub
#'
#' pk_doc <- rtf_document(page = rtf_page(orientation = "landscape"))
#' for (p in pk_pages) pk_doc <- rtf_tables(pk_doc, p)
#' generate_rtfreport(pk_doc, f, overwrite = TRUE)
#'
#' # ==========================================================================
#' # 4. LB -- laboratory shift, n (%), one parameter per page, named at its top.
#' # ==========================================================================
#' # Counts: baseline Low / Normal / High down, worst post-baseline Low / Normal
#' # / High across, for the subjects with a baseline and at least one
#' # post-baseline value of the parameter (fewer than N where some lack one).
#' lb_counts <- list(
#'   "Alanine Aminotransferase (U/L)" = list(
#'     A = c(3, 2, 0,   1, 43, 3,   0, 2, 4),     # 58 of N=60
#'     B = c(2, 1, 0,   2, 42, 2,   0, 3, 4)),    # 56 of N=58
#'   "Aspartate Aminotransferase (U/L)" = list(
#'     A = c(2, 3, 0,   0, 47, 2,   0, 1, 5),     # 60 of N=60
#'     B = c(4, 0, 0,   1, 42, 3,   0, 2, 5)))    # 57 of N=58
#' big_n <- c(A = 60L, B = 58L)
#'
#' # n (%) with a Total row and column; the denominator is the table's total
#' shift_cells <- function(x) {
#'   m <- matrix(x, 3, byrow = TRUE)
#'   m <- cbind(m, rowSums(m))
#'   m <- rbind(m, colSums(m))
#'   ifelse(m == 0, "0", sprintf("%d (%.1f%%)", m, 100 * m / m[4, 4]))
#' }
#' cats <- c("Low", "Normal", "High", "Total")
#' lb <- do.call(rbind, lapply(names(lb_counts), function(p) {
#'   cells <- cbind(shift_cells(lb_counts[[p]]$A), shift_cells(lb_counts[[p]]$B))
#'   colnames(cells) <- paste0(rep(c("A_", "B_"), each = 4), cats)
#'   data.frame(PARAM = p, Baseline = cats, cells, stringsAsFactors = FALSE)
#' }))
#'
#' lb_pages <- as_rtftables(lb,
#'                          page_by     = "PARAM",   # a page per parameter ...
#'                          drop_cols   = "PARAM",   # ... but never print it
#'                          # PARAM and Baseline as they are; n (%) in columns
#'                          cell_format = c(list(NULL, NULL),
#'                                          rep(list("count_paren_bare"), 8)),
#'                          border      = "tfl") |>
#'   set_col_header(                               # rows top first
#'     list(col_cell(c("A_Low", "A_Total"), sprintf("Drug A\nN=%d", big_n[["A"]])),
#'          col_cell(c("B_Low", "B_Total"), sprintf("Drug B\nN=%d", big_n[["B"]]))),
#'     list(col_cell(c("A_Low", "A_High"), "Worst Post-baseline"),
#'          col_cell(c("B_Low", "B_High"), "Worst Post-baseline")),
#'     c("Baseline", cats, cats))
#'
#' lb_doc <- rtf_document(page = rtf_page(orientation = "landscape")) |>
#'   rtf_section(header = rtf_header(rows = list(
#'     c(l = "Parameter: {PARAM}")))) |>          # the page's PARAM value
#'   rtf_tables(lb_pages,
#'     titles = list(c("Table 14.3.4.1",
#'                     "Shift from Baseline to Worst Post-baseline Category",
#'                     "<Safety Analysis Set>"))) |>
#'   rtf_footnotes(c(
#'     "Low / Normal / High: the site's reference range categories.",
#'     paste("Percentages use the subjects in the arm with a baseline and at",
#'           "least one post-baseline value (the Total row's Total).")),
#'     border = rtf_border(top = TRUE))
#' generate_rtfreport(lb_doc, f, overwrite = TRUE)
#'
#' unlink(f)
NULL
