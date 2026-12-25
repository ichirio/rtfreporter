#' Line up every number of a column whatever the cells' forms
#'
#' A cell-format function (see the `cell_format` argument of [as_rtftables()])
#' for a column that mixes cell forms -- counts, `n (%)`, `n/N (%)`,
#' `mean (SD)`, `estimate (lower, upper)`, p-values -- so that, in a monospace
#' font, the digits of its numbers stand in columns.  It only pads; the text
#' of a cell is never changed.  Also available by name, `"parts"`
#' (`plan_columns(cell_format = "parts")`, `as_rtftables(cell_format = "parts")`).
#'
#' The whole column is taken at once (before pagination, so every page has the
#' same layout):
#'
#' * **Form.** A cell's form is its text with each number written as `#`:
#'   `"# (#)"`, `"#/# (#)"`, `"# (#, #)"`.  A number may carry a sign and
#'   decimals, and a `<`, `>`, `<=`, `>=` written right before it (`"<0.001"`,
#'   `"(<1%)"`); `NE` counts as a number.
#' * **Within a form** each number is decimal-aligned with the same number of
#'   the other cells of that form: its integer part (sign and `<` included)
#'   right-justified, its decimals left-justified.  So units digits, decimal
#'   points, parentheses, commas and slashes line up.  Padding that would fall
#'   just after a `(` goes before it: `"  2   (2.4)"`, not `"2 ( 2.4)"`.  A
#'   number with fewer decimals than the others is padded after it, so
#'   `"(<1%)"` and `"(100)"` have their units digit under the units digit of
#'   `"(42.5%)"` and `"(36.6)"`, and the `)` still lines up.  An `NE` that a
#'   closing bracket follows at once is the exception: it is no part of its slot's
#'   width and takes no padding, it starts where the slot starts and the bracket
#'   stands right after it (`"(11.9, NE)"`); the numbers' rows line up among
#'   themselves.
#' * **Across forms** the units digit of every cell's first number is in one
#'   column, whatever is written before it on the same line (`"("`, `"<"`,
#'   `"-"`), so a bare `"0"`, an `"NE"`, a count and an estimate share it.
#' * **One width.** Every aligned cell is padded on the right to the widest,
#'   so a centred column stays aligned.
#'
#' Cells that do not start with a number (after any `(`) -- text, a label, an
#' empty cell -- are returned unchanged.  Spaces already in a cell (an earlier
#' alignment, non-breaking spaces) are not kept: the cell is re-padded.
#'
#' @inheritParams fmt_right_align
#' @param na Text to print for a missing value.  A non-empty token is placed
#'   like a bare count, its right edge under the units digits.
#'
#' @return Character vector the same length as `x`.  Every space in an aligned
#'   cell is `nbsp`.
#'
#' @examples
#' show <- function(x) writeLines(paste0("|", x, "|"))
#' show(fmt_parts(c("2 (2.4)", "30 (36.6)", "0", "100 (100.0)"), nbsp = " "))
#' show(fmt_parts(c("75", "129.7 (16.19)", "6.2 (8.63)", "-0.4 (10.99)",
#'                  "95, 171"), nbsp = " "))
#' show(fmt_parts(c("18.2 (15.2, 19.6)", "NE (21.3, NE)", "8.4 (6.1, 10.0)"),
#'                nbsp = " "))
#' show(fmt_parts(c("12 (42.5%)", "3 (<1%)", NA), na = "-", nbsp = " "))
#'
#' @seealso [fmt_count_paren()], [fmt_value_paren()], [fmt_right_align()], and
#'   the `cell_format` argument of [as_rtftables()].
#' @export
fmt_parts <- function(x, nbsp = "\u00a0", na = "") {
  if (length(x) == 0L) return(x)
  na   <- .check_na_text(na)
  nbsp <- .check_nbsp(nbsp)
  miss <- is.na(x)                  # before as.character(): NaN is missing
  x <- as.character(x)
  x[miss] <- na

  # A copy to parse: non-breaking / zero-width spaces as spaces, runs of
  # spaces as one, none just inside a parenthesis.
  xp <- gsub("[\u00a0\u200b]", " ", x)
  xp <- gsub(" +", " ", trimws(xp))
  xp <- gsub("\\( +", "(", xp)
  xp <- gsub(" +\\)", ")", xp)

  # A number: <, >, <=, >= (or the signs), a sign, digits, decimals; or NE.
  # Not part of a word ("C1D1"); the dash of "1-2" is not a sign.
  num_rx <- paste0("(?<![0-9A-Za-z.])(?:[<>]=?|[\u2264\u2265])?",
                   "(?:-?[0-9]+(?:\\.[0-9]+)?|NE)(?![0-9A-Za-z])")
  isna <- nzchar(na) & xp == na
  lead <- !isna & grepl(paste0("^\\(*", num_rx), xp, perl = TRUE)
  if (!any(lead | isna)) return(x)

  out  <- xp
  skel <- rep(NA_character_, length(x))
  skel[lead] <- gsub(num_rx, "#", xp[lead], perl = TRUE)
  lw   <- rep(NA_integer_, length(x))   # where each cell's first units digit ends

  for (f in unique(skel[lead])) {
    i    <- which(skel == f & lead)
    toks <- regmatches(xp[i], gregexpr(num_rx, xp[i], perl = TRUE))
    txt  <- strsplit(f, "#", fixed = TRUE)[[1L]]
    k    <- length(toks[[1L]])
    txt  <- c(txt, rep("", k + 1L - length(txt)))
    tm   <- matrix(unlist(toks), ncol = k, byrow = TRUE)
    ip   <- sub("\\..*$", "", tm)                          # integer part
    fp   <- substring(tm, nchar(ip) + 1L)                  # "." and decimals
    ip   <- matrix(ip, ncol = k); fp <- matrix(fp, ncol = k)
    # (an NE that a closing bracket follows at once is no part of its slot's width:
    # it starts where the slot starts and takes no padding, "(11.9, NE)")
    shut <- tm == "NE" & matrix(grepl("^[])]", txt[-1L]), nrow(tm), k, byrow = TRUE)
    wi   <- vapply(seq_len(k), function(j) max(0L, nchar(ip[!shut[, j], j])), 0L)
    wf   <- vapply(seq_len(k), function(j) max(0L, nchar(fp[!shut[, j], j])), 0L)
    for (r in seq_along(i)) {
      s <- txt[1L]
      for (j in seq_len(k)) {
        s <- if (shut[r, j]) paste0(s, ip[r, j], txt[j + 1L]) else
          paste0(s, .pad_left(ip[r, j], wi[j]), .pad_right(fp[r, j], wf[j]), txt[j + 1L])
      }
      out[i[r]] <- gsub("\\(( +)", "\\1(", s)
    }
    lw[i] <- nchar(txt[1L]) + wi[1L]
  }
  lw[isna] <- nchar(na)

  do <- lead | isna
  w  <- max(lw[do])
  out[isna] <- na
  out[do] <- paste0(strrep(" ", w - lw[do]), out[do])
  out[do] <- .pad_right(out[do], max(nchar(out[do])))
  if (!identical(nbsp, " ")) out[do] <- gsub(" ", nbsp, out[do], fixed = TRUE)
  x[do] <- out[do]
  x
}

# Internal: pad to a width in characters (formatC() counts bytes).
.pad_left <- function(s, w) paste0(strrep(" ", pmax(0L, w - nchar(s))), s)
.pad_right <- function(s, w) paste0(s, strrep(" ", pmax(0L, w - nchar(s))))
