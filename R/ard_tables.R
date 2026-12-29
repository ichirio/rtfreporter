# ============================================================================
#  Tables from a cards / cardx ARD: the immediate form
# ----------------------------------------------------------------------------
#  Moved here from tflspec (plan E of the design discussion, #491), so that
#  a plan and the rendering it declares live in one package and a generated
#  table program needs only rtfreporter (and cards).  No Excel, no spec:
#  the definition workbook stays in tflspec, which builds a plan from it
#  through the exported verbs.
# ============================================================================

# ============================================================================
#  cards/cardx ARD  ->  table data.frame, and the table / report specs
# ----------------------------------------------------------------------------
#  Moved from rtfreporter (issue #474, branch feat/474-ard-experimental) when
#  the ARD / plan work became its own package.  rtfreporter keeps the
#  renderer; everything here produces what it renders.
# ----------------------------------------------------------------------------
#  DESIGN RULE (from users' report examples): the ARD's *object attributes* are never
#  read.  attr(ard, "args") is ordered differently per generator, mixes `by`
#  with `variables`, and is silently dropped for the second operand of
#  dplyr::bind_rows(); the ARD class survives bind_rows() of a different shape,
#  so S3 dispatch on it lies too.  Every structural fact -- which key goes
#  across, which goes down, what nests inside what -- is an explicit argument.
#  Only the tibble's own *rows* are inspected.
#
#  cards / readxl / writexl are optional and reached through
#  requireNamespace().
# ============================================================================



# ---------------------------------------------------------------- utilities

.ard_stop <- function(...) stop(..., call. = FALSE)

# An argument that was not given at all.  Classed so that a plan does not
# blame its layers for it: nothing declared it, and the fix is to declare
# `role` in table_plan().
.ard_stop_missing <- function(role, ...) {
  stop(structure(class = c("rtfreporter_missing_role", "error", "condition"),
                 list(message = paste0(...), call = NULL, role = role)))
}

# Column names an ARD uses structurally; these can always be referenced
# directly by `cols` / `rows` / `label`.
.ard_structural <- function() {
  c("variable", "variable_level", "context", "stat_name", "stat_label",
    "stat", "stat_fmt", ".kind", ".depth", ".label", ".overall",
    ".key_own")
}

# Flatten one list-column.  An element that is NULL, or longer than one, or a
# function/closure (cards stores fmt_fun there) becomes NA.
#
# A FACTOR element is converted to its label first.  cards stores the level of
# a factor variable as a one-element factor, and `unlist()` on those yields the
# integer codes -- so a demographics table came out with `1`, `2`, `3` in the
# label column where it should read `<65`, `65-74`, `>=75`.  The label is right
# there in the ARD; only the flattening lost it.  (cards' own
# `rename_ard_columns(fct_as_chr = TRUE)` makes the same conversion.)
.ard_unlist_col <- function(col) {
  if (!is.list(col)) return(col)
  n <- length(col)
  simple <- vapply(col, function(e) {
    length(e) == 1L && is.atomic(e) && !is.list(e)
  }, logical(1))
  out <- vector("list", n)
  for (i in seq_len(n)) {
    e <- if (simple[i]) col[[i]] else NA
    out[[i]] <- if (is.factor(e)) as.character(e) else e
  }
  vals <- unlist(out, use.names = FALSE)
  if (length(vals) != n) vals <- rep(NA, n)
  vals
}

# A `stat` list column with text in it (cardx's tests: `method`,
# `alternative`; `paired` TRUE / FALSE), read value by value: the numbers as
# numbers (never through their text, which would lose digits) and the rest
# as text.  NULL when every value is a number (or there is no text), so the
# column is flattened as before.
.ard_stat_text <- function(col) {
  if (!is.list(col)) return(NULL)
  one <- function(e) length(e) == 1L && is.atomic(e) && !is.list(e)
  is_txt <- vapply(col, function(e) one(e) && (is.character(e) || is.factor(e)),
                   logical(1))
  if (!any(is_txt)) return(NULL)
  num <- rep(NA_real_, length(col))
  text <- rep(NA_character_, length(col))
  for (i in seq_along(col)) {
    e <- col[[i]]
    if (!one(e) || is.na(e)) next
    if (is.numeric(e)) {
      num[i] <- as.numeric(e)
    } else {
      v <- suppressWarnings(as.numeric(as.character(e)))
      # "0.95" written as text is still a number; "two.sided" is not
      if (!is.logical(e) && !is.na(v)) num[i] <- v else text[i] <- as.character(e)
    }
  }
  list(num = num, text = text)
}

# The level order a factor variable declared, read off the ARD's one-element
# factors before they are flattened.  An analyst who wrote `factor(levels = )`
# has already said how the rows should run; taking it saves them saying it
# again in `levels =`, and keeps the order right when a level is missing from
# one treatment group.  Returns a named list: variable -> levels.
.ard_factor_levels <- function(x) {
  if (!all(c("variable", "variable_level") %in% names(x))) return(NULL)
  lv <- x[["variable_level"]]
  if (!is.list(lv)) return(NULL)
  vars <- as.character(.ard_unlist_col(x[["variable"]]))
  out <- list()
  for (i in seq_along(lv)) {
    e <- lv[[i]]
    if (!is.factor(e) || is.na(vars[i]) || vars[i] %in% names(out)) next
    out[[vars[i]]] <- levels(e)
  }
  if (length(out)) out else NULL
}

# The same for the GROUPING variables: `groupN_level` holds the level of
# `groupN` as a one-element factor too, and that one element still carries
# the whole `levels()` -- unused levels included, and through bind_ard() /
# dplyr::bind_rows() -- so the order a treatment variable was declared in is
# in the ARD for the reading.  Returns a named list: variable -> levels.
.ard_group_factor_levels <- function(x) {
  out <- list()
  for (g in grep("^group[0-9]+$", names(x), value = TRUE)) {
    lv <- x[[paste0(g, "_level")]]
    if (!is.list(lv)) next
    vars <- as.character(.ard_unlist_col(x[[g]]))
    for (i in seq_along(lv)) {
      e <- lv[[i]]
      if (!is.factor(e) || is.na(vars[i]) || vars[i] %in% names(out)) next
      out[[vars[i]]] <- levels(e)
    }
  }
  if (length(out)) out else NULL
}

# Read that order back off the normalized frame's `.label_order` column: for
# each variable, its labels in the position the factor gave them.  A COLUMN,
# not an attribute, because the caller is invited to rework the frame between
# normalize_ard() and widen_ard() and `dplyr::mutate()` -- the natural verb
# for a one-pipe conversion -- rebuilds it and drops attributes.  Reading the
# label as it stands now is also what we want: a caller who indented a level
# to "  Mild" gets "  Mild" in the order "Mild" declared.
.ard_levels_from_order <- function(d) {
  need <- c(".label_order", ".label", "variable")
  if (!all(need %in% names(d))) return(NULL)
  ok <- !is.na(d$.label_order) & !is.na(d$.label)
  if (!any(ok)) return(NULL)
  v   <- as.character(d$variable)[ok]
  lab <- as.character(d$.label)[ok]
  ord <- as.integer(d$.label_order)[ok]
  out <- list()
  for (k in .ard_first_seen(v)) {
    hit <- v == k
    out[[k]] <- unique(lab[hit][order(ord[hit])])
  }
  if (length(out)) out else NULL
}

# TRUE when every non-NA element of a flattened column is numeric-like.
.ard_is_numericish <- function(x) {
  if (is.numeric(x) || is.logical(x)) return(TRUE)
  y <- suppressWarnings(as.numeric(as.character(x)))
  all(is.na(x) | !is.na(y))
}

# `labels` and `levels` are looked up BY NAME, so an unnamed element is not a
# no-op you would notice -- it is a label or an order that silently never
# applies.  The classic way to produce one is the two-parallel-vector idiom,
# `setNames(group_labels, group_vars)`: when `group_vars` is the shorter of the
# two, setNames() gives the extra elements an NA name rather than complaining,
# and that characteristic quietly keeps its raw variable name in the table.
# `labels` recodes a VALUE to the text it prints as.  One dictionary for
# the whole table is the usual thing and stays what it was.  But the same
# value can mean two things on the two axes -- a shift table's "0" is
# "Grade 0" down the side and "Baseline 0" across the top -- so an entry
# whose value is itself a NAMED vector is a dictionary for that COLUMN,
# matched on the output name then the source name:
#
#     labels = list(AGE    = "Age (years)",          # a value, anywhere
#                   BGRADE = c("0" = "Baseline 0"),  # only in BGRADE
#                   WORST  = c("0" = "Grade 0"))     # only in WORST
#
# The two can be mixed because they are told apart by shape, not by a
# switch: a value has text, a column has a dictionary.
.ard_labels_split <- function(labels) {
  if (is.null(labels)) return(NULL)
  if (!is.list(labels)) return(list(flat = labels, scopes = list()))
  scoped <- vapply(labels, function(z)
    !is.null(names(z)) && any(nzchar(names(z))), logical(1L))
  scoped <- scoped & names(labels) != ".default"
  dots <- names(labels) == ".default"
  dflt <- unlist(unname(labels[dots]))
  # A scope named after an analysis variable may carry the variable's own
  # label under its own name -- SEX = c(SEX = "Sex", F = "Female") -- since
  # one key cannot hold both a text and a dictionary: it labels the name
  # wherever it appears, as a flat entry would.  Text only: the order is
  # `levels`' or the data's, never the labels'.
  flat <- c(dflt, unlist(lapply(which(!dots), function(i) {
    k <- names(labels)[i]
    if (!scoped[i]) return(labels[i])
    if (k %in% names(labels[[k]]) && !k %in% names(dflt)) {
      return(stats::setNames(list(unname(labels[[k]][[k]])), k))
    }
    NULL
  })))
  list(flat = flat, scopes = labels[scoped])
}

# TRUE when the label column names a column of a normalized ARD that holds a
# key (a `by` variable, a hierarchy's level): not `.label` or `variable_level`
# (the analysis variable's levels), not the statistic's own columns.  A
# hierarchy's term is a key for the records of the grades below it and the
# analysis variable of the records counted at it, so its entry is for the
# column, not for the records of one analysis variable.  A frame that is not a
# normalized ARD (a label column of the author's own) holds no keys.
.ard_label_is_key <- function(labref, d) {
  if (!length(labref) || !any(c(".kind", ".label") %in% names(d))) return(FALSE)
  ref <- labref[[1]]$ref
  is.character(ref) && length(ref) == 1L && ref %in% names(d) &&
    !ref %in% c(".label", "variable_level", "variable", "context", "stat_name",
                "stat_label", "stat_fmt", "stat", ".kind", ".stat_group")
}

.ard_labels_for <- function(labels, ref = NULL, out = NULL) {
  sp <- .ard_labels_split(labels)
  if (is.null(sp)) return(NULL)
  pick <- function(k) {
    if (is.null(k) || length(k) != 1L || is.na(k)) return(NULL)
    sp$scopes[[k]]
  }
  pick(out) %||% pick(ref) %||% sp$flat
}

# An entry of `labels` named by a row key is matched against that key's
# values.  When it names none of them but names values of ANOTHER key of the
# table, it was aimed at the wrong key (a grade under a hierarchy's level
# key, a SOC under the PT key): say so, with the keys that hold them.  An
# entry that matches nothing anywhere is left alone -- a dictionary kept for
# many tables does not apply to every one.
.ard_label_misaimed <- function(labels, r, long, keys) {
  sp <- .ard_labels_split(labels)$scopes
  k <- c(r$out, r$ref)
  k <- k[!is.na(k) & k %in% names(sp)]
  if (!length(k)) return(invisible(NULL))
  codes <- names(sp[[k[1L]]])
  if (!length(codes) || any(codes %in% as.character(long[[r$out]]))) {
    return(invisible(NULL))
  }
  for (o in setdiff(keys, r$out)) {
    hit <- intersect(codes, as.character(long[[o]]))
    if (length(hit)) {
      .ard_stop(sprintf(paste0(
        "`labels$%s` names %s, which does not occur in '%s'.\n",
        "  It occurs in '%s': an entry of `labels` is matched against the ",
        "values of the key it is named by,\n  so name it `labels$%s`.  ",
        "The keys of this table: %s."),
        k[1L], paste(sQuote(utils::head(hit, 3L)), collapse = ", "), r$out,
        o, o, paste(keys, collapse = ", ")))
    }
  }
  invisible(NULL)
}

.ard_check_named <- function(x, arg) {
  if (is.null(x) || !length(x)) return(invisible(TRUE))
  nms <- names(x)
  if (is.null(nms) || any(is.na(nms)) || !all(nzchar(nms))) {
    bad <- if (is.null(nms)) seq_along(x) else
      which(is.na(nms) | !nzchar(nms))
    .ard_stop(sprintf(
      paste0("`%s` must name every element; element(s) %s have no name.\n",
             "  A `%s` entry is matched by its name, so an unnamed one never ",
             "applies.\n",
             "  With `setNames(labels, vars)`, check that the two vectors are ",
             "the same length."),
      arg, paste(utils::head(bad, 5), collapse = ", "), arg))
  }
  dup <- unique(nms[duplicated(nms)])
  if (length(dup)) {
    .ard_stop(sprintf("`%s` names must be unique; %s is repeated.",
                      arg, paste(sQuote(dup), collapse = ", ")))
  }
  invisible(TRUE)
}

# stable order of first appearance
.ard_first_seen <- function(x) {
  u <- unique(as.character(x))
  u[!is.na(u)]
}

# Build a factor whose levels are `lv` (padding with anything unseen so no
# value is silently dropped).
#
# Plain, not ordered, by default.  `levels =` fixes the DISPLAY order, and
# that is all the caller told us: "N, Mean, SD, Median" is a row order, not a
# magnitude.  An ordered factor would assert `N < Mean`, which is false, and
# nothing downstream reads the ordered class anyway -- `order()` sorts on the
# level codes either way, so the RTF is byte-identical.  The column keys ask
# for `ordered = TRUE` explicitly, but only to sort the column names.
# The column keys (one string per row, the `cols` values pasted together) in
# the order the frame declares: a factor key's levels where there is one,
# first-seen otherwise.  With no factor key at all this IS first-seen, so a
# character key orders exactly as it always did.
.ard_key_order <- function(d, cols, key) {
  fac <- vapply(cols, function(k) is.factor(d[[k]]), logical(1))
  if (!any(fac)) return(.ard_first_seen(key))
  parts <- lapply(cols, function(k) {
    v <- d[[k]]
    if (is.factor(v)) v else factor(as.character(v), .ard_first_seen(v))
  })
  .ard_first_seen(key[do.call(order, c(parts, list(seq_along(key))))])
}

.ard_as_factor <- function(x, lv, ordered = FALSE) {
  x <- as.character(x)
  extra <- setdiff(.ard_first_seen(x), lv)
  factor(x, levels = c(lv, extra), ordered = ordered)
}



# ---------------------------------------------------------------------------
#  What was not used
# ---------------------------------------------------------------------------
#  Every stage here discards ARD rows: the `attributes` and `total_n` rows,
#  the key variables' own tabulations, rows whose column key is missing, and
#  -- the big one -- every statistic no template named.  All of it was silent,
#  and silence is how two real bugs stayed hidden: rows collapsing into each
#  other, and a whole overall block disappearing.  So the discards are tallied
#  and travel with the result on the "ard_ignored" attribute, and `notes`
#  prints a summary.

.ard_tally <- function(x, reason) {
  if (is.null(x) || !nrow(x)) return(NULL)
  v  <- as.character(.ard_unlist_col(x[["variable"]]))
  st <- as.character(.ard_unlist_col(x[["stat_name"]]))
  ct <- as.character(x[["context"]])
  key   <- paste(v, ct, st, sep = "\r")
  cnt   <- table(key)
  first <- !duplicated(key)
  data.frame(variable = v[first], context = ct[first], stat_name = st[first],
             rows = as.integer(cnt[key[first]]), reason = reason,
             stringsAsFactors = FALSE)
}

# The study total the ARD states outright, as ONE number, or NULL.
# Read from the rows normalize_ard() drops so that a header can still
# ask for it.  A total that is not one number is not a study total, and
# guessing which of several it meant is exactly what this refuses to do.
# The study total a normalized frame carries: its attribute, else its
# `.total_n` column (which mutate(), transform() and filter() keep, as they
# do not keep attributes); NULL when it has none.
.ard_total_n_of <- function(d) {
  total <- attr(d, "ard_total_n", exact = TRUE)
  if (is.null(total) && is.data.frame(d) && ".total_n" %in% names(d)) {
    v <- unique(suppressWarnings(as.numeric(d$.total_n)))
    v <- v[!is.na(v)]
    if (length(v) == 1L) total <- v
  }
  total
}

.ard_total_n_value <- function(x) {
  if (is.null(x) || !nrow(x)) return(NULL)
  v <- as.character(.ard_unlist_col(x[["variable"]]))
  st <- as.character(.ard_unlist_col(x[["stat_name"]]))
  keep <- !is.na(v) & v == "..ard_total_n.." &
    !is.na(st) & st == "N"
  if (!any(keep)) return(NULL)
  val <- suppressWarnings(as.numeric(as.character(
    .ard_unlist_col(x[["stat"]])[keep])))
  val <- unique(val[!is.na(val)])
  if (length(val) == 1L) val else NULL
}

.ard_ignored_bind <- function(...) {
  parts <- Filter(function(z) !is.null(z) && nrow(z), list(...))
  if (!length(parts)) return(NULL)
  out <- do.call(rbind, parts)
  rownames(out) <- NULL
  out[order(out$reason, out$context, out$variable, out$stat_name), ,
      drop = FALSE]
}

# One compact line per (context, statistic, reason) -- the per-variable detail
# stays on the attribute, because an adverse-events table has hundreds of
# variables and three reasons.
# Which template produced each cell.  `notes` already says what was NOT
# read; once a chain can carry guards, the other half of the question --
# "of these three, which one did I get?" -- stops being answerable by
# looking at the finished cell, so it has to be reportable too.
.ard_applied_message <- function(long, what) {
  if (is.null(long) || !nrow(long) || !".tpl" %in% names(long)) {
    return(invisible(FALSE))
  }
  keep <- !is.na(long$.tpl)
  if (!any(keep)) return(invisible(FALSE))
  x <- long[keep, , drop = FALSE]
  key <- paste(x$.var, x$.lab, x$.tpl, x$.guard, sep = "
")
  agg <- x[!duplicated(key), c(".var", ".lab", ".tpl", ".guard"), drop = FALSE]
  agg$cells <- as.integer(table(key)[unique(key)])
  agg <- agg[order(agg$.var, -agg$cells), , drop = FALSE]
  message(sprintf("%s: %d template%s produced %s cell%s.", what, nrow(agg),
                  if (nrow(agg) == 1L) "" else "s",
                  format(sum(agg$cells), big.mark = ","),
                  if (sum(agg$cells) == 1L) "" else "s"))
  show <- utils::head(agg, 12L)
  for (i in seq_len(nrow(show))) {
    lab <- if (is.na(show$.lab[i])) "<levels>" else show$.lab[i]
    message(sprintf("  %-12s %-12s %7s  %s%s",
                    show$.var[i], lab, format(show$cells[i], big.mark = ","),
                    show$.tpl[i],
                    if (is.na(show$.guard[i])) ""
                    else paste0("   <- when ", show$.guard[i])))
  }
  if (nrow(agg) > nrow(show)) {
    message(sprintf("  ... and %d more", nrow(agg) - nrow(show)))
  }
  invisible(TRUE)
}

# The values `levels` names that the frame does not have, by key: a column's
# values, an analysis variable's levels (`.label`), the analysis variables
# themselves (`variable`); a value as `labels` prints it counts as there.
# A key the frame has nowhere is not this function's to judge.
.ard_levels_absent_note <- function(d, levels, labels, empty_cols = NULL) {
  out <- character()
  for (k in names(levels)) {
    if (!nzchar(k)) next
    want <- as.character(unlist(levels[[k]], use.names = FALSE))
    # (a name may be both a column -- a key, a stacked layer -- and an
    # analysis variable whose levels are in `.label`: either counts)
    col <- if (k %in% names(d)) as.character(d[[k]])
    lvl <- if (".label" %in% names(d) && k %in% d$variable) as.character(d$.label[d$variable %in% k])
    have <- if (identical(k, "variable")) as.character(d$variable) else c(col, lvl)
    if (!identical(k, "variable") && is.null(col) && is.null(lvl)) next
    # (labels: a list by key, or one named vector of texts for every key)
    lab <- if (is.list(labels)) { if (k %in% names(labels)) labels[[k]] } else labels
    have <- c(have, if (!is.null(lab) && !is.function(lab)) as.character(unlist(lab, use.names = FALSE)))
    miss <- setdiff(want[!is.na(want)], have)
    if (length(miss)) {
      line <- sprintf("  %s: %s", k, paste(encodeString(miss, quote = "\""), collapse = ", "))
      out <- c(out, if (is.null(empty_cols)) line else
        paste(line, if (k %in% empty_cols) "(an empty column)" else "(no row, no page)"))
    }
  }
  # a records plan (`empty_cols` given): a column key's level becomes a
  # column with no record in it (#1204), a row key's makes nothing -- said
  # once, so a misspelt level is seen
  if (length(out) && !is.null(empty_cols)) {
    message(paste(c("table_plan(value = ): `levels` names values no record has:", out),
                  collapse = "\n"))
    return(invisible(out))
  }
  if (length(out)) {
    message(paste(c(
      "widen_ard(): `levels` names values the ARD does not have; they make no row or column:",
      out,
      paste0("  A level shown with no record has to be in the ARD: a factor level (the ",
             "study's code list\n  applied when the ARD is made), which cards counts as 0.")),
          collapse = "\n"))
  }
  invisible(out)
}

.ard_notes_message <- function(ig, what) {
  if (is.null(ig) || !nrow(ig)) return(invisible(FALSE))
  key <- paste(ig$context, ig$stat_name, ig$reason, sep = "\r")
  agg <- ig[!duplicated(key), c("context", "stat_name", "reason"),
            drop = FALSE]
  agg$rows <- as.integer(vapply(split(ig$rows, key)[unique(key)], sum, 0))
  agg <- agg[order(-agg$rows), , drop = FALSE]
  message(sprintf("%s: %s ARD row%s not used.", what,
                  format(sum(ig$rows), big.mark = ","),
                  if (sum(ig$rows) == 1L) " was" else "s were"))
  show <- utils::head(agg, 8L)
  for (i in seq_len(nrow(show))) {
    message(sprintf("  %-14s %-10s %7s  %s",
                    show$context[i], show$stat_name[i],
                    format(show$rows[i], big.mark = ","), show$reason[i]))
  }
  if (nrow(agg) > nrow(show)) {
    message(sprintf("  ... and %d more; see attr(, \"ard_ignored\")",
                    nrow(agg) - nrow(show)))
  }
  message("  (notes = FALSE to silence; attr(, \"ard_ignored\") has the detail)")
  invisible(TRUE)
}

# ============================================================================
#  rounding
# ============================================================================

# The rounding family is the package's one rule (round_num(), option
# `rtfreporter.rounding`); an ARD table does not get a second one.

# Format to `d` significant digits with the caller's rounding family, as
# fmt_signif() prints them: the decimals a significant-digit request
# implies depend on the value, and every one of them is printed, trailing
# zeros included (7.2 to 3 digits is "7.20"; #736).  The same helpers as
# fmt_signif(), so the token and the function never disagree.
.ard_signif_fmt <- function(x, d, round_type = NULL) {
  rnd <- .rounder(round_type)
  dec_fun <- function(v) .signif_decimals(v, d, "signif")
  vapply(x, .fmt_num_one, character(1L),
         dec_fun = dec_fun, rnd = rnd, na = NA_character_, recompute = TRUE,
         USE.NAMES = FALSE)
}


# ============================================================================
#  the {token} mini-language
# ============================================================================
#
#   {mean}            the value cards itself formatted (its fmt_fun output)
#   {mean:.1f}        1 decimal, rounded with `rounding`
#   {p:.1f%}          multiply by 100 first, then 1 decimal
#   {mean:.3s}        3 significant digits
#   {n:d}             integer
#   {n:stat}          the `stat` column, as.character(), untouched
#   {n:stat_fmt}      the `stat_fmt` column, and an error if it is empty
#
# The two specs that name a column are spelled as the ARD spells them, so
# there is no mapping to learn.  A bare {n} is the forgiving one: it prefers
# stat_fmt and falls back to stat, because stat_fmt is optional and an ARD
# built without fmt_fun would otherwise produce nothing at all.
#
# A template that references a statistic the row group does not have yields NA
# for that row, which is what makes a fallback chain work.

.ard_tokens <- function(tpl) {
  m <- gregexpr("[{][^{}]+[}]", tpl)[[1L]]
  if (is.na(m[1L]) || m[1L] < 0L) return(character(0))
  substring(tpl, m, m + attr(m, "match.length") - 1L)
}

.ard_token_parts <- function(tok) {
  inner <- substr(tok, 2L, nchar(tok) - 1L)
  at <- regexpr(":", inner, fixed = TRUE)
  if (at < 0L) return(list(name = inner, spec = ""))
  list(name = substr(inner, 1L, at - 1L),
       spec = substr(inner, at + 1L, nchar(inner)))
}

.ard_format_value <- function(stat, stat_fmt, spec, round_type) {
  # `stat` takes the column as it stands, whether it holds a number or a
  # string: `method` and `alternative` reach a cell the way `n` does.
  if (identical(spec, "stat")) {
    if (is.na(stat)) return(NA_character_)
    return(as.character(stat))
  }
  # `stat_fmt` is a demand, so an empty one with a value beside it is an
  # error rather than a blank cell -- the caller asked for cards' formatting
  # and this ARD has none.
  if (identical(spec, "stat_fmt")) {
    if (is.na(stat_fmt) && !is.na(stat)) {
      .ard_stop(paste0(
        "`{x:stat_fmt}` was asked for, but this ARD has no `stat_fmt` value ",
        "here (`stat` is ", sQuote(as.character(stat)), ").
",
        "  cards writes `stat_fmt` from `fmt_fun`; an ARD built without one ",
        "has nothing to read.
",
        "  Use `{x}` to take whichever is there, or `{x:.1f}` to format ",
        "`stat` yourself."))
    }
    if (is.na(stat_fmt)) return(NA_character_)
    return(as.character(stat_fmt))
  }
  # A bare token prefers cards' formatted value and falls back to the raw
  # one, so a template keeps working against an ARD that carries no fmt_fun.
  if (!nzchar(spec)) {
    if (!is.na(stat_fmt)) return(as.character(stat_fmt))
    if (is.na(stat)) return(NA_character_)
    return(as.character(stat))
  }
  if (spec %in% c("raw", "fmt")) {
    .ard_stop(sprintf(paste0(
      "Format spec '%s' has been renamed: write '%s', which is the ARD ",
      "column it reads."), spec, if (spec == "raw") "stat" else "stat_fmt"))
  }
  pct <- grepl("%$", spec)
  spec <- sub("%$", "", spec)
  x <- suppressWarnings(as.numeric(stat))
  if (is.na(x)) return(NA_character_)
  if (pct) x <- x * 100
  if (grepl("^[.][0-9]+f$", spec)) {
    d <- as.integer(gsub("[.f]", "", spec))
    return(sprintf(paste0("%.", d, "f"), .rounder(round_type)(x, d)))
  }
  if (grepl("^[.][0-9]+s$", spec)) {
    d <- as.integer(gsub("[.s]", "", spec))
    # Significant digits are decimal places once you know the
    # magnitude, so the rounding FAMILY applies to them exactly as it
    # does to `.2f` -- which base signif() cannot honour, being
    # half-to-even always.  fmt_numeric() already works this way; this
    # is the same arithmetic, so the two agree on a half.
    return(.ard_signif_fmt(x, d, round_type))
  }
  if (identical(spec, "d")) {
    return(sprintf("%.0f", .rounder(round_type)(x, 0)))
  }
  .ard_stop(sprintf(paste0("Unknown format spec '%s'. Use .Nf, .Ns, d, ",
                           "stat, stat_fmt, or a %s suffix."), spec, "%"))
}

# Resolve one template against one group of ARD rows.  A token naming a
# statistic the group does not carry makes the whole template fail, which is
# what lets a chain of templates fall through to the next one.
.ard_fill <- function(tpl, stat_name, stat, stat_fmt, round_type) {
  toks <- .ard_tokens(tpl)
  if (!length(toks)) return(tpl)
  out <- tpl
  for (i in seq_along(toks)) {
    p <- .ard_token_parts(toks[i])
    spec <- p$spec
    j <- match(p$name, stat_name)
    if (is.na(j)) return(NA_character_)
    v <- .ard_format_value(stat[j], stat_fmt[j], spec, round_type)
    if (is.na(v)) return(NA_character_)
    out <- sub(toks[i], v, out, fixed = TRUE)
  }
  out
}

# One element of a fallback chain: a bare template, or `condition ~ template`.
# The condition is kept unevaluated, together with the formula's own
# environment, so a guard may name the caller's variables as well as the
# record's.
.ard_chain_el <- function(x, one_sided = FALSE) {
  if (inherits(x, "formula")) {
    if (length(x) != 3L && !one_sided) {
      .ard_stop(paste0("A `cells` guard needs both sides: ",
                       "`condition ~ template`. This one has only a right."))
    }
    e <- environment(x)
    if (is.null(e)) e <- baseenv()
    # `~ "..."` in a label is the unconditional element of the chain: there is
    # no bare-string spelling for it there, because a bare string is a column
    # name.
    if (length(x) == 2L) {
      tpl <- tryCatch(eval(x[[2L]], e), error = function(err) NULL)
      if (!is.character(tpl) || length(tpl) != 1L) {
        .ard_stop("A one-sided `~` must hold one template string.")
      }
      return(list(cond = NULL, env = e, tpl = tpl))
    }
    tpl <- tryCatch(eval(x[[3L]], e), error = function(err) NULL)
    if (!is.character(tpl) || length(tpl) != 1L) {
      .ard_stop(paste0("The right of a `cells` guard must be one template ",
                       "string, e.g. `n == 0 ~ \"0\"`."))
    }
    return(list(cond = x[[2L]], env = e, tpl = tpl))
  }
  list(cond = NULL, env = NULL, tpl = as.character(x))
}

# What a chain is, said when one of its elements is not (#1129).
.ard_chain_hint <- paste0(
  "A cell template is one text or a guard, not a list inside the chain. ",
  "A chain of them is one list or c(): c(n == 0 ~ \"0\", \"{n} ({p:.1f%})\").")

# A chain is whatever c() or list() produced: strings, guards, or both.
.ard_chain <- function(x, one_sided = FALSE) {
  # one guard written bare (`n > 0 ~ "tpl"`, not inside c()) is a chain of
  # one: as.list() would split the formula into its parts (#549)
  if (inherits(x, "formula")) x <- list(x)
  x <- as.list(x)
  # The type rule of a cell chain (#1129): each element is one text or one
  # guard.  A list, or a value whose length is not 1, would otherwise reach
  # the cell through as.character() -- "list(...)" printed in the RTF.  Only
  # the type and the length are looked at.  A label chain (one-sided) keeps
  # its plain strings as column names and is not checked here.
  if (!one_sided) {
    for (i in seq_along(x)) {
      e <- x[[i]]
      if (inherits(e, "formula")) next
      if (is.list(e) || length(e) != 1L) {
        what <- if (is.list(e)) "a list"
                else sprintf("a value of length %d", length(e))
        .ard_stop(sprintf("Element %d of a cell template chain is %s.\n  %s",
                          i, what, .ard_chain_hint))
      }
    }
  }
  lapply(x, .ard_chain_el, one_sided = one_sided)
}

# The records `i` of a long frame's columns (`cols`, as.list() of it): what
# `d[i, , drop = FALSE]` holds, without building a data frame a row or a
# cell (#1274).  The readers of a record below take either.
.ard_records <- function(cols, i) {
  lapply(cols, function(v) {
    if (length(dim(v)) == 2L) v[i, , drop = FALSE] else v[i]
  })
}

# A `rows` template for every record of the columns `rec`: what
# .ard_label_text() makes of one record at a time.  A template without a
# condition that names plain columns only is filled from those whole columns;
# any other one (a condition is the caller's own R, and a statistic's name is
# one record's) is read record by record.
.ard_row_texts <- function(chain, rec, n) {
  el <- chain[[1L]]
  if (is.null(el$cond)) {
    tokens <- .ard_tokens(el$tpl)
    names_of <- substr(tokens, 2L, nchar(tokens) - 1L)
    plain <- vapply(names_of, function(nm) {
      v <- rec[[nm, exact = TRUE]]
      !nm %in% .ard_guard_skip && is.null(dim(v)) &&
        (is.factor(v) || (is.atomic(v) && !is.null(v) && !is.object(v)))
    }, NA)
    if (all(plain)) {
      out <- rep(el$tpl, n)
      for (i in seq_along(tokens)) {
        value <- as.character(rec[[names_of[i], exact = TRUE]])
        out <- vapply(seq_len(n), function(j)
          sub(tokens[i], value[j], out[j], fixed = TRUE), "")
      }
      return(out)
    }
  }
  vapply(seq_len(n), function(j)
    .ard_label_text(chain, .ard_records(rec, j), rec$.label[j]), "")
}

# widen_ard()'s long frame, one row a line of a cell, built once from the
# pieces of all the records; `rec` is the columns of the long ARD.  The row
# keys are read from each piece's first record.
.ard_long_of <- function(pieces, rec, rowrefs) {
  all_of <- function(name) unlist(lapply(pieces, `[[`, name))
  first <- all_of("first")
  dep <- all_of("dep")
  long <- data.frame(
    .lab = all_of("lab"), .col = all_of("col"), .valn = all_of("valn"),
    .valc = unname(all_of("valc")), .tpl = unname(all_of("tpl")),
    .guard = unname(all_of("guard")),
    .depth = if (".depth" %in% names(rec)) rec$.depth[dep] else
      rep(1L, length(dep)),
    .overall = if (".overall" %in% names(rec)) rec$.overall[dep] else
      rep(FALSE, length(dep)),
    .var = rec$variable[first], stringsAsFactors = FALSE)
  for (r in rowrefs) long[[r$out]] <- as.character(rec[[r$ref]][first])
  long
}

# What a guard sees: every statistic of the record by name, plus the record's
# own columns -- the keys, `.label`, `.depth`, `.kind`, `variable`.  A guard
# naming something absent, or erroring, is FALSE and the chain moves on, which
# is the same rule as "a token of this template has no value".  That is why
# guards need no new concept: they are one more way for an element not to
# apply.
.ard_guard_skip <- c("stat", "stat_name", "stat_label", "stat_fmt", "fmt_fun",
                     "warning", "error")

.ard_guard_data <- function(s) {
  out <- as.list(stats::setNames(s$stat, s$stat_name))
  for (cn in setdiff(names(s), .ard_guard_skip)) {
    v <- s[[cn]]
    if (is.list(v)) next
    out[[cn]] <- v[[1L]]
  }
  out
}

.ard_guard_ok <- function(el, gd) {
  if (is.null(el$cond)) return(TRUE)
  isTRUE(tryCatch(all(eval(el$cond, gd, el$env)), error = function(e) FALSE))
}

# Walk a chain: the first element whose guard holds and whose template
# resolves wins.  The winner's own text comes back with the value, because
# "which of these three did I get?" is the question a guarded chain invites
# and the finished cell cannot answer it.
.ard_chain_pick <- function(chain, s, round_type) {
  gd <- NULL
  for (el in chain) {
    if (!is.null(el$cond)) {
      if (is.null(gd)) gd <- .ard_guard_data(s)
      if (!.ard_guard_ok(el, gd)) next
    }
    v <- .ard_fill(el$tpl, s$stat_name, s$stat, s$stat_fmt, round_type)
    if (!is.na(v)) {
      return(list(v = v, tpl = el$tpl,
                  guard = if (is.null(el$cond)) NA_character_
                          else paste(deparse(el$cond), collapse = " ")))
    }
  }
  list(v = NA_character_, tpl = NA_character_, guard = NA_character_)
}

.ard_chain_value <- function(chain, s, round_type) {
  .ard_chain_pick(chain, s, round_type)$v
}

# The stub's own small language.  `cells` has had guarded templates since
# the overall-response table needed a cell to depend on a value; the stub had
# nothing, so "indent the severities under Any" was done by rewriting `.label`
# with paste0(), which is string surgery on a column that means something and
# which doubles its own indent if it runs twice.  A label template reads the
# record's columns, plus `.label` bound to the label this row would otherwise
# carry, so the rule is a declaration instead.
.ard_label_text <- function(chain, s, lab) {
  gd <- .ard_guard_data(s)
  gd[[".label"]] <- lab
  for (el in chain) {
    if (!is.null(el$cond)) {
      ok <- isTRUE(tryCatch(all(eval(el$cond, gd, el$env)),
                            error = function(e) FALSE))
      if (!ok) next
    }
    out <- el$tpl
    for (tk in .ard_tokens(el$tpl)) {
      nm <- gsub("^[{]|[}]$", "", tk)
      v <- gd[[nm]]
      if (is.null(v)) return(NA_character_)
      out <- sub(tk, as.character(v)[1L], out, fixed = TRUE)
    }
    return(out)
  }
  NA_character_
}

# A `cells` entry is one of
#   "n ({p})"                      one row, label taken from `label`
#   c("a", "b")                    one row, first template that resolves wins
#   c(n == 0 ~ "0", "{n} ({p})")   the same chain, its first element guarded
#   c("Mean (SD)" = "...", ...)    one row per element, label = the name
#   cell_rows("1" = c(...), ...)   the same, each element a chain of its own
# Returns list(labels = <chr|NULL>, chains = <list of chains>).
.ard_cell_entry <- function(entry) {
  if (is.null(entry)) return(NULL)
  if (inherits(entry, "cell_rows")) {
    return(list(labels = names(entry),
                chains = lapply(unclass(entry), .ard_chain)))
  }
  nms <- names(entry)
  if (is.null(nms) || !any(nzchar(nms))) {
    return(list(labels = NULL, chains = list(.ard_chain(entry))))
  }
  list(labels = nms,
       chains = lapply(seq_along(entry), function(i) .ard_chain(entry[[i]])))
}

# ---------------------------------------------------------------------------
#  Classifying a summary WITHOUT trusting the `context` string
# ---------------------------------------------------------------------------
#  `context` is a cards implementation detail and it moves: ard_continuous()
#  stamps "continuous" but the 0.9 rename, ard_summary(), stamps "summary";
#  ard_categorical() stamps "categorical" but ard_tabulate() stamps "tabulate".
#  Keying `cells` on it alone therefore ties a script to one cards generation,
#  and silently produces no cells at all against another.
#
#  So each summary is *also* classified from what its rows actually contain --
#  `.kind`, which is "categorical" when the summary has levels to enumerate
#  (any non-missing `variable_level`: a factor, a dichotomous value of
#  interest, a hierarchy term) and "continuous" when it does not (one row per
#  statistic of one numeric variable).  That reading is structural, so it holds
#  across every cards version, past and future.
#
#  A summary is one variable under one `context`, not the variable alone: the
#  same variable may be summarised AND tabulated in one ARD (a visit count,
#  a score), and asking "does the variable have levels" once would call its
#  mean and SD rows categorical as well.  The context string is used only to
#  tell the summaries apart -- never read for what it says.
#
#  `cells` is then matched in this order:
#     1. the analysis variable's own name
#     2. `context` -- with the known spellings treated as equivalent
#     3. `.kind`   -- likewise
#     4. "default"
#  Step 2 keeps a context-specific entry (cardx's "proportion_ci", "survival",
#  "stats_t_test", ...) winning where the caller wrote one; step 3 is what
#  makes `continuous` / `categorical` keep working when cards renames a verb
#  again.
.ard_kind <- function(d) {
  if (!nrow(d)) return(character(0))
  ctx <- if ("context" %in% names(d)) as.character(d$context)
         else rep(NA_character_, nrow(d))
  v <- paste(as.character(d$variable), ctx, sep = "\r")
  has_lv <- tapply(!is.na(d$variable_level), v, any)
  out <- ifelse(as.logical(has_lv[v]), "categorical", "continuous")
  out[is.na(out)] <- "continuous"
  unname(out)
}

# The spellings cards has used for the same idea, in both directions.  A name
# it has never used is returned unchanged.
.ard_context_aliases <- function(x) {
  switch(x,
         summary     = ,
         continuous  = c("continuous", "summary"),
         tabulate    = ,
         categorical = c("categorical", "tabulate"),
         x)
}

# Why no cell was produced.  The bare "no cell matched" that this replaces was
# useless: the two causes look identical from the outside, and the commonest
# one -- a `cells` list keyed on `continuous` / `categorical` against an ARD
# built with cards 0.9's ard_summary() / ard_tabulate() -- is invisible unless
# the message says which contexts the ARD actually carries.
.ard_no_cell_message <- function(d, cells, stats) {
  ctx  <- .ard_first_seen(d$context)
  vars <- .ard_first_seen(d$variable)
  keys <- if (is.character(cells) && is.null(names(cells))) character(0)
          else names(cells)
  msg <- c(
    "No cell was produced, so there is nothing to widen.",
    sprintf("  `cells` is keyed on : %s",
            if (!length(keys)) "(one template for everything)"
            else paste(sQuote(keys), collapse = ", ")),
    sprintf("  ARD contexts        : %s",
            if (!length(ctx)) "(none -- every row was filtered out)"
            else paste(sQuote(ctx), collapse = ", ")),
    sprintf("  ARD variables       : %s",
            paste(sQuote(utils::head(vars, 8)), collapse = ", ")),
    sprintf("  structural kinds    : %s",
            if (!".kind" %in% names(d)) "(not computed)"
            else paste(sQuote(.ard_first_seen(d$.kind)), collapse = ", ")))
  if (!nrow(d)) {
    msg <- c(msg,
      "Every row was dropped before the cells were built: check `cols` (a key",
      "whose value is missing on every row removes the row).")
  } else if (length(keys)) {
    kinds <- if (".kind" %in% names(d)) .ard_first_seen(d$.kind) else character(0)
    msg <- c(msg,
      "None of the `cells` names matched. A name is matched against the",
      "analysis variable, then the context, then the structural kind",
      "('continuous' / 'categorical', read from the rows rather than from the",
      "context string), then 'default'.  Use one of the names listed above,",
      sprintf("one of %s, or add a `default` entry.",
              if (!length(kinds)) "'continuous' / 'categorical'"
              else paste(sQuote(kinds), collapse = " / ")))
  }
  paste(msg, collapse = "\n")
}

# The label column's level order, assembled variable by variable: an explicit
# `levels[[<variable>]]` where the caller gave one, else the row names of that
# variable's `cells` entry (the `Mean (SD)` / `Min, Max` lines), else its labels
# as first seen.  Rows are sorted by the row keys before the label, so a
# variable's labels only ever compete with labels of the same variable and one
# concatenated order serves them all -- except that a label two variables
# share ("Unknown") is one factor level, so it can sit in only one place.
# The order of each variable is therefore kept, as attribute `by_var`, for
# the rows to be placed by (see `.lab_pos` in widen_ard()).
.ard_label_order <- function(d, cells, levels) {
  vars <- .ard_first_seen(d$variable)
  out <- character(0)
  by_var <- list()
  for (v in vars) {
    lv <- if (is.null(levels)) NULL else levels[[v]]
    if (is.null(lv)) {
      sub   <- d[d$variable == v, , drop = FALSE]
      if (!nrow(sub)) next
      entry <- .ard_lookup_cells(
        cells, v, sub$context[1L],
        if (".kind" %in% names(sub)) sub$.kind[1L] else NA_character_)
      seen <- .ard_first_seen(sub$.label)
      # an unnamed line of a named recipe is labelled from `label`: there,
      # the levels as first seen
      lv <- if (!is.null(entry) && !is.null(entry$labels))
              unlist(lapply(entry$labels, function(l) if (nzchar(l)) l else seen))
            else seen
    }
    out <- c(out, lv)
    by_var[[v]] <- as.character(lv)
  }
  out <- unique(as.character(out))
  attr(out, "by_var") <- by_var
  out
}

# A `cells` that is not a list is ONE entry, used for everything; its names, if
# any, are row labels.  A `cells` that IS a list is a map keyed by variable /
# context / kind / "default", and each of its elements is such an entry.  The
# two cannot be told apart by looking for names -- `c("Mean (SD)" = ...)` is a
# named vector meaning two rows -- so the container type decides.
# The message for a row identity that does not separate two summaries.  It has
# to name both source variables and both values, because the symptom the caller
# sees otherwise -- a table with a quarter of the expected rows, carrying the
# last variable's numbers -- says nothing about where the numbers went.
.ard_clash_message <- function(clash, long, base, ri, ci, id_cols) {
  k    <- clash$k
  prev <- clash$prev
  old  <- clash$old
  new  <- clash$new
  where <- paste(vapply(id_cols, function(cn)
    sprintf("%s = %s", cn, sQuote(as.character(base[[cn]][ri[k]]))), ""),
    collapse = ", ")
  vars <- unique(c(long$.var[prev], long$.var[k]))
  paste(c(
    "Two different values landed in the same cell, so these rows are not",
    "telling themselves apart.",
    sprintf("  cell        : %s, column %s", where, sQuote(long$.col[k])),
    sprintf("  first value : %s   (from %s)", sQuote(as.character(old)),
            sQuote(long$.var[prev])),
    sprintf("  second value: %s   (from %s)", sQuote(as.character(new)),
            sQuote(long$.var[k])),
    "A row is identified by the `rows` keys plus the label.  Here that is not",
    sprintf("enough: %s produce the same label.",
            paste(sQuote(vars), collapse = " and ")),
    "Add the key that separates them -- for a flat summary that is the analysis",
    "variable itself, `rows = c(group = \"variable\")`."),
    collapse = "\n")
}

# A records plan (table_plan(value = )): one cell, one record.  Two records
# of one key and column with different values would otherwise print the
# first and drop the other without a word (#835).  The same value stated
# twice is one value and passes.  Only a records plan is checked: an ARD
# read by a position (`group1_level` over stacked blocks) can land two
# statistics in one cell too, and those plans are left as they were.
.ard_check_one_value <- function(s, chain, rowrefs, key_vals, ckey) {
  sn <- as.character(s$stat_name)
  if (!anyDuplicated(sn)) return(invisible())
  read <- unique(unlist(lapply(chain, function(el)
    vapply(.ard_tokens(el$tpl), function(z) .ard_token_parts(z)$name, ""))))
  st <- if (is.list(s$stat)) {
    vapply(s$stat, function(e) paste(as.character(unlist(e)), collapse = " "), "")
  } else as.character(s$stat)
  for (nm in unique(sn[duplicated(sn) & sn %in% read])) {
    v <- unique(st[sn == nm])
    if (length(v) < 2L) next
    keys <- paste(vapply(seq_along(rowrefs), function(i)
      sprintf("%s = %s", rowrefs[[i]]$out,
              sQuote(as.character(key_vals[[i]] %||% NA))), ""),
      collapse = ", ")
    .ard_stop(paste0(
      "Two rows reach one cell with different values of ", sQuote(nm),
      ", and a cell prints one:\n",
      "  cell  : ", if (nzchar(keys)) paste0(keys, ", "), "column ",
      sQuote(ckey), "\n",
      "  values: ", paste(sQuote(utils::head(v, 3L)), collapse = ", "), "\n",
      "  table_plan(value = ): these are two records of one key and ",
      "column.\n  Add the key that tells them apart to `rows` ",
      "or `cols`, or keep one record per cell first."))
  }
  invisible()
}

# widen_ard(): a cell reached by two records of different values is printed
# from the FIRST one, and the others used to be dropped without a word -- the
# ARD has a key (a SITE beside `cols = "TRT"`) that neither `cols` nor `rows`
# names.  Said here as a warning (not an error: a plan that reads a position
# over stacked blocks lands several statistics in one cell on purpose, and
# those are quiet below).  A records plan stops instead, in
# .ard_check_one_value().  Returns NULL, or what was lost: the statistic, its
# values as the template prints them (first = the one kept), the ARD columns
# that tell the records apart (`skip` = those the table already uses).
.ard_lost_values <- function(s, tpl, skip, round_type) {
  if (is.na(tpl) || length(s$stat_name) < 2L) return(NULL)
  sn <- as.character(s$stat_name)
  # (every statistic once -- nearly every cell: none can be lost)
  if (!anyDuplicated(sn)) return(NULL)
  for (tk in .ard_tokens(tpl)) {
    p <- .ard_token_parts(tk)
    j <- which(sn == p$name)
    if (length(j) < 2L) next
    vals <- vapply(j, function(i) tryCatch(
      .ard_format_value(s$stat[i], s$stat_fmt[i], p$spec, round_type),
      error = function(e) NA_character_), "")
    uv <- unique(vals[!is.na(vals)])
    if (length(uv) < 2L) next
    cand <- setdiff(names(s), c(skip, "stat_name", "stat", "stat_fmt",
                                "stat_label", "fmt_fun", "fmt_fn", "warning",
                                "error", "context", ".label"))
    cand <- cand[!startsWith(cand, ".")]
    keys <- cand[vapply(cand, function(k) {
      v <- s[[k]][j]
      !is.list(v) && length(unique(as.character(v))) > 1L
    }, NA)]
    return(list(stat = p$name, values = uv, keys = keys))
  }
  NULL
}

# True when `rows` or `cols` reads a POSITION (groupN / groupN_level) in a way that is
# already said or deliberate: the level of a position holding several
# variables (.ard_warn_positional() warns), or the name column of a position
# (reading it with its name is quiet, test-ard-tables.R).  Values met there
# are the plan reading the ARD by position, not values lost.
.ard_reads_position <- function(refs, d) {
  if (any(grepl("^group[0-9]+$", refs))) return(TRUE)
  for (ref in unique(refs)) {
    if (!grepl("^group[0-9]+_level$", ref)) next
    g <- sub("_level$", "", ref)
    if (g %in% names(d) && length(.ard_first_seen(d[[g]])) >= 2L) return(TRUE)
  }
  FALSE
}

.ard_lost_warning <- function(lost) {
  n <- length(lost)
  show <- utils::head(lost, 3L)
  lines <- vapply(show, function(z) paste0(
    "  cell   : ", if (nzchar(z$cell)) paste0(z$cell, ", "), "column ",
    sQuote(z$col), "\n",
    "  values : ", paste(sQuote(utils::head(z$values, 4L)), collapse = ", "),
    "  (", sQuote(z$stat), "; the first is printed)\n",
    "  keys the records differ in, named in neither `rows` nor `cols`: ",
    if (length(z$keys)) paste(sQuote(z$keys), collapse = ", ") else
      "(none found)"), "")
  paste0(
    "widen_ard(): ", n, if (n == 1L) " cell is" else " cells are",
    " reached by records of different values, and a cell prints one, so ",
    "the others are dropped:\n",
    paste(lines, collapse = "\n"),
    if (n > length(show)) sprintf("\n  ... and %d more cell(s)", n - length(show)),
    "\nAdd the key that tells the records apart to `rows` (or `cols`), or ",
    "filter the ARD to one record per cell first.")
}

.ard_lookup_cells <- function(cells, variable, context, kind = NA_character_,
                              group = NA_character_, whole = FALSE) {
  # A list is a map only when its elements are NAMED: `c()` over guards
  # returns an unnamed list, and that is one chain, not a map.
  if (inherits(cells, "cell_rows")) return(.ard_cell_entry(cells))
  if (!is.list(cells) || !any(nzchar(names(cells) %||% ""))) {
    return(.ard_cell_entry(cells))
  }
  # A record split by plan_stat_groups() is its group's (after its own
  # variable); a record that went whole to `.others` is its context's
  # first, its group only after them.
  # (the plan writes a split record's entry, its digits filled in, under
  # the variable, context and group together: .ard_group_key())
  keys <- c(if (!is.na(group)) .ard_group_key(variable, context, group),
            .ard_summary_key(variable, context), variable,
            if (!is.na(group) && !whole) group)
  if (!is.na(context)) keys <- c(keys, .ard_context_aliases(context))
  if (!is.na(kind))    keys <- c(keys, .ard_context_aliases(kind))
  if (!is.na(group) && whole) keys <- c(keys, group)
  for (k in c(unique(keys), "default")) {
    if (!is.na(k) && k %in% names(cells) && !is.null(cells[[k]])) {
      return(.ard_cell_entry(cells[[k]]))
    }
  }
  NULL
}

# `stat_groups` (plan_stat_groups()): a named list, a group's name and the
# statistics in it, as a vector statistic -> group.  A statistic in two
# groups, an unnamed group or an empty one is said, not guessed.
.ard_stat_groups <- function(x) {
  if (!is.list(x) && !is.character(x)) {
    .ard_stop("`stat_groups` is a named list: a group's name and its statistics, `n = \"N\"`.")
  }
  x <- as.list(x)
  # `.variables` / `.others` are options, not groups
  x <- x[!startsWith(names(x) %||% rep("", length(x)), ".")]
  nm <- names(x) %||% rep("", length(x))
  if (!length(x) || any(!nzchar(nm)) || anyDuplicated(nm)) {
    .ard_stop(paste0("`stat_groups`: every group has a name of its own ",
                     "(`n = \"N\", orr_ci = c(\"n\", \"estimate\")`)."))
  }
  st <- lapply(x, function(v) as.character(unlist(v, use.names = FALSE)))
  empty <- nm[lengths(st) == 0L]
  if (length(empty)) {
    .ard_stop(sprintf("`stat_groups`: %s names no statistic.", paste(sQuote(empty), collapse = ", ")))
  }
  all <- unlist(st, use.names = FALSE)
  twice <- unique(all[duplicated(all)])
  if (length(twice)) {
    .ard_stop(sprintf("`stat_groups`: %s is in two groups; a statistic is in one.",
                      paste(sQuote(twice), collapse = ", ")))
  }
  stats::setNames(rep(nm, lengths(st)), all)
}

# `.variables`: the variables whose records are split into the groups (NULL:
# all); `.others`: the group the other variables' records go to whole, with
# every statistic (NULL: none, they keep no group) -- a DM-type block beside
# an ORR split into N and its rate.
.ard_stat_groups_opts <- function(x) {
  x <- as.list(x)
  groups <- names(x)[!startsWith(names(x) %||% "", ".")]
  vars <- x[[".variables"]]
  others <- x[[".others"]]
  if (!is.null(vars) && (!is.character(vars) || !length(vars) || anyNA(vars))) {
    .ard_stop("`stat_groups`: `.variables` names the variables split into the groups: \"RESP\".")
  }
  if (!is.null(others) && (!is.character(others) || length(others) != 1L ||
                           !others %in% groups)) {
    .ard_stop(sprintf(paste0(
      "`stat_groups`: `.others` is one of the groups (%s), where the other ",
      "variables' records go whole."), paste(sQuote(groups), collapse = ", ")))
  }
  if (!is.null(others) && is.null(vars)) {
    .ard_stop("`stat_groups`: `.others` needs `.variables` (which variables are split).")
  }
  list(variables = vars, others = others)
}

# The key of one summary -- a variable under one context -- in a cells map.
# Written only by the plan, when one variable is two summaries that need two
# recipes; the carriage return keeps it from ever meeting a name somebody
# typed.
.ard_summary_key <- function(variable, context) {
  if (is.na(variable) || is.na(context)) return(NA_character_)
  paste(variable, context, sep = "\r")
}

# The key of one split record's entry -- a variable under one context, in
# one group of plan_stat_groups().  Written only by the plan; two carriage
# returns keep it apart from a summary key and from any typed name.
.ard_group_key <- function(variable, context, group) {
  if (is.na(variable) || is.na(group)) return(NA_character_)
  paste(variable, if (is.na(context)) "" else context, group, sep = "\r\r")
}


# ============================================================================
#  list_ard_keys()
# ============================================================================

#' What is actually inside an ARD
#'
#' Returns the structural facts you need in order to
#' call [normalize_ard()] and [widen_ard()]: the grouping-variable names
#' that appear in the `group1..groupN` columns, the analysis variables, the
#' `context` values and the statistics each context carries.  All of it is read from the tibble's
#' rows -- never from the object's attributes.
#'
#' @param x A cards/cardx ARD (any data frame with the ARD columns).
#'
#' @return A list of class `"rtfreporter_ard_keys"` with elements `keys`,
#'   `variables`, `contexts`, `kinds` (the structural kinds, a data frame of
#'   variable / kind / context, or `NULL` when the ARD cannot be normalised)
#'   and `stats` (a data frame of context / stat_name / stat_label).  Its
#'   print method shows them, so typing the call prints them and assigning
#'   the result prints nothing.
#'
#' @examples
#' if (requireNamespace("cards", quietly = TRUE)) {
#'   ard <- cards::ard_stack(
#'     cards::ADSL, .by = ARM,
#'     cards::ard_summary(variables = AGE),
#'     cards::ard_tabulate(variables = SEX))
#'   list_ard_keys(ard)            # prints the keys, variables and statistics
#'   keys <- list_ard_keys(ard)    # prints nothing
#'   keys$keys
#' }
#'
#' @seealso [normalize_ard()], [widen_ard()], `plan_template(form = "widen")`
#' @export
list_ard_keys <- function(x) {
  ard <- x
  d <- as.data.frame(ard, stringsAsFactors = FALSE)
  gcols <- grep("^group[0-9]+$", names(d), value = TRUE)
  keys <- unique(unlist(lapply(gcols, function(g) .ard_first_seen(d[[g]]))))
  vars <- .ard_first_seen(.ard_unlist_col(d$variable))
  ctx  <- .ard_first_seen(d$context)
  sn   <- .ard_unlist_col(d$stat_name)
  sl   <- .ard_unlist_col(d$stat_label)
  stats <- unique(data.frame(context = as.character(d$context),
                             stat_name = as.character(sn),
                             stat_label = as.character(sl),
                             stringsAsFactors = FALSE))
  stats <- stats[order(stats$context), , drop = FALSE]
  rownames(stats) <- NULL

  # The structural classification -- what `cells` should normally be keyed on,
  # because unlike `context` it does not move when cards renames a verb.
  norm  <- try(normalize_ard(ard, drop_key_variables = FALSE), silent = TRUE)
  kinds <- NULL
  if (!inherits(norm, "try-error")) {
    kinds <- unique(data.frame(variable = as.character(norm$variable),
                               kind     = as.character(norm$.kind),
                               context  = as.character(norm$context),
                               stringsAsFactors = FALSE))
    kinds <- kinds[!duplicated(kinds$variable), , drop = FALSE]
    rownames(kinds) <- NULL
  }

  structure(list(keys = keys, variables = vars, contexts = ctx,
                 kinds = kinds, stats = stats),
            class = "rtfreporter_ard_keys")
}

#' @export
print.rtfreporter_ard_keys <- function(x, ...) {
  cat("ARD keys (group1..groupN values) :", paste(x$keys, collapse = ", "), "\n")
  cat("Analysis variables               :", paste(x$variables, collapse = ", "), "\n")
  cat("Contexts (cards-version specific):", paste(x$contexts, collapse = ", "), "\n")
  if (!is.null(x$kinds)) {
    cat("Structural kinds (stable)        :",
        paste(.ard_first_seen(x$kinds$kind), collapse = ", "), "\n")
    cat("\nPer variable -- key `cells` on `kind` unless you need the context:\n")
    print(x$kinds, row.names = FALSE)
  }
  cat("\nStatistics per context:\n")
  print(x$stats, row.names = FALSE)
  invisible(x)
}


# ============================================================================
#  overall_row()
# ============================================================================

#' Where the table's overall row comes from
#'
#' An adverse-events table opens with a "subjects with at least one event"
#' row, and where that row lives in the ARD depends on how the ARD was built.
#' `cards::ard_stack_hierarchical(over_variables = TRUE)` writes it as rows
#' whose variable is the sentinel `..ard_hierarchical_overall..`.  Build the
#' same table by summarising each level separately and binding the results,
#' and there is no sentinel: the overall block counts the **treatment itself**,
#' so the arm sits in `variable` / `variable_level` with no grouping pair at
#' all.  The two are indistinguishable from the shape of the ARD, so which one
#' this is has to be said.
#'
#' @param label Text for the overall row, e.g. `"Any TEAE"`.  It is written
#'   into the first `hierarchy` column, so the row sits at the top level
#'   beside the other outermost rows.
#' @param from The analysis variable that block summarised -- the treatment
#'   variable, usually.  `NULL` (default) means the cards sentinel.
#'
#' @return An object of class `overall_row`, for [normalize_ard()]'s
#'   `overall` argument.  That argument also takes a bare string, which is
#'   `overall_row(label)`.
#'
#' @examples
#' overall_row("Any TEAE")                      # the cards sentinel rows
#' overall_row("Any TEAE", from = "TRT01P")     # a separately-built block
#' @seealso [normalize_ard()], [widen_ard()]
#' @export
overall_row <- function(label, from = NULL) {
  if (missing(label) || !is.character(label) || length(label) != 1L || is.na(label)) {
    .ard_stop("`label` is required: one string for the overall row.")
  }
  structure(list(label = label, from = as.character(from)),
            class = "overall_row")
}

# `overall` as given -- NULL, a bare string, or overall_row() -- as one list.
.ard_overall_spec <- function(x) {
  if (is.null(x)) return(list(label = NULL, from = character(0)))
  if (inherits(x, "overall_row")) return(x)
  if (is.character(x) && length(x) == 1L) {
    return(list(label = x, from = character(0)))
  }
  .ard_stop(paste0("`overall` must be a single string or overall_row(); see ",
                   "?overall_row."))
}


# ============================================================================
#  cell_rows()
# ============================================================================

#' Several rows in one cell recipe, each with its own fallback chain
#'
#' `cells` already reads three containers: one template is one row, a *named*
#' character vector is one row per element, and a `list()` is a map looked up
#' by analysis variable.  The one shape those cannot spell is a **named row
#' whose value is itself a chain** -- `c("1" = c(a, b))` is flattened by `c()`
#' before `widen_ard()` ever sees it.  `cell_rows()` is that shape, and only
#' that shape.
#'
#' Each argument is one output row: its name is the row label, its value is a
#' template, a chain of templates, or a chain with guards.  Reading a recipe
#' then goes `list()` for *which variable*, `cell_rows()` for *which row*,
#' `c()` for *which template to try first*.
#'
#' @param ... One argument per output row.  Names become row labels; an
#'   unnamed argument takes its label from `label`, as a bare template does.
#'   On a variable with several levels (a categorical summary) an unnamed
#'   argument gives one row per level, as a bare template does; a named one
#'   stops with an error naming the variable, because one named row cannot
#'   hold every level (put the level in `rows` instead).
#'
#' @return An object of class `cell_rows`, for `cells` in [widen_ard()].
#'
#' @examples
#' # an estimate line and a confidence-interval line, the first guarded so a
#' # count of zero prints as "0" rather than "0 (0.0)"
#' cell_rows(
#'   "1" = c(n == 0 ~ "0", "{n:.0f} ({estimate:.1f%})"),
#'   "2" = "{conf.low:.1f%}, {conf.high:.1f%}")
#' @seealso [widen_ard()], [ard-tables]
#' @export
cell_rows <- function(...) {
  x <- list(...)
  if (!length(x)) .ard_stop("`cell_rows()` needs at least one row.")
  nms <- names(x)
  if (is.null(nms)) nms <- rep("", length(x))
  structure(stats::setNames(x, nms), class = "cell_rows")
}

#' @export
print.cell_rows <- function(x, ...) {
  cat("<cell_rows>", length(x), "row(s)
")
  nms <- names(x)
  for (i in seq_along(x)) {
    lab <- if (nzchar(nms[i])) nms[i] else "(from `label`)"
    tpl <- vapply(.ard_chain(x[[i]]), function(el)
      if (is.null(el$cond)) el$tpl
      else paste(deparse(el$cond), "~", encodeString(el$tpl, quote = "\"")),
      "")
    cat(sprintf("  %-14s %s
", lab, paste(tpl, collapse = "  |  ")))
  }
  invisible(x)
}


# ============================================================================
#  pull_ard()
# ============================================================================
#
#  Replaces ard_big_n(), which guessed.  "bigN" is tfrmt's word, not cards',
#  and the value it names has no fixed home in an ARD.  Measured across eight
#  ways of building the same table, the per-arm denominator (86 / 84 / 84 for
#  ADSL) turns up as, variously:
#
#     SEX    tabulate      N       the denominator on a categorical summary
#     AGE    summary       N       the denominator on a continuous summary
#     AESOC  hierarchical  N       the denominator on a hierarchical summary
#     TRT    tabulate      n       the by-variable's OWN count
#     AGE    summary       bigN    a statistic the author wrote themselves
#
#  and in the same ARD `stat_name == "N"` is the STUDY total on the
#  by-variable's own rows (254) while it is the per-arm denominator (86)
#  everywhere else.  A heuristic over `stat_name` was wrong in five of the
#  eight builds -- silently, with a plausible number.
#
#  So: name the statistic, and when the ARD offers more than one answer, say
#  which.  A wrong guess in a column header is a wrong number in a clinical
#  table, so this errors with the menu rather than picking.

#' Pull a statistic out of an ARD, keyed like the spread columns
#'
#' An ARD carries more than the table's body: the denominator behind every
#' percentage, the subject count per arm, a total the author computed
#' themselves.  Those belong in the **column header** (`Placebo\nN = 86`) or in
#' an overall row, not in a body cell, so [widen_ard()] puts them nowhere.
#' `pull_ard()` reads one out, keyed exactly like the spread columns --
#' `"Placebo____F"` for a crossed header -- ready to paste into a `col_header`.
#'
#' Taking the number from the ARD rather than counting the data again is the
#' point: it is by construction the number the percentages used.
#'
#' @section Which N:
#' There is no one place an ARD keeps "the N".  `cards::ard_stack(.by = TRT)`
#' writes the per-arm count as `n` on the by-variable's own rows and the
#' **study** total as `N` on those same rows, while every summary row carries
#' its own denominator as `N`; `ard_total_n()` adds `..ard_total_n..`; and an
#' author may compute their own, as a `bigN` statistic in a solicited-AE
#' table.  Guessing between them produces a plausible
#' wrong number in a column header, so this function does not guess:
#'
#' * `stat` names the statistic, and defaults to `"N"`.
#' * The **key variables' own tabulations are excluded** by default, because
#'   there `N` is the study total rather than the column's denominator.  Set
#'   `variable` to one of them to ask for those rows on purpose.
#' * If what is left still offers more than one answer, the call **fails with
#'   the candidates listed**, so you can pin it with `variable` / `context`.
#'
#' @param x A cards/cardx ARD.
#' @param cols The column key(s), named as in [widen_ard()] -- the grouping
#'   variable's own name, not its `group*` position.
#' @param stat Statistic to read, one name; `"N"` by default.
#' @param variable,context Restrict to this analysis variable and/or this
#'   `context`.  Use them when the error message says the choice is ambiguous,
#'   or to ask for the key variable's own rows.
#' @param levels Optional level order for the keys, so the result lines up
#'   with the table's columns: a named list, as in [widen_ard()]
#'   (`list(TRT = c("Placebo", "Drug"))`; a plain vector is not read).  With
#'   several `cols` the order is matched against the joined names
#'   (`"Placebo____F"`).
#' @param sep Separator between multiple `cols` keys, one string; match
#'   [widen_ard()].
#'
#' @return A named vector, one element per column key.
#'
#' @examples
#' if (requireNamespace("cards", quietly = TRUE)) {
#'   adsl <- cards::ADSL
#'   adsl$TRT <- as.character(adsl$ARM)
#'   ard <- cards::ard_stack(adsl, .by = TRT,
#'                           cards::ard_summary(variables = AGE))
#'   n <- pull_ard(ard, cols = "TRT")            # the denominator, per arm
#'   paste0(names(n), "\nN = ", n)
#' }
#' @seealso [list_ard_keys()], which lists every statistic an ARD carries;
#'   [widen_ard()]
#' @export
pull_ard <- function(x, cols, stat = "N", variable = NULL, context = NULL,
                     levels = NULL, sep = "____") {
  ard <- x
  one_text <- function(v) is.character(v) && length(v) == 1L && !is.na(v)
  if (!is.character(cols) || !length(cols)) {
    .ard_stop("`cols` names one or more column keys, e.g. cols = \"TRT\".")
  }
  if (!one_text(stat)) {
    .ard_stop("`stat` is one statistic's name, \"N\" by default.")
  }
  if (!one_text(sep)) {
    .ard_stop("`sep` is one text, the separator between `cols` keys: \"____\".")
  }
  raw   <- as.data.frame(ard, stringsAsFactors = FALSE)
  gcols <- grep("^group[0-9]+$", names(raw), value = TRUE)
  have  <- unique(c(unlist(lapply(gcols, function(g) .ard_first_seen(raw[[g]]))),
                    .ard_first_seen(.ard_unlist_col(raw[["variable"]]))))
  unknown <- setdiff(cols, have)
  if (length(unknown)) {
    .ard_stop(sprintf(
      "`cols`: no key %s in this ARD.  It has: %s.  list_ard_keys() lists them.",
      paste(sQuote(unknown), collapse = ", "),
      if (length(have)) paste(sQuote(utils::head(have, 12)), collapse = ", ")
      else "(none)"))
  }

  d <- normalize_ard(ard, keys = cols, drop_key_variables = FALSE,
                     drop_contexts = "attributes")
  key <- do.call(paste, c(lapply(cols, function(k) as.character(d[[k]])),
                          list(sep = sep)))
  ok  <- Reduce(`&`, lapply(cols, function(k) !is.na(d[[k]])))
  d   <- d[ok, , drop = FALSE]
  key <- key[ok]
  d$stat <- suppressWarnings(as.numeric(as.character(d$stat)))

  sel <- !is.na(d$stat_name) & d$stat_name == stat & !is.na(d$stat)
  if (!is.null(variable)) sel <- sel & d$variable %in% variable
  else sel <- sel & !d$variable %in% cols
  if (!is.null(context)) sel <- sel & d$context %in% context

  if (!any(sel)) .ard_stop(.ard_pull_menu(d, key, stat, cols, found = FALSE))

  s   <- d[sel, , drop = FALSE]
  k   <- key[sel]
  grp <- paste(s$variable, s$context, sep = "\r")
  cand <- lapply(split(seq_len(nrow(s)), grp), function(i)
    vapply(split(s$stat[i], k[i]), max, numeric(1)))
  if (length(cand) > 1L) {
    first <- cand[[1L]]
    same  <- vapply(cand[-1L], function(z)
      isTRUE(all.equal(z[names(first)], first)), logical(1))
    if (!all(same)) {
      .ard_stop(.ard_pull_menu(d, key, stat, cols, found = TRUE, cand = cand))
    }
  }
  out <- cand[[1L]]
  # `levels` is a named list, as in widen_ard(); a plain vector is not read
  # the values `levels` does not name follow in the data's order, as in
  # widen_ard(), not in split()'s sorted order (#992)
  ord <- .ard_key_order(d, cols, key)
  if (is.list(levels)) {
    lv  <- levels[[cols[1L]]] %||% levels[[1L]]
    ord <- c(intersect(lv, names(out)), setdiff(ord, lv))
  }
  out[intersect(ord, names(out))]
}

# The menu an ambiguous or empty pull prints: every (variable, context,
# stat_name) this ARD offers for these columns, with its values, so the caller
# can point at one instead of being handed a guess.
.ard_pull_menu <- function(d, key, stat, cols, found, cand = NULL) {
  agg <- unique(d[!is.na(d$stat), c("variable", "context", "stat_name")])
  agg <- agg[order(agg$variable, agg$context, agg$stat_name), , drop = FALSE]
  lines <- character(0)
  for (i in seq_len(nrow(agg))) {
    sel <- d$variable == agg$variable[i] & d$context == agg$context[i] &
      d$stat_name == agg$stat_name[i] & !is.na(d$stat)
    if (!any(sel)) next
    v <- vapply(split(d$stat[sel], key[sel]), max, numeric(1))
    lines <- c(lines, sprintf("    variable = %-14s context = %-14s stat = %-8s -> %s",
                              sQuote(agg$variable[i]), sQuote(agg$context[i]),
                              sQuote(agg$stat_name[i]),
                              paste(signif(unname(v), 6), collapse = " / ")))
  }
  head_txt <- if (!found) {
    c(sprintf("No %s found for these columns.", sQuote(stat)),
      sprintf("  (the key variables' own rows -- %s -- are excluded unless you",
              paste(sQuote(cols), collapse = ", ")),
      "   name one with `variable =`, because their `N` is the study total.)")
  } else {
    c(sprintf("This ARD offers more than one %s for these columns, and they",
              sQuote(stat)),
      "disagree.  Say which with `variable =` and/or `context =`.")
  }
  paste(c(head_txt, "", "  candidates, keyed by the value columns:", lines),
        collapse = "\n")
}


# ============================================================================
#  normalize_ard()
# ============================================================================

#' Flatten an ARD into an explicitly keyed long table
#'
#' Step one of the ARD conversion: turn the `group1 / group1_level` *positional*
#' pairs into columns named after the grouping variables, flatten every
#' list-column, attach the formatted statistic (`stat_fmt`), and -- when the ARD
#' is hierarchical -- fold each level's own summary rows into the right key
#' column and record the nesting depth.
#'
#' The result is a plain data frame that you can keep manipulating with base R
#' or dplyr before handing it to [widen_ard()].  That is the intended route
#' for anything [widen_ard()] does not do by itself: marginal totals, derived
#' rows, custom sorting.
#'
#' @param x A cards/cardx ARD.
#' @param keys Character vector of grouping-variable names to materialise as
#'   columns.  `NULL` (default) uses every name found in the `group*` columns.
#'   This reads the tibble's rows, not its attributes.
#' @param hierarchy Character vector naming a nested hierarchy, outermost
#'   first -- e.g. `c("AEBODSYS", "AEDECOD")`.  For these variables the rows
#'   where `variable == <name>` are that level's own summary rows, and are
#'   folded into the matching key column.
#' @param overall Label to give the `..ard_hierarchical_overall..` rows
#'   produced by `cards::ard_stack_hierarchical(over_variables = TRUE)`, e.g.
#'   `"Any TEAE"`.  They are placed on the first `hierarchy` column, so
#'   `hierarchy` is needed with it.  `NULL` (default) drops them, recorded in
#'   the `"ard_ignored"` attribute.
#' @param drop_contexts `context` values to discard.  The default drops the
#'   `attributes` rows (whose `stat` is a vector and cannot be flattened) and
#'   the `total_n` row.  Dropping the total does not lose the NUMBER: when
#'   `..ard_total_n..` states one, it is kept on the `"ard_total_n"`
#'   attribute, because it is a denominator a column header asks for even
#'   though it is not a table statistic.  Name only `"attributes"` to keep
#'   the row itself.
#' @param drop_key_variables The rows that describe a key variable itself --
#'   the `context == "tabulate"` counts of the by-variable -- are no table
#'   cell, but they are often the only place an ARD states each column's
#'   size.  `FALSE` (default) keeps them and marks them `.key_own = TRUE`, so
#'   [widen_ard()] leaves them out of the body while a column header can
#'   still read them.  `TRUE` removes them outright.
#'
#' @param stack Subgroups stacked into one pair of keys: a named list of
#'   **layers**.  The name is the new key; each layer is one variable or
#'   several crossed.
#'   \describe{
#'     \item{What it adds}{`stack = list(subgroup = list("ALL", "SEX",
#'       "AGEGR1", c("AGEGR1", "SEX")))` adds `subgroup` (the layer: `"SEX"`,
#'       or crossed `"AGEGR1 / SEX"`) and `subgroup_level` (its level:
#'       `"F"`, `"65-80 / F"`) --- what `group2` / `group2_level` say in an
#'       ARD whose subgroups all came in that slot, but **whatever slot**
#'       each came in (a subgroup is in `group3` as soon as a strata or a
#'       `by =` has one variable more, and a crossed one,
#'       `ard_strata(.strata = c(AGEGR1, SEX))`, is in both).}
#'     \item{Short forms}{A character vector is layers of one variable each
#'       (`c("ALL", "SEX", "AGEGR1")`); a crossed layer of three or more is
#'       the same rule.  **Group slots** stand for what the ARD has there:
#'       `stack = list(subgroup = c("group2", "group3"))` is each
#'       combination of variables in those slots, in the order first seen
#'       (one variable, or several crossed in slot order).  The layers
#'       written out are the general form.}
#'     \item{Which row goes where}{A row goes to the layer whose variables
#'       are **exactly** the stacked variables it has; a row whose
#'       combination no layer names is an error that says which layer to
#'       add.  A row with none of them (an analysis by the arm alone) keeps
#'       both `NA`; an overall row is a constant stratum (`ALL = "All"`)
#'       stacked first, which the ARD and the ARS then state.}
#'     \item{Refused}{Slots that also hold a variable coming in a slot not
#'       named (`by = c(AGEGR1, TRT)` puts the arm in `group2`); a
#'       `hierarchy` does not stack.}
#'     \item{In the table}{`table_plan(rows = c(grp1 = "subgroup", grp2 =
#'       "subgroup_level"))` lays the layers one under another in the order
#'       written, each one's levels in their own order (crossed: the first
#'       variable turning slowest); [plan_labels()] names them
#'       (`plan_labels(subgroup = c(SEX = "Sex", "AGEGR1 / SEX" = "Age Group
#'       by Sex"))`).  The variables' own columns stay, so a table of
#'       crossed rows only can still be `rows = c("AGEGR1", "SEX")`.}
#'   }
#'   A complete ORR-by-subgroup example is in the article *Tables from an
#'   ARD, step by step*, *Subgroups*.
#' @param stack_sep What joins a crossed layer's names and levels: `" / "`.
#' @param stack_nest `TRUE` puts a crossed layer's outer levels in a key of
#'   their own, `<name>_outer` (`65-80`), and its innermost in `<name>_level`
#'   (`F`), so `rows = c(grp = "subgroup", outer = "subgroup_outer", lvl =
#'   "subgroup_level")` with [plan_stub()] prints `Age Group by Sex`, `65-80`
#'   under it, `F` under that --- while a single layer, whose outer key is
#'   `NA`, keeps its two levels with no empty heading.  `FALSE` (default):
#'   the joined form, `65-80 / F`.
#' @param combine Variables the data keeps apart, read as one table
#'   dimension: a named list, each name a new name and each element the two
#'   or more variables read under it.  The use is a lab shift table by
#'   direction: ADaM keeps the grade toward low and toward high in
#'   `ATOXGRL` / `ATOXGRH` (and `BTOXGRL` / `BTOXGRH` at baseline), the ARD
#'   is tabulated per direction under those names with a direction column of
#'   its own (`tox_dir`), and `combine = list(worst_gr = c("ATOXGRL",
#'   "ATOXGRH"), base_gr = c("BTOXGRL", "BTOXGRH"))` makes one column dimension
#'   (`base_gr`) and one row variable (`worst_gr`) of them.  It renames only:
#'   an old name in `variable` becomes the new one, and old key columns fold
#'   into one key under the new name, at the first one's place, its levels
#'   the union of theirs in the order written (a factor where any was one).
#'   It knows nothing about directions.  Stops on a row that has values of
#'   two variables of one element, a variable in two elements or in
#'   `hierarchy`, a variable the ARD does not have, and a new name that is
#'   already a column, a variable or a `stack` name.  Done before `stack`,
#'   so a stacked key may name a combined one.  `NULL` (default): nothing is combined.
#'   The whole table is in the article *Tables from an ARD, step by step*,
#'   *Lab shift table by direction*.
#'
#' @section Working on the result before [widen_ard()]:
#' The result is a plain data frame; reshaping it in between is the point of
#' the two-stage split.  **Everything [widen_ard()] reads is in the
#' columns**, so `dplyr::mutate()`, `filter()`, `arrange()`, `bind_rows()`,
#' `select()` and base `[` are all safe, and so is a one-pipe
#' `normalize_ard() |> ... |> widen_ard()`.  A manipulation that really does
#' break the rows is still caught -- two values arriving in one cell is an
#' error, not a silent overwrite.
#'
#' The study total (`cards::ard_total_n()`, a header's `{n}`) is the column
#' `.total_n` -- kept by `mutate()`, `filter()` and base `transform()` --
#' as well as the attribute `"ard_total_n"`; a `select()` that leaves the
#' column out leaves the header's `{n}` without it.
#'
#' One attribute is left, `"ard_ignored"`, and nothing reads it to build the
#' table: it is a report about rows that are no longer in the frame, so there
#' is no column it could be.  Dropping it (`mutate()` and `select()`, base
#' `transform()` and `subset()` do) only makes `notes` report the discards
#' from [widen_ard()] alone.
#'
#' @section Factor levels:
#' \pkg{cards} stores the level of a factor variable as a one-element factor,
#' so the flattening has to take the label: a level comes back as `"<65"`, not
#' as the integer code `1`.  The order the factor declared is kept too, as the
#' `.label_order` column -- each row's position within its variable's declared
#' levels -- and [widen_ard()] rebuilds that variable's row order from it
#' unless `levels` says otherwise.  Relabelling a level keeps its position,
#' so indenting `"Mild"` to `"  Mild"` with `mutate()` still sorts where
#' `"Mild"` was declared.
#'
#' A **key** column holds one variable, so it can carry its order itself: a
#' key that was a factor in the data (a treatment variable declared
#' `factor(levels = c("Low", "Placebo", "High"))`) comes back a factor with
#' those levels, unused ones included, and [widen_ard()] lays the columns --
#' or the rows, for a row key -- out in that order however the frame was
#' reordered in between.  `levels` still overrides it.  A key that was
#' character stays character.
#'
#' @return A data frame with one row per ARD statistic.  The analysis
#'   variables do not become columns: each stays a value of `variable`, with
#'   its rows beside it.  The columns: the key columns, the
#'   ARD's own `variable` / `variable_level` / `context` / `stat_name` /
#'   `stat_label` / `stat` / `stat_fmt`, the structural classification `.kind`
#'   (`"continuous"` / `"categorical"`, see [ard-tables]), `.label` (the
#'   deepest non-missing hierarchy value, or `variable_level`), `.label_order`
#'   (that label's position in the level order its factor declared, `NA` when
#'   it declared none), `.overall`, `.key_own` (`TRUE` on a key variable's
#'   own tabulation, see `drop_key_variables`), and `.depth` --- 1 =
#'   outermost within a
#'   `hierarchy`, 0 = a row of one that is not one of its levels, and `NA`
#'   throughout when no `hierarchy` was given, since depth only means
#'   something inside one.
#'
#' @examples
#' if (requireNamespace("cards", quietly = TRUE)) {
#'   ard <- cards::ard_stack(
#'     cards::ADSL, .by = ARM,
#'     cards::ard_summary(variables = AGE),
#'     cards::ard_tabulate(variables = SEX))
#'   flat <- normalize_ard(ard)    # one row per statistic, keys as columns
#'   head(flat[, c("ARM", "variable", ".label", "stat_name", "stat", ".kind")])
#' }
#'
#' # combine: ADaM's Low and High grades as one dimension of a shift table
#' if (requireNamespace("cards", quietly = TRUE)) {
#'   gr <- function(x) factor(x, levels = c("0", "1", "2"))
#'   adlb <- data.frame(USUBJID = c("01", "02", "03"),
#'                      BTOXGRL = gr(c("0", "1", NA)), ATOXGRL = gr(c("1", "1", NA)),
#'                      BTOXGRH = gr(c(NA, "0", "0")), ATOXGRH = gr(c(NA, "2", "0")))
#'   lo <- adlb[!is.na(adlb$BTOXGRL), ]
#'   lo$tox_dir <- "Low"
#'   hi <- adlb[!is.na(adlb$BTOXGRH), ]
#'   hi$tox_dir <- "High"
#'   ard <- cards::bind_ard(
#'     cards::ard_tabulate(lo, variables = ATOXGRL, by = c(tox_dir, BTOXGRL)),
#'     cards::ard_tabulate(hi, variables = ATOXGRH, by = c(tox_dir, BTOXGRH)))
#'   shift <- normalize_ard(ard, combine = list(worst_gr = c("ATOXGRL", "ATOXGRH"),
#'                                              base_gr  = c("BTOXGRL", "BTOXGRH")))
#'   shift[shift$stat_name == "n", c("tox_dir", "base_gr", "variable", ".label", "stat")]
#' }
#'
#' @seealso [widen_ard()], [list_ard_keys()]
#' @export
normalize_ard <- function(x, keys = NULL, hierarchy = character(),
                          overall = NULL,
                          drop_contexts = c("attributes", "total_n"),
                          drop_key_variables = FALSE, stack = NULL,
                          stack_sep = " / ", stack_nest = FALSE,
                          combine = NULL) {
  ard <- x
  d <- as.data.frame(ard, stringsAsFactors = FALSE)
  if (!"context" %in% names(d) || !"stat_name" %in% names(d)) {
    .ard_stop("`x` does not look like a cards ARD (no `context`/`stat_name` columns).")
  }
  # An ARD of no row (a hierarchical table with no record): the columns a
  # normalized one has, no row.  Normalized from one placeholder row, so the
  # shape is never written twice.
  if (!nrow(d)) {
    one <- d[NA_integer_, , drop = FALSE]
    rownames(one) <- NULL
    one$context <- "categorical"
    one$stat_name <- "n"
    if ("variable" %in% names(one)) one$variable <- "x"
    if ("stat" %in% names(one)) one$stat <- if (is.list(d$stat)) list(0) else 0
    if ("stat_label" %in% names(one)) one$stat_label <- "n"
    got <- normalize_ard(one, keys = keys, hierarchy = hierarchy, overall = overall,
                         drop_contexts = drop_contexts,
                         drop_key_variables = drop_key_variables, stack = stack,
                         stack_sep = stack_sep, stack_nest = stack_nest,
                         combine = combine)
    return(got[0L, , drop = FALSE])
  }
  ignored <- NULL
  total_n <- NULL
  if (length(drop_contexts)) {
    # a total BY GROUP (cards::ard_strata(.by = TRT01A, .f = ~ ard_total_n(.x)))
    # is each column's population, the number a header's {n} reads first:
    # it stays, as a sentinel row keyed by the group (no cell of the body)
    g1 <- if ("group1" %in% names(d)) {
      as.character(.ard_unlist_col(d[["group1"]]))
    } else rep(NA_character_, nrow(d))
    by_group <- d$context %in% "total_n" & !is.na(g1)
    gone <- d[d$context %in% drop_contexts & !by_group, , drop = FALSE]
    ignored <- .ard_ignored_bind(
      ignored, .ard_tally(gone, "not a table statistic"))
    # The row goes, the NUMBER stays: `..ard_total_n..` is not a table
    # statistic, but it is the denominator a column header asks for,
    # and dropping it is no reason to lose it.
    total_n <- .ard_total_n_value(gone)
    d <- d[!d$context %in% drop_contexts | by_group, , drop = FALSE]
    # Nothing left once the dropped contexts are gone (#1092): an ARD of
    # cards::ard_total_n() alone, say.  There is no table to normalize, and
    # without this the frame of no rows fails later in base R
    # ("replacement has 1 row, data has 0").
    if (!nrow(d) && nrow(gone)) {
      if (any(.ard_unlist_col(gone[["variable"]]) %in% "..ard_total_n..")) {
        .ard_stop(paste0(
          "The ARD has only the total (`..ard_total_n..`, from ",
          "cards::ard_total_n()) and no statistics of a table.\n",
          "  Bind it with the table's statistics: ",
          "cards::bind_ard(cards::ard_summary(adsl, variables = AGE), ",
          "cards::ard_total_n(adsl))."))
      }
      .ard_stop(sprintf(paste0(
        "The ARD has only rows of the contexts `drop_contexts` drops (%s) ",
        "and no statistics of a table.\n",
        "  Bind it with the table's statistics, or keep a context with ",
        "`drop_contexts = `."),
        paste(unique(as.character(.ard_unlist_col(gone[["context"]]))),
              collapse = ", ")))
    }
  }

  # cards' own formatter, when available and not already applied
  if (!"stat_fmt" %in% names(d) && requireNamespace("cards", quietly = TRUE)) {
    fmt <- if ("apply_fmt_fun" %in% getNamespaceExports("cards")) {
      cards::apply_fmt_fun
    } else if ("apply_fmt_fn" %in% getNamespaceExports("cards")) {
      get("apply_fmt_fn", envir = asNamespace("cards"))
    } else NULL
    if (!is.null(fmt)) {
      got <- try(as.data.frame(fmt(ard), stringsAsFactors = FALSE), silent = TRUE)
      if (!inherits(got, "try-error") && "stat_fmt" %in% names(got) &&
          nrow(got) == nrow(as.data.frame(ard))) {
        got <- got[!got$context %in% drop_contexts, , drop = FALSE]
        if (nrow(got) == nrow(d)) d$stat_fmt <- got$stat_fmt
      }
    }
  }
  if (!"stat_fmt" %in% names(d)) d$stat_fmt <- NA

  # Fallback: cards' formatter needs cards' own class, so a plain data frame
  # (or an ARD that lost its class on the way here) gets its `fmt_fun` applied
  # directly.  cards stores either a function or a decimal count there.
  fmt_col <- intersect(c("fmt_fun", "fmt_fn"), names(d))[1L]
  if (all(is.na(d$stat_fmt)) && !is.na(fmt_col) && is.list(d[[fmt_col]])) {
    raw <- d$stat
    fmt <- d[[fmt_col]]
    d$stat_fmt <- vapply(seq_len(nrow(d)), function(i) {
      v <- if (is.list(raw)) raw[[i]] else raw[i]
      f <- fmt[[i]]
      if (is.null(v) || length(v) != 1L || is.na(v)) return(NA_character_)
      if (is.function(f)) {
        got <- try(f(v), silent = TRUE)
        return(if (inherits(got, "try-error") || length(got) != 1L)
          NA_character_ else as.character(got))
      }
      if (is.numeric(f) && length(f) == 1L && !is.na(f)) {
        # A value that is not a number (a test's `method`, say) is printed as
        # it is, not run through the numeric format.
        num <- suppressWarnings(as.numeric(v))
        if (!is.na(num)) {
          return(sprintf(paste0("%.", as.integer(f), "f"), num))
        }
      }
      as.character(v)
    }, "")
  }

  fct_levels <- .ard_factor_levels(d)
  key_levels <- .ard_group_factor_levels(d) %||% list()

  # A statistic that is text (a test's `method`, `alternative`; a flag such
  # as `paired`) beside the numbers: `stat` stays numeric -- a guard
  # (`N < 9`), a sort, a rework compare numbers, not strings -- and the
  # text goes to `stat_fmt`, which a bare {method} prints.
  stat_text <- if ("stat" %in% names(d)) .ard_stat_text(d$stat)
  if (!is.null(stat_text)) d$stat <- stat_text$num

  for (nm in names(d)) {
    if (is.list(d[[nm]])) d[[nm]] <- .ard_unlist_col(d[[nm]])
  }
  if ("stat" %in% names(d) && .ard_is_numericish(d$stat)) {
    d$stat <- suppressWarnings(as.numeric(as.character(d$stat)))
  }
  d$stat_fmt <- as.character(d$stat_fmt)
  if (!is.null(stat_text)) {
    # a text statistic is its own formatted value (a number's format
    # applied to it would print "NA")
    put <- !is.na(stat_text$text)
    d$stat_fmt[put] <- stat_text$text[put]
  }
  d$variable <- as.character(d$variable)
  if ("variable_level" %in% names(d)) {
    d$variable_level <- as.character(d$variable_level)
  } else {
    d$variable_level <- NA_character_
  }

  gcols <- grep("^group[0-9]+$", names(d), value = TRUE)
  if (is.null(keys)) {
    keys <- unique(unlist(lapply(gcols, function(g) .ard_first_seen(d[[g]]))))
  }
  keys <- setdiff(unique(c(keys, hierarchy)), .ard_structural())

  # A frame that has been through here already has flat `groupN_level`
  # strings; its declared order is on the key column itself.
  for (k in keys) {
    if (is.null(key_levels[[k]]) && is.factor(d[[k]])) {
      key_levels[[k]] <- base::levels(d[[k]])
    }
  }
  # (a key column the frame already has keeps its values -- a flat frame
  # keyed by its own TRT column; the group pairs fill in over it, #766)
  for (k in keys) {
    d[[k]] <- if (k %in% names(d)) as.character(d[[k]]) else NA_character_
  }
  for (g in gcols) {
    lv <- paste0(g, "_level")
    if (!lv %in% names(d)) next
    gv <- as.character(d[[g]])
    for (k in keys) {
      hit <- !is.na(gv) & gv == k
      if (any(hit)) d[[k]][hit] <- as.character(d[[lv]][hit])
    }
  }

  # A key can reach the ARD two ways: as a `by` variable, in a group pair --
  # handled above -- or as the ANALYSED variable, when a block was built by
  # summarising it.  A hierarchy level's own summary rows are the familiar
  # case, but any key can arrive that way: bind three separately-built
  # summaries for an adverse-events table and the "subjects with at least one
  # TEAE" block counts the treatment itself, so the arm sits in `variable` /
  # `variable_level` with no group pair at all.  Fill the key column from
  # there too; `drop_key_variables` still decides whether the rows stay.
  for (k in unique(c(hierarchy, keys))) {
    hit <- !is.na(d$variable) & d$variable == k
    if (any(hit)) d[[k]][hit] <- d$variable_level[hit]
  }

  ovs <- .ard_overall_spec(overall)
  d$.overall <- FALSE
  ov <- !is.na(d$variable) & d$variable == "..ard_hierarchical_overall.."
  if (length(ovs$from)) {
    ov <- ov | (!is.na(d$variable) & d$variable %in% ovs$from)
  }
  if (!is.null(ovs$label) && any(ov) && !length(hierarchy)) {
    .ard_stop(paste0("`overall` labels the overall rows of a hierarchy: give ",
                     "`hierarchy` too (the levels the overall row heads)."))
  }
  if (!is.null(ovs$label) && any(ov) && length(hierarchy)) {
    d[[hierarchy[1L]]][ov] <- ovs$label
    d$.overall[ov] <- TRUE
  } else if (any(ov) && is.null(ovs$label)) {
    ignored <- .ard_ignored_bind(
      ignored, .ard_tally(d[ov, , drop = FALSE],
                          "an overall block, and no `overall =` was given"))
    d <- d[!ov, , drop = FALSE]
    ov <- rep(FALSE, nrow(d))
  }

  if (length(hierarchy)) {
    d$.depth <- NA_integer_
    d$.label <- NA_character_
    for (i in seq_along(hierarchy)) {
      hit <- !is.na(d[[hierarchy[i]]])
      d$.label[hit] <- d[[hierarchy[i]]][hit]
      d$.depth[hit] <- i
    }
    d$.depth[d$.overall] <- 1L
    # 0, not NA: inside a declared hierarchy every row has an answer, even
    # "not one of its levels".  That keeps "is there a hierarchy here?" a
    # question about this column, which survives any manipulation, rather
    # than about an attribute, which does not.
    d$.depth[is.na(d$.depth)] <- 0L
    # A depth-0 row is a variable the hierarchy does not cover -- `SEX` beside
    # a nested `ARACE`/`ASRACE`, which is what a demographics table looks like
    # once one characteristic gains a third level.  Its own level is still the
    # only label it has, so fall back to it rather than leaving the row
    # unlabelled and forcing the caller to normalize twice and rbind.
    flat <- d$.depth == 0L & is.na(d$.label)
    if (any(flat)) d$.label[flat] <- d$variable_level[flat]
  } else {
    # NA, not 1: depth only means something inside a hierarchy, and a column
    # that says "there is no hierarchy here" survives every manipulation the
    # caller may do between normalize_ard() and widen_ard(), where an
    # attribute does not.
    d$.depth <- NA_integer_
    d$.label <- d$variable_level
  }

  # A key variable's own tabulation is no table cell, but it is often the
  # only place the ARD states each column's size -- the per-arm `n` of
  # ard_stack(.by = ) -- so it is MARKED, not removed: widen_ard() leaves
  # it out of the body and a column header can still read it.  A column,
  # like every other mark, so it survives whatever happens in between.
  own <- d$variable %in% setdiff(keys, c(hierarchy, ovs$from))
  if (drop_key_variables) {
    ignored <- .ard_ignored_bind(
      ignored, .ard_tally(d[own, , drop = FALSE],
                          "a key variable's own tabulation"))
    d <- d[!own, , drop = FALSE]
    own <- rep(FALSE, nrow(d))
  }
  # (a total by group kept above: the header's, no cell either)
  d$.key_own <- own | d$variable %in% "..ard_total_n.."

  # A key column holds ONE variable, so the order its factor declared can
  # ride on the column itself -- unlike `variable_level`, where every
  # variable's levels share a column and the order needs `.label_order`.
  # Done last, once every fill above has written its plain strings.
  for (k in keys) {
    lv <- key_levels[[k]] %||% fct_levels[[k]]
    if (is.null(lv)) next
    front <- if (!is.null(ovs$label) && length(hierarchy) &&
                 identical(k, hierarchy[1L])) ovs$label
    d[[k]] <- .ard_as_factor(d[[k]], unique(c(front, lv)))
  }

  # Variables the data keeps apart (ADaM's ATOXGRL / ATOXGRH, one per
  # direction) read as one table dimension under a name of the user's
  # (#1081); before `stack`, so a stacked key may name a combined one.
  if (length(combine)) {
    cb <- .ard_combine_keys(d, combine, keys, hierarchy, fct_levels, ignored,
                            stack_names = names(stack))
    d <- cb$d
    keys <- cb$keys
    fct_levels <- cb$fct_levels
    ignored <- cb$ignored
  }

  # Parallel subgroups (SEX; AGEGR1), each its own key column above, as one
  # pair of keys: the variable's name and its level, whatever group slot
  # each came in (#619).
  if (length(stack)) d <- .ard_stack_keys(d, stack, hierarchy, stack_sep, stack_nest)

  d$.kind <- .ard_kind(d)

  # The order each factor variable declared, as a POSITION per row.  It rides
  # in a column so that every manipulation the caller may make in between
  # carries it; the levels themselves are rebuilt from it by
  # .ard_levels_from_order().
  d$.label_order <- NA_integer_
  if (length(fct_levels)) {
    lv <- as.character(d$variable)
    for (k in names(fct_levels)) {
      hit <- !is.na(lv) & lv == k
      if (any(hit)) {
        d$.label_order[hit] <- match(d$.label[hit], fct_levels[[k]])
      }
    }
  }

  rownames(d) <- NULL
  front <- c(keys, "variable", "variable_level", "context", "stat_name",
             "stat_label", "stat", "stat_fmt", ".kind", ".depth", ".label",
             ".label_order", ".overall", ".key_own")
  front <- intersect(front, names(d))
  out <- d[, c(front, setdiff(names(d), front)), drop = FALSE]
  # `ard_ignored` is the one attribute left, and nothing reads it to build the
  # table: it is a report about rows that are no longer here, so there is no
  # column it could be.  Losing it only shortens a message.
  attr(out, "ard_ignored") <- ignored
  attr(out, "ard_total_n") <- total_n
  # (and as a column, so a mutate() between keeps it)
  if (!is.null(total_n) && nrow(out)) out$.total_n <- total_n
  # The class is a hint, not a requirement: widen_ard() accepts any data frame
  # of the right shape, because the whole point of the two-stage split is that
  # you may rebuild the middle however you like.  It is here so that passing a
  # raw ARD by mistake says so, rather than failing on a missing column.
  class(out) <- c("ard_long", "data.frame")
  out
}


# normalize_ard(stack = ): the layers of one stacked key.  A character
# vector is one layer a variable (`c("ALL", "SEX")`); a list may hold a
# crossed layer (`list("SEX", c("AGEGR1", "SEX"))`).  A group slot
# (`"group2"`, `c("group2", "group3")`) stands for the combinations of
# variables the ARD has in those slots, in the order first seen -- refused
# where a slot also holds a variable that comes in a slot not named (the
# arm, with `by = c(AGEGR1, TRT)`): the slot does not say what the subgroups
# are.
.ard_stack_layers <- function(d, spec, nm) {
  if (is.list(spec)) return(lapply(spec, unique))
  gcols <- grep("^group[0-9]+$", names(d), value = TRUE)
  keys <- unique(unlist(lapply(gcols, function(g) as.character(d[[g]]))))
  slots <- spec[spec %in% gcols & !spec %in% keys]
  if (!length(slots)) return(as.list(unique(spec)))
  inside <- unique(unlist(lapply(slots, function(g) as.character(d[[g]]))))
  inside <- inside[!is.na(inside)]
  elsewhere <- unique(unlist(lapply(setdiff(gcols, slots), function(g)
    intersect(inside, as.character(d[[g]])))))
  if (length(elsewhere)) {
    .ard_stop(sprintf(paste0(
      "`stack = list(%s = %s)`: %s comes in %s and in another slot, so the ",
      "slots do not say\n  which variables are subgroups.  Name the layers: ",
      "`stack = list(%s = list(\"SEX\", c(\"AGEGR1\", \"SEX\")))`."),
      nm, .ard_vec_text(slots), paste(sQuote(elsewhere), collapse = ", "),
      paste(slots, collapse = " / "), nm))
  }
  combo <- apply(as.matrix(d[slots]), 1L, function(r) {
    r <- as.character(r[!is.na(r)])
    if (length(r)) paste(r, collapse = "\r") else NA_character_
  })
  found <- lapply(strsplit(.ard_first_seen(combo[!is.na(combo)]), "\r",
                           fixed = TRUE), unique)
  out <- list()
  for (v in spec) {
    if (identical(v, slots[1L])) out <- c(out, found)
    else if (!v %in% slots) out <- c(out, list(v))
  }
  out
}

.ard_vec_text <- function(x) {
  if (length(x) == 1L) sprintf("\"%s\"", x)
  else sprintf("c(%s)", paste0("\"", x, "\"", collapse = ", "))
}

# normalize_ard(stack = ): each name a new pair of key columns, `<name>`
# (the layer: a variable, or variables crossed, "AGEGR1 / SEX") and
# `<name>_level` (its level, "65-80 / F").  A row goes to the layer whose
# variables are exactly the stacked variables it has; the variables' own
# columns stay.
.ard_stack_keys <- function(d, stack, hierarchy = character(), sep = " / ",
                            nest = FALSE) {
  layer_ok <- function(v) is.character(v) && length(v) >= 1L && !anyNA(v) &&
    all(nzchar(v))
  if (!is.list(stack) || is.null(names(stack)) || !all(nzchar(names(stack))) ||
      anyDuplicated(names(stack)) ||
      !all(vapply(stack, function(v)
        layer_ok(v) || (is.list(v) && length(v) &&
                          all(vapply(v, layer_ok, NA))), NA))) {
    .ard_stop(paste0(
      "`stack` is a named list: a new key's name and its layers, a variable ",
      "each\n  or variables crossed: `stack = list(subgroup = list(\"SEX\", ",
      "\"AGEGR1\", c(\"AGEGR1\", \"SEX\")))`."))
  }
  if (!is.character(sep) || length(sep) != 1L || is.na(sep)) {
    .ard_stop("`stack_sep` is one text, what joins a crossed layer's names: \" / \".")
  }
  for (nm in names(stack)) {
    layers <- .ard_stack_layers(d, stack[[nm]], nm)
    vars <- unique(unlist(layers))
    out <- c(nm, paste0(nm, "_level"))
    taken <- intersect(out, names(d))
    if (length(taken)) {
      .ard_stop(sprintf(paste0(
        "`stack`: %s is a column already; name the stacked key something ",
        "else."), paste(sQuote(taken), collapse = ", ")))
    }
    bad <- intersect(vars, hierarchy)
    if (length(bad)) {
      .ard_stop(sprintf(paste0(
        "`stack`: %s is in `hierarchy`.  A hierarchy's levels nest; only ",
        "subgroups stack."), paste(sQuote(bad), collapse = ", ")))
    }
    gone <- setdiff(vars, names(d))
    if (length(gone)) {
      .ard_stop(sprintf(paste0(
        "`stack`: no key %s in this ARD.\n  Keys: %s"),
        paste(sQuote(gone), collapse = ", "),
        paste(setdiff(names(d), .ard_structural()), collapse = ", ")))
    }
    set <- matrix(vapply(vars, function(v) !is.na(d[[v]]), logical(nrow(d))),
                  nrow = nrow(d), dimnames = list(NULL, vars))
    has <- apply(set, 1L, function(r) paste(sort(vars[r]), collapse = "\r"))
    lkey <- vapply(layers, function(l) paste(sort(l), collapse = "\r"), "")
    which_layer <- match(has, lkey)
    lost <- nzchar(has) & is.na(which_layer)
    if (any(lost)) {
      combo <- strsplit(has[lost][1L], "\r", fixed = TRUE)[[1L]]
      .ard_stop(sprintf(paste0(
        "`stack`: rows have %s set together, and no layer says so.\n",
        "  Add the crossed layer %s to `stack = list(%s = list(...))`, ",
        "or drop those rows."),
        paste(sQuote(combo), collapse = " and "), .ard_vec_text(combo), nm))
    }
    var <- rep(NA_character_, nrow(d))
    lvl <- rep(NA_character_, nrow(d))
    lv_order <- character(0)
    # stack_nest = TRUE: a crossed layer's outer levels in a key of their
    # own, `<name>_outer`, its innermost in `<name>_level`
    outer <- rep(NA_character_, nrow(d))
    inner <- rep(NA_character_, nrow(d))
    out_order <- character(0)
    in_order <- character(0)
    for (j in seq_along(layers)) {
      l <- layers[[j]]
      hit <- !is.na(which_layer) & which_layer == j
      if (!any(hit)) next
      var[hit] <- paste(l, collapse = sep)
      parts <- lapply(l, function(v) as.character(d[[v]][hit]))
      lvl[hit] <- do.call(paste, c(parts, sep = sep))
      # each variable's own order, the first variable turning slowest
      own <- lapply(seq_along(l), function(k) {
        v <- d[[l[k]]]
        seen <- unique(parts[[k]])
        if (is.factor(v)) intersect(levels(v), seen) else .ard_first_seen(seen)
      })
      grid <- do.call(expand.grid, c(rev(own), stringsAsFactors = FALSE))
      prod <- do.call(paste, c(rev(as.list(grid)), sep = sep))
      lv_order <- c(lv_order, prod[prod %in% lvl[hit]])
      k <- length(l)
      inner[hit] <- parts[[k]]
      in_order <- c(in_order, own[[k]])
      if (k > 1L) {
        outer[hit] <- do.call(paste, c(parts[-k], sep = sep))
        og <- do.call(expand.grid, c(rev(own[-k]), stringsAsFactors = FALSE))
        op <- do.call(paste, c(rev(as.list(og)), sep = sep))
        out_order <- c(out_order, op[op %in% outer[hit]])
      }
    }
    names_used <- vapply(layers, paste, "", collapse = sep)
    d[[out[1L]]] <- .ard_as_factor(var, names_used[names_used %in% var])
    if (isTRUE(nest)) {
      oc <- paste0(nm, "_outer")
      if (oc %in% names(d)) {
        .ard_stop(sprintf("`stack_nest`: '%s' is a column already.", oc))
      }
      d[[oc]] <- .ard_as_factor(outer, unique(out_order))
      d[[out[2L]]] <- .ard_as_factor(inner, unique(in_order))
    } else {
      d[[out[2L]]] <- .ard_as_factor(lvl, unique(lv_order))
    }
  }
  d
}

# normalize_ard(combine = ): each name a new name, each element the
# variables the data keeps apart that the table reads as one (ADaM's
# ATOXGRL and ATOXGRH, the grade in each direction).  Renaming only: an
# old name in `variable` becomes the new one, and the old key columns
# fold into one under the new name, at the first one's place, with the
# union of their levels.  A row can hold one of them, never two.  Returns
# the frame and what normalize_ard() keeps beside it, renamed alike.
.ard_combine_keys <- function(d, combine, keys, hierarchy, fct_levels,
                              ignored, stack_names = NULL) {
  el_ok <- function(v) is.character(v) && length(v) >= 2L && !anyNA(v) &&
    all(nzchar(v)) && !anyDuplicated(v)
  nms <- names(combine)
  if (!is.list(combine) || !length(combine) || is.null(nms) || anyNA(nms) ||
      !all(nzchar(nms)) || !all(vapply(combine, el_ok, NA))) {
    .ard_stop(paste0(
      "`combine` is a named list: a new name and the two or more variables ",
      "read under it:\n  `combine = list(worst_gr = c(\"ATOXGRL\", ",
      "\"ATOXGRH\"), base_gr = c(\"BTOXGRL\", \"BTOXGRH\"))`."))
  }
  twice <- unique(nms[duplicated(nms)])
  if (length(twice)) {
    .ard_stop(sprintf("`combine`: the new name %s is given twice.",
                      paste(sQuote(twice), collapse = ", ")))
  }
  olds <- unlist(combine, use.names = FALSE)
  twice <- unique(olds[duplicated(olds)])
  if (length(twice)) {
    .ard_stop(sprintf(paste0(
      "`combine`: %s is in two elements; a variable is read under one ",
      "name."), paste(sQuote(twice), collapse = ", ")))
  }
  bad <- intersect(olds, hierarchy)
  if (length(bad)) {
    .ard_stop(sprintf(paste0(
      "`combine`: %s is in `hierarchy`.  A hierarchy's levels nest; only ",
      "variables kept apart side by side combine."),
      paste(sQuote(bad), collapse = ", ")))
  }
  vars <- .ard_first_seen(d$variable)
  gone <- setdiff(olds, c(keys, vars))
  if (length(gone)) {
    .ard_stop(sprintf(paste0(
      "`combine`: no variable %s in this ARD.\n  Variables and keys: %s"),
      paste(sQuote(gone), collapse = ", "),
      paste(unique(c(vars, keys)), collapse = ", ")))
  }
  # (a stacked key's columns too: `stack` comes after and adds them)
  stacked <- if (length(stack_names)) {
    c(outer(stack_names, c("", "_level", "_outer"), paste0))
  }
  taken <- intersect(nms, c(names(d), vars, stacked))
  if (length(taken)) {
    .ard_stop(sprintf(paste0(
      "`combine`: %s is a column, a variable or a stacked key already; ",
      "name the combined variable something else."),
      paste(sQuote(taken), collapse = ", ")))
  }
  for (nm in nms) {
    old <- combine[[nm]]
    # (a key's own tabulation has its column set too: one value, not two)
    has <- vapply(old, function(v) {
      own <- !is.na(d$variable) & d$variable == v
      if (v %in% keys) own | !is.na(d[[v]]) else own
    }, logical(nrow(d)))
    has <- matrix(has, nrow = nrow(d))
    two <- which(rowSums(has) > 1L)
    if (length(two)) {
      both <- old[has[two[1L], ]]
      .ard_stop(sprintf(paste0(
        "`combine = list(%s = %s)`: %d rows have values of %s together, ",
        "and a row is read under one name.\n  Combine variables the data ",
        "keeps apart (one direction's grade or the other's), or drop those ",
        "rows."), nm, .ard_vec_text(old), length(two),
        paste(sQuote(both), collapse = " and ")))
    }
    # the variable column: an old name read as the new one
    d$variable[!is.na(d$variable) & d$variable %in% old] <- nm
    # its levels' declared order, the union in the order written
    lv <- unique(unlist(fct_levels[intersect(old, names(fct_levels))],
                        use.names = FALSE))
    fct_levels <- fct_levels[setdiff(names(fct_levels), old)]
    if (length(lv)) fct_levels[[nm]] <- lv
    # the key columns: folded into one, at the first one's place
    ks <- intersect(old, keys)
    if (length(ks)) {
      val <- rep(NA_character_, nrow(d))
      for (k in ks) {
        put <- !is.na(d[[k]])
        val[put] <- as.character(d[[k]][put])
      }
      fac <- vapply(ks, function(k) is.factor(d[[k]]), NA)
      col <- if (any(fac)) {
        lev <- unique(unlist(lapply(ks, function(k)
          if (is.factor(d[[k]])) levels(d[[k]]) else .ard_first_seen(d[[k]]))))
        .ard_as_factor(val, lev)
      } else val
      at <- match(ks[1L], names(d))
      d[[ks[1L]]] <- col
      names(d)[at] <- nm
      d <- d[, setdiff(names(d), ks[-1L]), drop = FALSE]
      keys[keys == ks[1L]] <- nm
      keys <- setdiff(keys, ks[-1L])
    }
    # the discards report, by the new name
    if (!is.null(ignored) && any(ignored$variable %in% old)) {
      ignored$variable[ignored$variable %in% old] <- nm
      k <- paste(ignored$variable, ignored$context, ignored$stat_name,
                 ignored$reason, sep = "\r")
      n <- tapply(ignored$rows, factor(k, unique(k)), sum)
      ignored <- ignored[!duplicated(k), , drop = FALSE]
      ignored$rows <- as.integer(n[k[!duplicated(k)]])
      ignored <- .ard_ignored_bind(ignored)
    }
  }
  list(d = d, keys = keys, fct_levels = fct_levels, ignored = ignored)
}


# ============================================================================
#  widen_ard()
# ============================================================================

# Resolve a (possibly named) reference vector into a list of
# list(out = <output column name>, ref = <source column name>).
.ard_refs <- function(x, d, what) {
  if (is.null(x) || !length(x)) return(list())
  nms <- names(x)
  out <- vector("list", length(x))
  for (i in seq_along(x)) {
    ref <- as.character(x[[i]])
    # an unnamed internal reference (".label", ".depth") loses its dot, so the
    # default output column is `label`, not `.label`
    nm  <- if (!is.null(nms) && nzchar(nms[i])) nms[i] else sub("^[.]", "", ref)
    if (!ref %in% names(d)) {
      # the commonest slip: naming the analysed variable, whose levels
      # normalize_ard() puts in `.label` rather than in a column of its own.
      # `levels` does take that name, so the two arguments look inconsistent
      # unless the message says why.
      if ("variable" %in% names(d) && ref %in% d$variable) {
        .ard_stop(sprintf(paste0(
          "`%s`: '%s' is an analysis variable, not a key, so normalize_ard() ",
          "puts its levels in `.label`, not in a column named '%s'. Write ",
          "`.label` here. (`levels` does take '%s' -- it keys on the analysis ",
          "variable to order that variable's rows in the label column.)"),
          what, ref, ref, ref))
      }
      avail <- paste(setdiff(names(d), c(".overall", ".key_own")), collapse = ", ")
      # `.label` is normalize_ard()'s own column.  Asking a frame that never
      # went through it to produce one is a different mistake from naming a
      # column that is simply misspelt, and the fix is different too: say
      # which column carries the row identity.  Nothing can guess that.
      if (identical(ref, ".label") && !".label" %in% names(d)) {
        .ard_stop(paste0(
          "`", what, "`: this frame has no `.label`, which is the column ",
          "normalize_ard() adds.\n",
          "  A long frame of statistics built any other way has to say which ",
          "column\n  carries the row identity:\n",
          "    ", what, " = c(row = \"<column>\")\n",
          "  Available: ", avail))
      }
      .ard_stop(sprintf("`%s`: no column '%s' in the normalized ARD. Available: %s",
                        what, ref, avail))
    }
    out[[i]] <- list(out = nm, ref = ref)
  }
  .ard_warn_positional(vapply(out, function(z) z$ref, ""), d, what)
  out
}

# `group1_level` is a POSITION, not a variable.  cards fills the group columns
# in the order each summary was asked for, so once several summaries are
# stacked the same analysis variable can sit at `group1` in one block and
# `group2` in another.  Reading the position then splits one treatment arm
# across two table columns and invents columns for whatever else landed there.
#
# But reading a position is not wrong by itself, and a subgroup table shows
# why: its rows are "which subgroup variable" by "which level of it", so
# `rows = c(grp1 = "group2", grp2 = "group2_level")` is the *point* -- `group2`
# holding ten variables is the table, not a mistake.  What is dangerous is
# taking the LEVEL without the NAME, because then levels of different variables
# land in one key with nothing to tell them apart.
#
# So warn only when the level column is read and its name column is not, and
# only when that position really does hold more than one variable.
.ard_warn_positional <- function(refs, d, what) {
  fired <- FALSE
  for (ref in unique(refs)) {
    if (!grepl("^group[0-9]+_level$", ref)) next
    g <- sub("_level$", "", ref)
    if (!g %in% names(d) || g %in% refs) next
    vars <- .ard_first_seen(d[[g]])
    if (length(vars) < 2L) next
    warning(sprintf(
      paste0("`%s = \"%s\"` reads a POSITION: `%s` holds %d different ",
             "variables in this ARD (%s),\n",
             "so levels of different variables end up in the same key.\n",
             "  If that is deliberate -- a row group of \"which variable\" and ",
             "\"which level\" -- name the\n",
             "  variable column too, e.g. `%s = c(..., \"%s\", \"%s\")`.\n",
             "  Otherwise name the variable you mean; see list_ard_keys()."),
      what, ref, g, length(vars),
      paste(sQuote(utils::head(vars, 6)), collapse = ", "),
      what, g, ref), call. = FALSE)
    fired <- TRUE
  }
  invisible(fired)
}

#' Turn a normalized ARD into a wide table data.frame
#'
#' Step two of the ARD conversion.  `widen_ard()` takes the long table from
#' [normalize_ard()] (possibly after you have added rows of your own), builds
#' one character cell per template, and pivots the column keys across.
#'
#' One ARD record becomes one table row.  Layouts that put a single record on
#' two printed lines are deliberately out of scope -- do those afterwards, on
#' the returned data frame.
#'
#' @param x A data frame from [normalize_ard()].
#' @param cols Column keys, outermost first.  Multiple keys are pasted with
#'   `sep`, producing the `"Placebo____Day 1"` names that
#'   [rtftable()]'s `col_header` already reads as a spanning header.  May be
#'   named, in which case the name is ignored for the column text.  Left
#'   out (or `NULL`) when the ARD has no group to spread (one arm, a single
#'   cohort): the table is one column, `All`, its N the ARD's total
#'   ([cards::ard_total_n()]) for a header's `{n}`.  An ARD that has a group
#'   needs it named.
#' @param rows Row keys, in output order -- **any** column of the normalized
#'   frame, not a fixed one.  A named vector renames them.
#'   \describe{
#'     \item{Which column}{The ARD's own `variable` when the row groups are
#'       the analysis variables (a demographics table), or a grouping
#'       variable's name when they are not (`"AEBODSYS"`).}
#'     \item{Names}{The name is only the output column's name:
#'       `rows = c(group = "variable")` and `rows = c(group1 = "AEBODSYS")`
#'       differ in *what* they group by, not in kind.}
#'     \item{Left `NULL`}{On a flat ARD carrying more than one analysis
#'       variable, it defaults to `c(group = "variable")`, since that is the
#'       only thing left to group those rows by.  One analysis variable, or
#'       any `hierarchy`, leaves it empty.}
#'     \item{A formula}{A **formula** element is a template here too, which
#'       is how a constant row-group heading stops needing a `mutate()` of
#'       its own: `rows = c(param = "PARAM", grp = ~ "Worst Post-Baseline
#'       Values")`.  A bare string is still a column name, so nothing
#'       already written changes meaning.}
#'   }
#' @param label Source of the row label, as a single (optionally named)
#'   reference.  Default `".label"`, which [normalize_ard()] sets to the
#'   deepest hierarchy value, or to `variable_level` when there is no
#'   hierarchy.
#'   \describe{
#'     \item{`NULL`}{drops the label column, which is what you want when
#'       every `cells` entry is named.  It leaves the label out of the row
#'       identity altogether, so two rows told apart only by a row index
#'       collide.}
#'     \item{`NA`}{builds the column, uses it to tell the rows apart, and
#'       then **drops it**: a recipe whose names are a row index --- `"1"`
#'       for an estimate line and `"2"` for the confidence interval under it
#'       --- needs them to separate two rows of one record, and does not
#'       want a column of 1s and 2s in the result.}
#'     \item{A formula}{An element that is a **formula** is a template over
#'       the record rather than a column name, and the chain works as
#'       `cells` does: the first element whose guard holds wins, and
#'       `~ "..."` is the unguarded one.  Inside a template `{column}`
#'       interpolates, and `{.label}` is the label this row would otherwise
#'       carry.  So indenting the severities under `Any` is a rule rather
#'       than a `paste0()` on `.label`: `label = c(.label %in% c("Mild",
#'       "Severe") ~ "  {.label}", ~ "{.label}")`.}
#'   }
#' @param cells The cell recipes.  A **character vector** is one recipe, used
#'   for every variable:
#'   * `"{n} ({p})"` -- one row, labelled from `label`;
#'   * `c("{n} ({p})", "{n}")` -- one row, the first template that resolves;
#'   * `c(n == 0 ~ "0", "{n} ({p})")` -- the same chain, its first element
#'     **guarded**: a `condition ~ template` element applies only when the
#'     condition holds, so a guard that is false and a template that has no
#'     value for one of its tokens fail the same way, and the chain moves on.
#'     The condition is ordinary R, evaluated with the record's statistics
#'     by name (`n`, `p`, `mean`, ...) plus its own columns (`variable`,
#'     `.label`, `.depth`, `.kind` and the keys), and it may name the
#'     caller's variables too;
#'   * `c("Mean (SD)" = "{mean} ({sd})", "Min, Max" = "{min}, {max}")` -- one
#'     row per element, the name being the row label.  A named row is one
#'     row for the whole variable, so on a variable with several levels (a
#'     categorical summary, its levels in the label) it stops with an error
#'     naming the variable rather than keep one level; an unnamed element
#'     there gives one row per level, labelled from `label`.
#'
#'   A **list** is instead a map, looked up by analysis variable, then by
#'   `context`, then by the structural kind, then by `"default"`; each of its
#'   elements is a recipe of the three shapes above.  The container decides:
#'   `c("Mean (SD)" = ..., "Min, Max" = ...)` is a two-row recipe, while
#'   `list(continuous = ..., categorical = ...)` is a map.  A list with no
#'   names is a chain, which is what `c()` returns once a guard is in it.
#'   For a named row whose value is itself a chain, use [cell_rows()].
#'
#'   Statistics no template names are simply not read, which is how an ARD
#'   that also carries `method`, `alternative`, `conf.level` or a p-value
#'   converts without any filtering.
#'
#'   See [ard-tables] for the `{token:spec}` grammar.
#' @param stat_groups The statistics in named groups, as a named list
#'   (`list(n = "N", orr_ci = c("n", "estimate", "conf.low", "conf.high"))`).
#'   `NULL` (default): no groups.  [plan_stat_groups()] is the plan's
#'   spelling.
#'   \describe{
#'     \item{`.stat_group`}{Each row gets its group in a key `.stat_group`,
#'       which `cols` or `rows` name like any other (`cols = c("ARM",
#'       ".stat_group")`: one record's N in one column, its rate and
#'       interval in the next).}
#'     \item{`cells`}{A `cells` map may be keyed by a group's name (looked up
#'       after the analysis variable).}
#'     \item{Not in a group}{A statistic in no group is not read.}
#'     \item{Scope}{The options `.variables` and `.others` scope it (see
#'       [plan_stat_groups()]).}
#'   }
#' @param filter Rows dropped by a condition over their records:
#'   `list(conds = list(quote(p >= 0.05)), any = TRUE, parents = "keep")`.
#'   [plan_filter()] is the plan's spelling, and says the rules.  `NULL`
#'   (default): every row.
#' @param show_keys Row keys whose own tabulation stays in the body ---
#'   their counts as a variable's --- instead of only the header's: what
#'   [table_plan()]'s `show_keys` says.  `NULL` (default): none.
#' @param compare Columns read from the ARD's comparison records --- the
#'   column key with no value, in an analysis the body does not have (a
#'   test's p-value, a difference and its CI) --- put on the row of the
#'   record's variable: `list(cols = list(p = "{p.value:.3f}"), by = NULL,
#'   position = "last")`.  [plan_compare()] is the plan's spelling, and its
#'   documentation says where a record goes.  `NULL` (default): none, and
#'   the records are left out as rows with no value of the column key.
#' @param stats `"cells"` (default) builds character cells from `cells`.
#'   `"rows"` ignores `cells` and gives every statistic its own row, labelled
#'   with `stat_label` -- the shape a PK concentration table wants.
#' @param value Which of the ARD's two values `stats = "rows"` puts in the
#'   cell: the raw numeric `"stat"` (the default, so the table can still be
#'   aligned with [set_decimal_split()]) or `"stat_fmt"`, the string
#'   \pkg{cards} already formatted.  Ignored when `stats = "cells"`, where the
#'   template says which it wants, token by token.
#' @param levels Named list of level orders, e.g.
#'   `list(TRT01P = c("Placebo", "Drug"), AGEGR = c("<65", ">=65"))`.  A name
#'   may be
#'   * a **column key** -- it then fixes the order of the spread columns, which
#'     is what keeps a hand-written `col_header` over the arm it names;
#'   * a **row key**, by either its source column or its renamed output column
#'     -- it becomes a factor and drives the row sort;
#'   * an **analysis variable** -- it orders that variable's rows in the label
#'     column, without your having to know what the label column is called.
#'     Variables you leave out keep their `cells` templates' order.
#'   * `variable` itself -- a row key like any other:
#'     `levels = list(variable = c("AGE", "SEX"))` orders the analysis
#'     variables.
#'
#'   The levels order what the ARD has; they make no row or column.  A value
#'   they name that the ARD does not have (by its value or as `labels` prints
#'   it) is said in a message, whatever `notes` says: a level shown with no
#'   record has to be in the ARD -- a factor's level, as the study's code
#'   list applied when the ARD is made gives, which cards counts as 0.
#' @param labels Named character vector recoding key *values* to display
#'   text, e.g. `c(AGE = "Age (years)", SEX = "Sex [n (\%)]")`.
#'   \describe{
#'     \item{Text only}{The order is `levels`' or the data's, never the order
#'       the labels are written in.}
#'     \item{Every element named}{The two-parallel-vector spelling works just
#'       as well -- `stats::setNames(group_labels, group_vars)` -- but note
#'       that `setNames()` gives an element an `NA` name rather than
#'       complaining when the two vectors are different lengths, so that
#'       entry would never apply; every element must be named, and an
#'       unnamed one is an error here rather than a silent omission.}
#'     \item{One dictionary, or one for each axis}{One vector is one
#'       dictionary for the **whole table**, and the same value can mean two
#'       things on the two axes --- a shift table's `"0"` is `"Grade 0"` down
#'       the side and `"Baseline 0"` across the top.  Scope it the way
#'       `levels` already is, with a **list keyed by column**, matched on the
#'       output name then the source name, with `.default` covering the
#'       rest.}
#'     \item{An analysis variable}{A scope may name an **analysis variable**
#'       too: `labels = list(SEX = c(F = "Female", M = "Male"))` recodes that
#'       variable's levels in the label column, as `levels = list(SEX =
#'       c("M", "F"))` orders them (the order is written in the values, the
#'       label column prints the text).  Its entry under the variable's own
#'       name is the variable's label: `SEX = c(SEX = "Sex", F = "Female", M
#'       = "Male")`.}
#'   }
#'   ```r
#'   labels = list(BGRADE = c("0" = "Baseline 0"),
#'                 WORST  = c("0" = "Grade 0"))
#'   ```
#' @param sort `FALSE` (default) moves a row only where somebody
#'   **declared** an order.  A key is a factor exactly when `levels`,
#'   `labels` or the data itself made it one --- and making a column a
#'   factor is how a table says what its order is --- so a factor key is
#'   sorted on, and so is the label column when `levels` gave it an
#'   order.  Everything else stays where the data put it, and a declared
#'   order nested inside a plain key's block sorts within that block.
#'   Nothing is ever alphabetised behind your back.  (The cells are
#'   gathered by their key before this, so a block is whole either way;
#'   what is left is where the blocks sit.)
#'
#'   **Usually you write nothing here, or you name the keys.**  A
#'   **character vector** names them, in priority order, each optionally
#'   prefixed `-` for descending.  `TRUE` is the third, rarer answer: it
#'   **groups**, bringing a plain key's separate blocks together in the
#'   order they first appear, which no list of keys says without also
#'   choosing an order for them:
#'   \describe{
#'     \item{`".overall"`}{the hierarchical-overall rows (an `Any TEAE` block)
#'       first.}
#'     \item{`".depth"`}{a level's own summary row before the rows nested
#'       under it.}
#'     \item{a column}{any row key or the label column, by its output name.
#'       A group's own row (the lower key empty) comes first in the group,
#'       the key ascending or descending.}
#'     \item{`"levels(<key>)"`}{the values [plan_levels()] names for that row
#'       key first, in its order; the others tie, for the keys that follow
#'       (all tie when it names none): `plan_levels(soc = "Any TEAE")` with
#'       `c("levels(soc)", "-n@soc", "soc")` keeps that block first and the
#'       other SOCs by their count.}
#'     \item{a statistic}{that statistic totalled across the spread columns --
#'       what a descending-frequency AE table sorts on.}
#'     \item{`"<stat>[<col>]"`}{that statistic in **one** spread column:
#'       `"-n[Total]"`, `"-n[Placebo]"` (a level of the outer column key
#'       takes its columns, `Placebo____F` and `Placebo____M`).}
#'     \item{`"<stat>@<key>"`}{the statistic of the **group's own** row ---
#'       the row key's summary, its shallowest row --- carried to every row
#'       of the group: `"-n@soc"` orders the SOCs by their own count and
#'       keeps each SOC's PTs with it, two SOCs of the same count too (the
#'       group itself breaks the tie).  Both at once: `"-n@soc[Total]"`.
#'       An overall row keeps its own number.}
#'     \item{`"max(<stat>)"`, `"min(<stat>)"`}{the statistic's **largest**
#'       (smallest) value across the spread columns instead of their total:
#'       `"-max(n)"` puts first the rows most frequent in any arm.  With
#'       the forms above: `"-max(n)@soc"`, `"-max(n)[Placebo]"`.
#'       `"sum(n)"` is `"n"`.}
#'     \item{a comparison's statistic}{a statistic of the comparison
#'       records [plan_compare()] places (a difference between two arms,
#'       `"-estimate"`), on the row it lands on: the rows by the arms'
#'       difference.  `"-estimate[<comparison>]"` picks one when
#'       `plan_compare(by = )` names them; `"-estimate@soc"` carries a SOC's
#'       own difference to its PTs.  A statistic the body has is the
#'       body's.}
#'   }
#'   Without `-` a key is ascending (`"n"`, `"max(n)"`: the fewest first).
#'   So `sort = c(".overall", "soc", ".depth", "-n", "term")` is the whole of
#'   an AE table's row order, and needs neither `sort_stat` nor an `arrange()`
#'   afterwards; `c(".overall", "-n@soc", "soc", ".depth", "-n")` puts the
#'   SOCs in descending order of their own count.  Ties go to the keys that
#'   follow.
#' @param sep Separator pasted between multiple `cols` keys.
#' @param rounding Tie-breaking rule for `{x:.1f}`-style tokens: `"r"` or
#'   `"sas"`.  `NULL`, the default, reads `getOption("rtfreporter.rounding")`
#'   --- the package's one rule, base R's half-to-even unless the study set
#'   `"sas"` once.  It does **not** reach `{x}` or `{x:stat_fmt}`, which take
#'   a string \pkg{cards} already rounded (half away from zero, as it
#'   happens).  See [round_num()].
#' @param sort_stat Name of a statistic to total across the spread columns and
#'   attach as a numeric `.sort_stat` column -- what a descending-frequency AE
#'   table sorts on.  `NULL` (default) adds nothing.
#' @param na Value to put in a cell no template could fill: one string, or
#'   `NA` (the default) for an empty cell.  No effect with
#'   `stats = "rows"` and `value = "stat"`: that table is numeric, and its
#'   empty cells are `NA`.
#' @param notes Report what was **not** used.  Every stage discards ARD rows
#'   -- the `attributes` and `total_n` rows, the key variables' own
#'   tabulations, rows with no value for a `cols` key, and every statistic no
#'   template named -- and discarding them in silence is how a mis-typed
#'   `cells` looks exactly like a correct one.
#'   \describe{
#'     \item{`TRUE`}{(default) prints a summary.}
#'     \item{`FALSE`}{says nothing.}
#'     \item{`"attr"`}{also attaches the per-variable detail as the
#'       `"ard_ignored"` attribute.  It is not attached by default because
#'       the result is a plain data frame that you will compare against
#'       whatever you built before, and an extra attribute makes
#'       `all.equal()` report a difference that is not in the table.}
#'     \item{`"applied"`}{adds the other half: **which template produced each
#'       cell**, with the guard that let it through when it had one.  A bare
#'       template is its own explanation, but a guarded chain is not --- the
#'       finished cell cannot tell you which of its three candidates you got
#'       --- so this is the companion to `cells` guards rather than a
#'       general-purpose log.}
#'   }
#'
#' @return A data frame: the `rows` columns, the label column, then one column
#'   per column key.
#'
#'   A cell prints one value.  When records of **different** values reach
#'   one cell -- the ARD has a key (a `SITE` beside `cols = "TRT"`) that
#'   neither `cols` nor `rows` names -- the first record's value is the one
#'   kept, and `widen_ard()` **warns** that the others are dropped, naming the
#'   key(s) the records differ in, the cell (its row and column) and the values.
#'   Add that key to `rows` (or `cols`), or filter the ARD, to have them
#'   apart.  The same value twice is one value and says nothing.  The warning is
#'   not `notes`: `notes = FALSE` silences the report of unused ARD rows, not
#'   this one, because these are numbers the table does not carry.  An ARD read
#'   by a position (`group1_level` over stacked blocks) keeps to its own
#'   warning, and reading a position with its name column is quiet.
#'
#' @examples
#' if (requireNamespace("cards", quietly = TRUE)) {
#'   ard <- cards::ard_stack(
#'     cards::ADSL, .by = ARM,
#'     cards::ard_summary(variables = AGE),
#'     cards::ard_tabulate(variables = SEX))
#'   normalize_ard(ard) |>
#'     widen_ard(cols = "ARM", rows = c(group = "variable"),
#'               cells = list(AGE = c("Mean (SD)" = "{mean:.1f} ({sd:.2f})"),
#'                            SEX = "{n} ({p:.1f%})"),
#'               notes = FALSE)
#' }
#'
#' @seealso [normalize_ard()], `plan_template(form = "widen")`
#' @export
widen_ard <- function(x, cols, rows = NULL, label = ".label",
                       cells = "{n} ({p})", stats = c("cells", "rows"),
                       value = c("stat", "stat_fmt"),
                       levels = NULL, labels = NULL, sort = FALSE,
                       sep = "____",
                       rounding = NULL,
                       sort_stat = NULL, na = NA_character_, notes = TRUE,
                       stat_groups = NULL, compare = NULL, show_keys = NULL,
                       filter = NULL) {
  stats <- match.arg(stats)
  value <- match.arg(value)
  rounding <- .rounding_type(rounding)
  # a records plan, table_plan(value = ): one record a cell (#835)
  one_record <- isTRUE(attr(x, ".ard_records", exact = TRUE))
  if (!(isTRUE(notes) || isFALSE(notes) ||
        (is.character(notes) && length(notes) == 1L && notes %in% c("attr", "applied")))) {
    .ard_stop("`notes` must be TRUE, FALSE, \"attr\" or \"applied\".")
  }
  # one text for an empty cell (or NA): not the last of a vector, not NULL
  if (length(na) != 1L || !(is.character(na) || is.na(na))) {
    .ard_stop("`na` is one text, what a cell no template could fill shows (or NA).")
  }
  # one column reference; a chain of templates is a list of formulas
  if (is.character(label) && length(label) > 1L) {
    .ard_stop("`label` is one column, optionally named (`c(Parameter = \".label\")`), or NULL / NA.")
  }
  # No column key: one column, "All", when the ARD has no group to spread
  # (one arm, a single cohort).  A group the ARD has is named in `cols`.
  one_column <- missing(cols) || is.null(cols)
  if (one_column) {
    free <- .ard_free_keys(as.data.frame(x, stringsAsFactors = FALSE), rows, label)
    if (length(free)) {
      .ard_stop_missing("cols", sprintf(paste0(
        "`cols` is required: the ARD has %s to spread; name the column keys ",
        "(cols = \"%s\")."), paste(sQuote(free), collapse = ", "), free[1L]))
    }
    cols <- ".all"
  }
  # `stats = "rows"` lays the statistic out as a row and puts a value straight
  # in the cell, so which of the ARD's two values that is has to be sayable:
  # the raw numeric `stat` (the default -- a PK table is formatted later, by
  # set_decimal_split()) or cards' already-formatted `stat_fmt`.
  rows_numeric <- identical(stats, "rows") && identical(value, "stat")
  d <- as.data.frame(x, stringsAsFactors = FALSE)
  if (one_column) d$.all <- "All"

  if (!".kind" %in% names(d) && all(c("variable", "variable_level") %in% names(d))) {
    d$.kind <- .ard_kind(d)
  }

  .ard_check_named(labels, "labels")
  if (is.list(labels)) {
    for (k in names(.ard_labels_split(labels)$scopes)) {
      .ard_check_named(labels[[k]], paste0("labels$", k))
    }
  }
  .ard_check_named(levels, "levels")

  if (!inherits(x, "ard_long") &&
      !any(c(".label", ".kind", "stat_name") %in% names(d))) {
    .ard_stop(paste0(
      "`x` does not look like a normalize_ard() result: it has none of\n",
      "  `.label`, `.kind`, `stat_name`.  Pass the ARD through\n",
      "  normalize_ard() first."))
  }

  # A long frame that nobody built with cards -- a statistician's own
  # summary, keyed how they liked -- carries `stat_name` and `stat` and
  # nothing else this function names.  Reading a column that is not there
  # gave an internal R error ("attempt to select less than one element")
  # rather than a message, because `d$variable` is NULL and `NULL[1L]` is
  # not a value the cell lookup can key on.  Supplying the optional ones as
  # NA makes that lookup fall through to the kind or default entry, which
  # is exactly what such a frame wants, and costs a cards ARD nothing.
  for (cn in c("variable", "context", "stat_fmt", "stat_label")) {
    if (!cn %in% names(d)) d[[cn]] <- NA_character_
  }

  # a value `levels` names that the ARD does not have: said, never made --
  # the levels order what is there; a level shown with no record has to be
  # in the ARD (a factor's level: the study's code list applied when it is
  # made, which cards counts as 0).  Not `notes`: those are the ARD's rows
  # no cell reads; this is the caller's own word.
  # A records plan's column key is the exception (#1204): there each level
  # `levels` names is a column, an empty one where no record has it.
  # plan_compare(by = )'s levels name its columns when the ARD has no
  # comparison record (#1181), so they are no absent value then.
  lv_note <- levels
  cby <- if (is.list(compare)) compare$by
  if (is.character(cby) && length(cby) == 1L && cby %in% names(lv_note) &&
      (!cby %in% names(d) || all(is.na(d[[cby]])))) {
    lv_note[[cby]] <- NULL
  }
  if (length(lv_note)) {
    .ard_levels_absent_note(d, lv_note, labels, empty_cols = if (one_record)
      setdiff(c(names(cols), as.character(unlist(cols, use.names = FALSE)), ""), c("", ".stat_group")))
  }

  # A key variable's own tabulation is kept by normalize_ard() for the
  # column header to read, and is no cell of the body.  Flip `.key_own` to
  # FALSE to have it spread after all.
  own_ignored <- NULL
  if (length(show_keys)) {
    ck <- intersect(show_keys, as.character(unlist(cols, use.names = FALSE)))
    if (length(ck)) {
      .ard_stop(sprintf(paste0(
        "`show_keys`: %s is a column key; its own counts are the columns' ",
        "populations,
  not rows.  Name the row keys whose distribution the ",
        "table shows."), paste(sQuote(ck), collapse = ", ")))
    }
  }
  if (".key_own" %in% names(d)) {
    # show_keys: a key the table also shows as a variable -- SEX's own n (%)
    # beside the SEX subgroups of another analysis -- stays in the body
    own <- d$.key_own %in% TRUE & !(d$variable %in% show_keys)
    own_ignored <- .ard_tally(d[own, , drop = FALSE],
                              "a key variable's own tabulation")
    d <- d[!own, , drop = FALSE]
  }

  # The comparison records (plan_compare()): the column key without a
  # value -- a test across the arms, a difference between two -- in a
  # context the body does not have, so the overall rows a Total column
  # reads (the same analysis without `by`) stay where they are.  Split off
  # before anything else reads `d`; placed on the finished rows below.
  cmp_d <- NULL
  if (!is.null(compare)) {
    compare <- .ard_compare_spec(compare)
    ckeys <- setdiff(as.character(unlist(cols, use.names = FALSE)), ".stat_group")
    ckeys <- intersect(ckeys, names(d))
    if (length(ckeys)) {
      nokey <- Reduce(`|`, lapply(ckeys, function(k) is.na(d[[k]])))
      body_ctx <- unique(d$context[!nokey])
      at <- nokey & !(d$context %in% body_ctx) &
        !(d$variable %in% "..ard_total_n..")
      cmp_d <- d[at, , drop = FALSE]
      d <- d[!at, , drop = FALSE]
      # a comparison record is an ARD row: its variable and its statistic's
      # name.  Rows with neither are not an ARD's (an analysis that returned
      # a plain data frame, bound into the ARD): said here, not as an NA
      # deep in the placing (#757)
      bad <- is.na(cmp_d$variable) | is.na(cmp_d$stat_name)
      if (any(bad)) {
        rows <- cmp_d[bad, , drop = FALSE]
        filled <- names(rows)[vapply(rows, function(v) any(!is.na(unlist(v))), NA)]
        .ard_stop(sprintf(paste0(
          "plan_compare(): %d of the comparison records have no `variable` or no ",
          "`stat_name`.\n  A comparison record is an ARD row (variable, context, ",
          "stat_name, stat); these\n  are not an ARD's -- an analysis that returned ",
          "a plain data frame?  Their filled\n  columns: %s."),
          sum(bad), paste(utils::head(filled, 8L), collapse = ", ")))
      }
    }
  }

  # The statistics in named groups (plan_stat_groups()): the key
  # `.stat_group`, which `cols` / `rows` name like any other -- one
  # record's N in one column and its rate and interval in another, with no
  # mutate() before the table.  A statistic in no group is not read.
  sg_ignored <- NULL
  if (length(stat_groups)) {
    of <- .ard_stat_groups(stat_groups)
    op <- .ard_stat_groups_opts(stat_groups)
    inside <- if (is.null(op$variables)) rep(TRUE, nrow(d)) else
      d$variable %in% op$variables
    g <- rep(NA_character_, nrow(d))
    g[inside] <- unname(of[as.character(d$stat_name[inside])])
    if (!is.null(op$others)) g[!inside] <- op$others
    gone <- inside & is.na(g)
    sg_ignored <- .ard_tally(d[gone, , drop = FALSE], "in no `stat_groups` group")
    d <- d[!gone, , drop = FALSE]
    d$.stat_group <- g[!gone]
    # (a record that went whole to `.others` keeps its own cell keys first:
    # BOR's n (%) is a count, not the rate it sits beside)
    d$.stat_whole <- !inside[!gone]
  }

  colrefs <- .ard_refs(cols, d, "cols")

  # With no `rows` and no hierarchy, the only thing left to group the rows by is
  # the analysis variable, and a table of several variables always wants that
  # column.  Fill it in rather than making every flat summary spell it out.
  # One variable needs no grouping column at all, so the default stays empty --
  # and neither does a hierarchy, where the hierarchy columns do the grouping.
  has_hier <- any(!is.na(d$.depth))
  if (is.null(rows) && !has_hier &&
      length(.ard_first_seen(d$variable)) > 1L) {
    rows <- c(group = "variable")
  }
  # A `rows` element that is a formula is a template over the record, not a
  # column name -- which is how a constant row-group heading ("Worst
  # Post-Baseline Values") stops needing a mutate() of its own.  A bare string
  # stays a column name, so nothing already written changes meaning.
  if (is.list(rows) || inherits(rows, "formula")) {
    parts <- as.list(rows)
    nms <- names(parts)
    if (is.null(nms)) nms <- rep("", length(parts))
    for (i in seq_along(parts)) {
      if (!inherits(parts[[i]], "formula")) next
      ch <- .ard_chain(parts[i], one_sided = TRUE)
      cn <- if (nzchar(nms[i])) nms[i] else paste0(".rowtpl", i)
      d[[cn]] <- .ard_row_texts(ch, as.list(d), nrow(d))
      parts[[i]] <- cn
      nms[i] <- cn
    }
    rows <- stats::setNames(as.character(unlist(parts)), nms)
  }
  rowrefs <- .ard_refs(rows, d, "rows")
  # `label = NA` means "these names separate the rows but are not printed".
  # A recipe whose names are a row INDEX -- "1" and "2" for the estimate line
  # and the confidence-interval line under it -- needs them to tell the two
  # rows apart, and does not want a column of 1s and 2s in the result.  The
  # column is built either way, because the row identity is made of it, and
  # dropped at the end.
  # (a chain of one formula, c(~ "x"), is a list: no NA to read there)
  drop_label <- length(label) == 1L && is.atomic(label) && is.na(label[[1L]])
  if (drop_label) label <- ".label"
  # A `label` carrying a formula is a template over the record, not a column
  # name.  Strip the templated part out, keep any plain string as the column
  # the label still comes from, and apply the template to whatever label that
  # column (or the `cells` names) produced.
  lab_chain <- NULL
  if (is.list(label) || inherits(label, "formula")) {
    parts <- if (inherits(label, "formula")) list(label) else as.list(label)
    is_f <- vapply(parts, inherits, logical(1), "formula")
    if (any(is_f)) {
      lab_chain <- .ard_chain(parts, one_sided = TRUE)
      # a plain string in the chain names the source column, so where it
      # stands the row keeps that column's label, not the string as text
      lab_chain[!is_f] <- list(list(cond = NULL, env = NULL, tpl = "{.label}"))
      plain <- parts[!is_f]
      label <- if (length(plain)) stats::setNames(
        as.character(unlist(plain)),
        names(parts)[!is_f]) else ".label"
      if (is.null(names(label)) || !nzchar(names(label)[1L])) {
        names(label) <- "label"
      }
    }
  }
  labref  <- if (is.null(label)) list() else .ard_refs(label, d, "label")
  if (!length(colrefs)) .ard_stop_missing("cols", "`cols` is required: name the key that goes across.")

  # ---- recode key values and build the ordering factors -------------------
  # An explicit `levels` entry first; otherwise the order the key's own
  # factor declared, which normalize_ard() carried over from the data.
  lev_for <- function(r) {
    lv <- if (is.null(levels)) NULL else levels[[r$out]] %||% levels[[r$ref]]
    if (is.null(lv) && is.factor(d[[r$ref]])) lv <- base::levels(d[[r$ref]])
    lv
  }
  recode <- function(v, ref = NULL, out = NULL) {
    lab <- .ard_labels_for(labels, ref, out)
    if (is.null(lab)) return(as.character(v))
    v <- as.character(v)
    hit <- !is.na(v) & v %in% names(lab)
    v[hit] <- unname(lab[v[hit]])
    v
  }

  # ---- the column key -----------------------------------------------------
  colparts <- lapply(colrefs, function(r) recode(d[[r$ref]], r$ref, r$out))
  ok <- Reduce(`&`, lapply(colparts, function(v) !is.na(v)))
  ignored <- .ard_ignored_bind(.ard_ignored_bind(
    .ard_ignored_bind(attr(x, "ard_ignored", exact = TRUE), own_ignored),
    sg_ignored),
    .ard_tally(d[!ok, , drop = FALSE], if (is.null(compare))
      "no value for a `cols` key (a test or a difference? plan_compare() places it)"
      else "no value for a `cols` key"))
  d <- d[ok, , drop = FALSE]
  colparts <- lapply(colparts, function(v) v[ok])
  colkey <- do.call(paste, c(colparts, list(sep = sep)))

  # column order: lexicographic on the ordered col keys
  col_lv <- lapply(seq_along(colrefs), function(i) {
    lv <- lev_for(colrefs[[i]])
    if (is.null(lv)) .ard_first_seen(colparts[[i]]) else
      recode(lv, colrefs[[i]]$ref, colrefs[[i]]$out)
  })
  ord_parts <- lapply(seq_along(colrefs), function(i) {
    .ard_as_factor(colparts[[i]], col_lv[[i]], ordered = TRUE)
  })
  ord_idx <- do.call(order, ord_parts)
  col_levels <- unique(colkey[ord_idx])
  # A records plan (#1204): a level `levels` names for a column key that no
  # record has is a column all the same, empty, in its place -- the study's
  # code list, as an ARD made with it has.  Only a level named in `levels`
  # (a factor's unused level is not), and only for the column keys: a row
  # key's level with no record makes no row (no empty page or group).
  if (one_record && length(levels)) {
    vals <- lapply(seq_along(colrefs), function(i) unique(colparts[[i]]))
    new_lv <- lapply(seq_along(colrefs), function(i) {
      r <- colrefs[[i]]
      if (r$ref %in% c(".all", ".stat_group")) return(character())
      lv <- if (is.null(levels)) NULL else levels[[r$out]] %||% levels[[r$ref]]
      if (is.null(lv)) return(character())
      lv <- recode(as.character(unlist(lv, use.names = FALSE)), r$ref, r$out)
      setdiff(lv[!is.na(lv)], vals[[i]])
    })
    if (any(lengths(new_lv) > 0L)) {
      grid <- expand.grid(Map(c, vals, new_lv), KEEP.OUT.ATTRS = FALSE,
                          stringsAsFactors = FALSE)
      is_new <- Reduce(`|`, lapply(seq_along(colrefs), function(i) grid[[i]] %in% new_lv[[i]]))
      grid <- grid[is_new, , drop = FALSE]
      all_parts <- lapply(seq_along(colrefs), function(i) c(colparts[[i]], grid[[i]]))
      all_key <- do.call(paste, c(all_parts, list(sep = sep)))
      o <- do.call(order, lapply(seq_along(colrefs), function(i) {
        .ard_as_factor(all_parts[[i]], col_lv[[i]], ordered = TRUE)
      }))
      col_levels <- unique(all_key[o])
    }
  }

  # plan_filter(): rows a condition drops, judged across the columns.  The
  # columns are counted first, so a column stays though its rows go.
  if (!is.null(filter)) {
    kept <- .ard_filter_keep(d, colkey, filter, rowrefs, labref)
    ignored <- .ard_ignored_bind(ignored, attr(kept, "ignored"))
    d <- d[kept, , drop = FALSE]
    colkey <- colkey[kept]
  }

  # ---- group the long rows into cells -------------------------------------
  grp_cols <- c(vapply(rowrefs, function(r) r$ref, ""), "variable", "context",
                ".kind", ".stat_group")
  grp_cols <- unique(grp_cols[grp_cols %in% names(d)])
  gid <- do.call(paste, c(lapply(grp_cols, function(k) as.character(d[[k]])),
                          list(colkey), list(sep = "\r")))

  lab_src <- if (length(labref)) as.character(d[[labref[[1]]$ref]]) else
    rep(NA_character_, nrow(d))

  pieces <- list()
  named  <- list()
  # cells that two records of different values reach (a warning, below);
  # a records plan stops on them instead, and a plan reading a position over
  # stacked blocks is quiet (see .ard_reads_position())
  lost <- list()
  lost_skip <- unique(c(vapply(c(rowrefs, colrefs, labref),
                               function(r) r$ref, "")))
  lost_off <- one_record || identical(stats, "rows") ||
    .ard_reads_position(vapply(rowrefs, function(r) r$ref, ""), d) ||
    .ard_reads_position(vapply(colrefs, function(r) r$ref, ""), d)
  note_lost <- function(s2, tpl, lab, ckey) {
    if (lost_off) return(invisible())
    z <- .ard_lost_values(s2, tpl, lost_skip, rounding)
    if (is.null(z)) return(invisible())
    rk <- vapply(seq_along(rowrefs), function(i)
      sprintf("%s = %s", rowrefs[[i]]$out,
              sQuote(as.character(s2[[rowrefs[[i]]$ref]][1L]))), "")
    cell <- paste(c(rk, if (!is.na(lab)) sprintf("%s = %s",
      if (length(labref)) labref[[1]]$out else "label", sQuote(lab))),
      collapse = ", ")
    z$cell <- cell
    z$col  <- ckey
    lost[[length(lost) + 1L]] <<- z
    invisible()
  }
  idx <- split(seq_len(nrow(d)), factor(gid, levels = unique(gid)))
  rec <- as.list(d)
  # a piece: the rows one record makes.  `first` is the record its variable
  # and row keys are read from, `dep` the one(s) its depth is
  piece <- function(lab, col, valc, tpl, guard, first, dep,
                    valn = rep(NA_real_, length(valc))) {
    n <- length(valc)
    list(lab = lab, col = rep(col, n), valn = valn, valc = valc, tpl = tpl,
         guard = guard, first = rep(first, n), dep = rep_len(dep, n))
  }
  for (ii in idx) {
    if (!length(ii)) next
    sub <- .ard_records(rec, ii)
    ckey <- colkey[ii][1L]

    if (identical(stats, "rows")) {
      labs <- if (length(labref) && !identical(labref[[1]]$ref, ".label"))
        lab_src[ii] else as.character(sub$stat_label)
      n <- length(ii)
      pieces[[length(pieces) + 1L]] <- piece(
        labs, ckey,
        valn = if (rows_numeric) suppressWarnings(as.numeric(sub$stat))
               else rep(NA_real_, n),
        valc = if (rows_numeric) rep(NA_character_, n)
               else as.character(sub$stat_fmt),
        tpl = rep(NA_character_, n), guard = rep(NA_character_, n),
        first = ii[1L], dep = ii)
      next
    }

    entry <- .ard_lookup_cells(
      cells, sub$variable[1L], sub$context[1L],
      if (".kind" %in% names(sub)) sub$.kind[1L] else NA_character_,
      group = if (".stat_group" %in% names(sub)) sub$.stat_group[1L] else NA_character_,
      whole = ".stat_whole" %in% names(sub) && isTRUE(sub$.stat_whole[1L]))
    if (is.null(entry)) next
    named[[paste(sub$variable[1L], sub$context[1L], sep = "\r")]] <-
      unique(c(named[[paste(sub$variable[1L], sub$context[1L], sep = "\r")]],
               unlist(lapply(entry$chains, function(ch)
                 unlist(lapply(ch, function(el)
                   vapply(.ard_tokens(el$tpl),
                          function(z) .ard_token_parts(z)$name, "")))))))

    if (!is.null(entry$labels)) {
      # A recipe with row names.  On a summary with one label (a continuous
      # variable, one level of interest) every line reads the whole record.
      # On a variable with several levels each level is a record of its own,
      # as it is to a bare template: an unnamed line is that level's row,
      # labelled from `label`; a named line would put every level on the
      # one row of that name, so it stops rather than keep the first.
      # the levels are the records' own (`.label`, which normalize_ard()
      # sets from the hierarchy or `variable_level`), not whatever column
      # `label` names: `label = "stat_name"` labels one record's lines
      labs <- if (".label" %in% names(sub)) as.character(sub$.label) else
        rep(NA_character_, length(ii))
      lvs  <- unique(labs[!is.na(labs)])
      named_ln <- nzchar(entry$labels)
      if (length(lvs) > 1L && any(named_ln)) {
        .ard_stop(paste(c(
          sprintf(paste0("`cells` gives %s named rows (%s), but %s has several ",
                         "levels (%s)."), sQuote(sub$variable[1L]),
                  paste(sQuote(entry$labels[named_ln]), collapse = ", "),
                  sQuote(sub$variable[1L]),
                  paste(sQuote(utils::head(lvs, 5)), collapse = ", ")),
          "A named row is one row for the whole variable, so the levels would",
          "overwrite each other.  Use an unnamed template (one row per level,",
          "labelled from `label`), or put the level in `rows`."),
          collapse = "\n"))
      }
      grp <- if (length(lvs) > 1L) {
        lapply(unique(labs), function(lv)
          if (is.na(lv)) is.na(labs) else (!is.na(labs) & labs == lv))
      } else list(rep(TRUE, length(ii)))
      for (sel in grp) {
        s2 <- .ard_records(rec, ii[sel])
        # an unnamed line's label is `label`'s value for the record, when
        # it has one value there
        lsel <- unique(lab_src[ii][sel])
        lsel <- lsel[!is.na(lsel)]
        lv <- if (length(lsel) == 1L) lsel else NA_character_
        picks <- lapply(entry$chains, .ard_chain_pick, s = s2,
                        round_type = rounding)
        vals <- vapply(picks, function(z) z$v, "")
        labs_out <- ifelse(named_ln, entry$labels, lv)
        if (!is.null(lab_chain)) {
          labs_out <- vapply(labs_out, function(z)
            .ard_label_text(lab_chain, s2, z), "")
        }
        for (i in seq_along(picks)) note_lost(s2, picks[[i]]$tpl, labs_out[i], ckey)
        pieces[[length(pieces) + 1L]] <- piece(
          unname(labs_out), ckey, vals,
          tpl = vapply(picks, function(z) z$tpl, ""),
          guard = vapply(picks, function(z) z$guard, ""),
          first = ii[1L], dep = ii[sel][1L])
      }
    } else {
      labs <- lab_src[ii]
      for (lv in unique(labs)) {
        sel <- if (is.na(lv)) is.na(labs) else (!is.na(labs) & labs == lv)
        s2 <- .ard_records(rec, ii[sel])
        if (one_record) {
          .ard_check_one_value(
            s2, entry$chains[[1L]], rowrefs,
            lapply(rowrefs, function(r) as.character(sub[[r$ref]][1L])), ckey)
        }
        pk <- .ard_chain_pick(entry$chains[[1L]], s2, rounding)
        v <- pk$v
        note_lost(s2, pk$tpl, lv, ckey)
        if (!is.null(lab_chain)) lv <- .ard_label_text(lab_chain, s2, lv)
        pieces[[length(pieces) + 1L]] <- piece(
          lv, ckey, v, tpl = pk$tpl, guard = pk$guard,
          first = ii[1L], dep = ii[sel][1L])
      }
    }
  }
  if (identical(stats, "cells")) {
    vk   <- paste(d$variable, d$context, sep = "\r")
    keep <- rep(TRUE, nrow(d))
    for (k in unique(vk)) {
      if (is.null(named[[k]])) next
      keep[vk == k] <- d$stat_name[vk == k] %in% named[[k]]
    }
    ignored <- .ard_ignored_bind(
      ignored, .ard_tally(d[!keep, , drop = FALSE], "no template named it"))
  }

  if (!length(pieces)) {
    # An ARD with no context left had every row filtered out; .plan_widen()
    # catches that case by its class, not by the text of the message.  It
    # stays a simpleError, as the plain stop() before it was.
    cls <- if (!length(.ard_first_seen(d$context))) "rtfreporter_all_rows_filtered"
    stop(structure(class = c(cls, "simpleError", "error", "condition"),
                   list(message = .ard_no_cell_message(d, cells, stats),
                        call = NULL)))
  }
  long <- .ard_long_of(pieces, rec, rowrefs)
  keep_val <- if (rows_numeric) !is.na(long$.valn) else !is.na(long$.valc)
  long <- long[keep_val | TRUE, , drop = FALSE]

  # ---- assemble the wide frame -------------------------------------------
  rowname_cols <- vapply(rowrefs, function(r) r$out, "")
  label_out <- if (length(labref)) labref[[1]]$out else NULL
  id_cols <- c(rowname_cols, if (!is.null(label_out)) label_out)
  # An entry of `labels` scoped by an ANALYSIS VARIABLE -- `SEX = c(F =
  # "Female")` -- recodes that variable's levels in the label column, the
  # way `levels = list(SEX = )` orders them.  (A scope names a column
  # otherwise; an analysis variable is not one, so this changes nothing a
  # scope did before.)
  lab_var <- .ard_labels_split(labels)$scopes
  lab_var <- lab_var[names(lab_var) %in% .ard_first_seen(long$.var)]
  # A label column that names a KEY (a `by` variable such as a shift table's
  # baseline category) is recoded like a row key, by its own entry: the
  # analysis variable's dictionary is not for its values.
  lab_key <- .ard_label_is_key(labref, d)
  lab_dict <- if (lab_key) .ard_labels_for(labels, labref[[1]]$ref, labref[[1]]$out)
  if (lab_key) lab_var <- list()
  recode_lab <- function(v) {
    v <- as.character(v)
    if (is.null(lab_dict)) return(v)
    hit <- !is.na(v) & v %in% names(lab_dict)
    v[hit] <- unname(lab_dict[v[hit]])
    v
  }
  if (!is.null(label_out) && length(lab_var)) {
    for (vn in names(lab_var)) {
      dict <- lab_var[[vn]]
      hit <- !is.na(long$.var) & long$.var == vn & !is.na(long$.lab) &
        long$.lab %in% names(dict)
      long$.lab[hit] <- unname(dict[long$.lab[hit]])
    }
  }
  if (!is.null(label_out)) long[[label_out]] <- if (lab_key) recode_lab(long$.lab) else long$.lab

  # The sort and `sort_stat` find each row's statistic in `d` by the row's
  # identity (its keys and its label), which `base$.rid` below holds as the
  # values SHOWN -- after `labels` recoded them.  `d` still has the values
  # before recoding, so the join found nothing and the sort did not apply
  # (sort_stat was NA).  Read `d` through the same recoding.
  d_rid <- d
  for (r in rowrefs) d_rid[[r$ref]] <- recode(d[[r$ref]], r$ref, r$out)
  if (lab_key && !labref[[1]]$ref %in% vapply(rowrefs, function(r) r$ref, "")) {
    d_rid[[labref[[1]]$ref]] <- recode_lab(d[[labref[[1]]$ref]])
  }
  if (!is.null(label_out) && length(lab_var) && length(labref)) {
    lr <- labref[[1]]$ref
    if (lr %in% names(d_rid) && !lr %in% vapply(rowrefs, function(r) r$ref, "")) {
      d_rid[[lr]] <- as.character(d_rid[[lr]])
      for (vn in names(lab_var)) {
        dict <- lab_var[[vn]]
        hit <- !is.na(d_rid$variable) & d_rid$variable == vn &
          !is.na(d_rid[[lr]]) & d_rid[[lr]] %in% names(dict)
        d_rid[[lr]][hit] <- unname(dict[d_rid[[lr]][hit]])
      }
    }
  }

  # recode + factorise the row keys
  keys_shown <- c(rowname_cols, label_out)
  for (r in rowrefs) {
    .ard_label_misaimed(labels, r, long, keys_shown)
    v <- recode(long[[r$out]], r$ref, r$out)
    lab <- .ard_labels_for(labels, r$ref, r$out)
    lv <- lev_for(r)
    if (!is.null(lv)) {
      long[[r$out]] <- .ard_as_factor(v, recode(lv, r$ref, r$out))
    } else if (!is.null(lab) && any(as.character(long[[r$out]]) != v, na.rm = TRUE)) {
      # recoded: its values in the data's order, as text (a label sets no
      # order -- `levels` does)
      long[[r$out]] <- .ard_as_factor(v, recode(.ard_first_seen(
        as.character(long[[r$out]])), r$ref, r$out))
    } else {
      long[[r$out]] <- v
    }
  }
  lab_by_var <- NULL
  if (!is.null(label_out)) {
    lv <- if (is.null(levels)) NULL else
      (levels[[label_out]] %||% levels[[labref[[1]]$ref]])
    # `levels` may instead name the ANALYSIS VARIABLES -- the natural way to
    # write "AGEGR1 runs <65, 65-74, >=75" without knowing what the label
    # column ends up being called.  Assemble one order out of those, falling
    # back to whatever order each factor variable declared for itself.
    fl <- .ard_levels_from_order(d)
    if (is.null(lv) && (!is.null(fl) ||
        (!is.null(levels) && any(names(levels) %in% .ard_first_seen(d$variable))))) {
      lv <- .ard_label_order(d, cells, c(levels, fl[setdiff(names(fl),
                                                            names(levels))]))
    }
    # the order is of the values; the levels recoded above print as their text
    by_var <- attr(lv, "by_var")
    if (!is.null(lv) && length(lab_var)) {
      if (!is.null(by_var)) {
        # each variable's own map, so a code two variables share ("U") reads
        # as each one's text
        by_var <- lapply(stats::setNames(nm = names(by_var)), function(vn) {
          x <- by_var[[vn]]
          dict <- lab_var[[vn]]
          if (is.null(dict)) x else ifelse(x %in% names(dict), unname(dict[x]), x)
        })
        lv <- unique(unlist(by_var, use.names = FALSE))
      } else {
        dict <- unlist(unname(lab_var))
        lv <- unique(ifelse(lv %in% names(dict), unname(dict[lv]), lv))
      }
    }
    if (lab_key && !is.null(lv)) {
      lv <- recode_lab(lv)
      if (!is.null(by_var)) by_var <- lapply(by_var, recode_lab)
    }
    if (!is.null(lv)) long[[label_out]] <- .ard_as_factor(long[[label_out]], lv)
    # A label two variables share is ONE level of that factor, placed where
    # the first variable has it; the second variable's rows would follow it
    # there.  When that happens, each row is placed by its own
    # variable's order instead: a position in the variables' orders end to
    # end, which is what the one factor stood for when no label is shared.
    lab_by_var <- if (!is.null(lv)) by_var
    if (length(lab_by_var) && anyDuplicated(unlist(lab_by_var, use.names = FALSE))) {
      ln <- vapply(lab_by_var, length, 1L)
      off <- c(0L, cumsum(ln))[seq_along(ln)]
      names(off) <- names(lab_by_var)
    } else lab_by_var <- NULL
  }

  rid <- do.call(paste, c(lapply(id_cols, function(k) as.character(long[[k]])),
                          list(sep = "\r")))
  row_first <- !duplicated(rid)
  base <- long[row_first, c(id_cols, ".depth", ".overall", ".var"), drop = FALSE]
  base$.rid <- rid[row_first]

  mat <- matrix(na, nrow = nrow(base), ncol = length(col_levels),
                dimnames = list(NULL, col_levels))
  if (rows_numeric) {
    matn <- matrix(NA_real_, nrow = nrow(base), ncol = length(col_levels),
                   dimnames = list(NULL, col_levels))
  }
  ri <- match(rid, base$.rid)
  ci <- match(long$.col, col_levels)
  # `src` remembers which long row wrote each cell, so a second, different
  # value arriving at the same cell can be reported against the first.  Two
  # summaries whose row identity is not unique -- four continuous variables all
  # producing a "Mean (SD)" line, with nothing but the label to tell them
  # apart -- would otherwise overwrite each other in silence, and the finished
  # table would carry the last variable's numbers under every label.
  src   <- matrix(NA_integer_, nrow = nrow(base), ncol = length(col_levels))
  clash <- NULL
  for (k in seq_len(nrow(long))) {
    if (is.na(ri[k]) || is.na(ci[k])) next
    new <- if (rows_numeric) long$.valn[k] else long$.valc[k]
    if (is.na(new)) next
    prev <- src[ri[k], ci[k]]
    if (!is.na(prev)) {
      old <- if (rows_numeric) matn[ri[k], ci[k]]
             else mat[ri[k], ci[k]]
      # unname() both sides: `mat` carries the column dimnames, so a cell read
      # back out of it has a `names` attribute that identical() would count as
      # a difference even when the two values are the same string.
      #
      # Keep the pair as it was at the moment of the clash -- by the end of the
      # loop the cell holds whatever was written last, which would make the
      # message describe the wrong two values.
      if (!identical(unname(old), unname(new)) && is.null(clash)) {
        clash <- list(k = k, prev = prev, old = old, new = new)
      }
    }
    src[ri[k], ci[k]] <- k
    if (rows_numeric) matn[ri[k], ci[k]] <- new
    else mat[ri[k], ci[k]] <- new
  }
  if (!is.null(clash)) {
    .ard_stop(.ard_clash_message(clash, long, base, ri, ci, id_cols))
  }
  # values lost in silence: said, whatever `notes` is (they are numbers the
  # table does not carry, not an ARD row nobody read)
  if (length(lost)) warning(.ard_lost_warning(lost), call. = FALSE)

  out <- base[, id_cols, drop = FALSE]
  vals <- if (rows_numeric)
    as.data.frame(matn, stringsAsFactors = FALSE, check.names = FALSE)
  else as.data.frame(mat, stringsAsFactors = FALSE, check.names = FALSE)
  out <- cbind(out, vals, stringsAsFactors = FALSE)

  if (!is.null(sort_stat)) {
    tot <- tapply(suppressWarnings(as.numeric(
      d_rid$stat[d_rid$stat_name == sort_stat])), rid_for_stat(d_rid, rowrefs,
      labref, sort_stat), sum, na.rm = TRUE)
    out$.sort_stat <- as.numeric(tot[match(base$.rid, names(tot))])
  }

  # a label two variables share: each row's place in its own variable's order
  if (!is.null(lab_by_var) && is.factor(out[[label_out]])) {
    lab_ch <- as.character(out[[label_out]])
    lab_pos <- as.integer(out[[label_out]])
    for (vn in names(lab_by_var)) {
      hit <- !is.na(base$.var) & base$.var == vn & !is.na(lab_ch)
      pp <- match(lab_ch[hit], lab_by_var[[vn]])
      lab_pos[hit][!is.na(pp)] <- off[[vn]] + pp[!is.na(pp)]
    }
    out$.lab_pos <- lab_pos
  }

  # each row's identity rides through the sort, for plan_compare()
  if (!is.null(cmp_d) && nrow(cmp_d)) out$.cmp_rid <- base$.rid
  if (is.character(sort) && length(sort)) {
    # (a key may name a comparison's statistic: the value plan_compare()
    # places on each row, found before the columns are placed)
    cmp_sort <- if (!is.null(cmp_d) && nrow(cmp_d)) {
      list(d = cmp_d, spec = compare, label_out = label_out, recode = recode)
    }
    out <- out[.ard_sort_order(sort, out, base, d_rid, rowrefs, labref,
                               colkey = colkey, sep = sep, cmp = cmp_sort,
                               levels = levels, label_out = label_out), ,
               drop = FALSE]
  } else if ((length(rowname_cols) ||
              (!is.null(label_out) && is.factor(out[[label_out]]))) &&
             nrow(out) > 1L) {
    # (with no row keys -- one analysis variable, `rows` not given -- the
    # label's declared order is still an order somebody declared, #534)
    # Only an order somebody DECLARED moves a row.  A key is a factor
    # exactly when `levels`, `labels` or the data itself gave it one --
    # and making a column a factor is how a table says what its order
    # is -- so a factor key is sorted on even with `sort = FALSE`.
    # Nothing is alphabetised behind the caller's back.
    #
    # A plain key is different under the two.  `FALSE` (the default)
    # leaves its blocks exactly where they are and lets a declared order
    # nested inside one sort WITHIN it; `TRUE` also GROUPS, clustering a
    # plain key's equal values wherever they are, first-seen first.
    keys <- lapply(rowname_cols, function(k) {
      v <- out[[k]]
      if (is.factor(v)) return(v)
      ch <- as.character(v)
      ch[is.na(ch)] <- ""
      if (isTRUE(sort)) factor(ch, levels = unique(ch))
      else cumsum(c(TRUE, ch[-1L] != ch[-length(ch)]))
    })
    if (!is.null(label_out) && is.factor(out[[label_out]])) {
      keys <- c(keys, list(if (!is.null(out$.lab_pos)) out$.lab_pos
                           else out[[label_out]]))
    }
    # the row number breaks ties, so equal keys keep the order they
    # arrived in rather than whatever order() happens to produce
    out <- out[do.call(order, c(keys, list(seq_len(nrow(out))))), ,
               drop = FALSE]
  }
  out$.lab_pos <- NULL
  if (!is.null(cmp_d) && nrow(cmp_d)) {
    ord_rid <- out$.cmp_rid
    out$.cmp_rid <- NULL
    placed <- .ard_compare_place(out, base, ord_rid, cmp_d, compare, rowrefs,
                                 labref, label_out, recode, rounding, na, sep,
                                 n_id = length(id_cols),
                                 across = length(rowrefs) > 0L && "variable" %in% as.character(unlist(cols, use.names = FALSE)))
    out <- placed$out
    ignored <- .ard_ignored_bind(ignored, placed$ignored)
    # `variable` across the columns: a comparison that stands in no row, or
    # whose cell is another's, is said with its reason (#1268)
    if (length(placed$lost)) {
      warning(paste0(
        "plan_compare(): `variable` is a column key of this table, and not every comparison is in it:\n",
        paste0("  - ", placed$lost, "\n", collapse = ""),
        "  A row takes one comparison a column, by its row keys.  Take `variable` out of `cols` (a row\n",
        "  block a variable), or give the values one `variable` and tell them apart in `cols` by a key\n",
        "  column of your own."), call. = FALSE)
    }
  } else if (!is.null(compare)) {
    # no comparison record: the columns plan_compare() names, empty, as on
    # a table of no row (#1181), so a header over them resolves
    out <- .ard_compare_bind(out, .ard_compare_empty(compare, levels, sep, na,
                                                     nrow(out), names(out)),
                             compare, length(id_cols))
  }
  if (drop_label && !is.null(label_out)) out[[label_out]] <- NULL
  rownames(out) <- NULL
  # The tally is NOT attached by default.  The result is a plain data frame
  # that the caller will compare against whatever they built before -- that
  # comparison is how anyone decides to adopt this -- and an extra attribute
  # makes all.equal() report a difference that is not in the table.
  if (identical(notes, "attr")) attr(out, "ard_ignored") <- ignored
  if (!isFALSE(notes)) .ard_notes_message(ignored, "widen_ard()")
  if (identical(notes, "applied")) .ard_applied_message(long, "widen_ard()")
  out
}

# Resolve an explicit `sort` spec into a row order.  Each element names one
# key, optionally prefixed with "-" for descending:
#
#   ".overall"  the hierarchical-overall rows (an "Any TEAE" block) first
#   ".depth"    a level's own summary row before the rows nested under it
#   <column>    any row key or the label column, by its output name
#   <statistic> a statistic's total across the spread columns -- what a
#               descending-frequency AE table sorts on
#   <stat>[<col>]  that statistic in one spread column only (`-n[Total]`,
#               `-n[Placebo]`, a level of the outer column key)
#   <stat>@<key>   the statistic of the group's own summary row, carried to
#               every row of the group (`-n@group1`: SOCs by their own
#               count, their PTs with them); both: `-n@group1[Total]`
#   max(<stat>), min(<stat>), sum(<stat>)  its largest / smallest / total
#               value across the spread columns (`-max(n)`: the most
#               frequent in any arm); with the forms above: `-max(n)@group1`
#   a comparison's statistic (`-estimate`): plan_compare()'s records, on the
#               rows they are placed on (`[...]` names a comparison of
#               plan_compare(by = )) -- the body's statistic wins
#
# A statistic is recognised last, so a column of that name wins; that is the
# safe way round, since the column is what the caller can see in the result.
.ard_sort_order <- function(spec, out, base, d, rowrefs, labref,
                            colkey = NULL, sep = "____", cmp = NULL, levels = NULL,
                            label_out = NULL) {
  keys <- list()
  for (s in spec) {
    desc <- substr(s, 1L, 1L) == "-"
    nm   <- if (desc) substring(s, 2L) else s
    # `levels(soc)`: the values plan_levels() names for the row key, in its
    # order, first; the others tie, for the next keys (a key plan_levels()
    # names nothing for: all tie)
    lk <- regmatches(nm, regexec("^levels[(]([^()]+)[)]$", nm))[[1L]]
    if (length(lk)) {
      k <- lk[2L]
      ref <- Filter(function(r) identical(r$out, k) || identical(r$ref, k), rowrefs)
      lv <- levels[[k]] %||% if (length(ref)) levels[[ref[[1L]]$out]] %||% levels[[ref[[1L]]$ref]]
      col <- if (k %in% names(out)) k else if (length(ref)) ref[[1L]]$out
      if (is.null(col) || !col %in% names(out)) {
        .ard_stop(sprintf("`sort`: '%s' -- no row key '%s'.\n  Row keys: %s", s, k,
                          paste(sQuote(vapply(rowrefs, `[[`, "", "out")), collapse = ", ")))
      }
      lv <- as.character(unlist(lv, use.names = FALSE))
      v <- match(as.character(out[[col]]), lv)
      v[is.na(v)] <- length(lv) + 1L
      keys[[length(keys) + 1L]] <- if (desc) -v else v
      next
    }
    sc <- if (!nm %in% names(out)) .ard_sort_scoped(nm)
    v <- if (nm %in% names(out)) {
           # a label two variables share: each row by its own variable's order
           if (!is.null(out$.lab_pos) && identical(nm, label_out)) out$.lab_pos
           else out[[nm]]
         }
         else if (!is.null(sc)) .ard_sort_scoped_value(sc, s, base, d, rowrefs,
                                                       labref, colkey, sep,
                                                       out = out, cmp = cmp)
         else if (nm %in% c(".overall", ".depth")) base[[nm]]
         else if (nm %in% d$stat_name) {
           tot <- tapply(suppressWarnings(as.numeric(d$stat[d$stat_name == nm])),
                         rid_for_stat(d, rowrefs, labref, nm), sum, na.rm = TRUE)
           as.numeric(tot[match(base$.rid, names(tot))])
         } else if (!is.null(cmp) && nm %in% cmp$d$stat_name) {
           .ard_cmp_sort_values(nm, cmp, out, base, rowrefs)
         } else {
           .ard_stop(sprintf(
             paste0("`sort`: '%s' is neither a column of the result nor a ",
                    "statistic of this ARD.\n  Columns: %s\n  Also allowed: ",
                    "'.overall', '.depth', 'max(n)' / 'min(n)' (a row's largest / ",
                    "smallest across the columns), and a leading '-' for descending."),
             nm, paste(sQuote(names(out)), collapse = ", ")))
         }
    if (is.logical(v)) v <- !v            # TRUE first reads better than TRUE last
    v <- if (desc) {
      if (is.numeric(v)) -v else -xtfrm(v)
    } else v
    # a row key's empty value is its group's own row (a SOC's, over its
    # PTs'): it comes first in the group, either way the key sorts
    if (nm %in% names(out) && !is.numeric(out[[nm]]) && anyNA(out[[nm]])) {
      v <- xtfrm(v)
      v[is.na(out[[nm]])] <- -Inf
    }
    # so too for a group's statistic (`-n@pt`): the rows with no such group
    # (the SOC's own, above its PTs) come first
    if (!is.null(sc) && !is.null(sc$key) && sc$key %in% names(out) && anyNA(out[[sc$key]])) {
      v <- xtfrm(v)
      v[is.na(out[[sc$key]])] <- -Inf
    }
    keys[[length(keys) + 1L]] <- v
    # a group's carried statistic (`-n@group1`) keeps the group's rows
    # together when two groups tie on it: the group itself next, as if
    # written after it (#760)
    if (!is.null(sc) && !is.null(sc$key) && sc$key %in% names(out)) {
      keys[[length(keys) + 1L]] <- xtfrm(as.character(out[[sc$key]]))
    }
  }
  do.call(order, keys)
}

# plan_compare(): the columns, each a plan_cells()-style map, the key that
# splits the comparisons into columns, and where they go.
.ard_compare_spec <- function(x) {
  if (!is.list(x)) .ard_stop("`compare` is a list: `list(cols = list(p = \"{p.value:.3f}\"))`.")
  cols <- x$cols %||% x[setdiff(names(x), c("by", "position"))]
  nm <- names(cols) %||% rep("", length(cols))
  if (!length(cols) || any(!nzchar(nm)) || anyDuplicated(nm)) {
    .ard_stop(paste0("plan_compare(): every column has a name of its own: ",
                     "`plan_compare(p = \"{p.value:.3f}\")`."))
  }
  # A column is one cell, with no rows to label, so a named vector is a map
  # (`c(stats_t_test = "{p.value:.3f}", default = ...)`): keyed by context,
  # kind or `default`, it picks one test of several and leaves the others.
  # Each column is checked here, so widen_ard(compare = ) says it too (#866).
  for (k in nm) .plan_check_cell_rule(cols[[k]], "plan_compare", k)
  cols <- lapply(cols, function(m) {
    if (is.character(m) && !is.null(names(m)) && all(nzchar(names(m)))) as.list(m) else m
  })
  pos <- x$position %||% "last"
  if (!is.character(pos) || length(pos) != 1L || !pos %in% c("last", "first")) {
    .ard_stop("plan_compare(position = ) is \"last\" or \"first\".")
  }
  by <- x$by
  if (!is.null(by) && (!is.character(by) || length(by) != 1L || is.na(by))) {
    .ard_stop("plan_compare(by = ) is one column, the key that splits the comparisons: \"COMPARISON\".")
  }
  list(cols = cols, by = by, position = pos)
}

# Put each comparison record on its row: the block of its variable (and the
# row keys it has), the row of its level when it has one, else the block's
# first row as the table is now sorted.  A cell two records reach is an
# error; a record no row takes, or no column's map reads, is a note.
# A comparison's statistic on the rows plan_compare() places it on (the
# same match as .ard_compare_place(): the row's variable, its keys, its
# label), for a sort key: `out` in the base's order, NA where no
# comparison lands.  `by`: the comparisons of that name (plan_compare(by =
# )); several on a row are summed, or their max / min (`agg`).
.ard_cmp_sort_values <- function(stat, cmp, out, base, rowrefs, by = NULL,
                                 agg = "sum", s = stat) {
  cd <- cmp$d
  sel <- cd$stat_name == stat
  if (!is.null(by)) {
    bcol <- cmp$spec$by
    if (is.null(bcol) || !bcol %in% names(cd)) {
      .ard_stop(sprintf(paste0("`sort`: '%s' -- '[%s]' names a comparison, and ",
                               "plan_compare() has no `by` to name them."), s, by))
    }
    hit <- as.character(cd[[bcol]]) %in% by
    if (!any(sel & hit)) {
      .ard_stop(sprintf("`sort`: '%s' -- no comparison '%s'.
  Comparisons: %s", s, by,
                        paste(sQuote(unique(as.character(cd[[bcol]]))), collapse = ", ")))
    }
    sel <- sel & hit
  }
  cd <- cd[sel, , drop = FALSE]
  rowvar <- as.character(base$.var)
  label_out <- cmp$label_out
  vals <- vector("list", nrow(out))
  for (i in seq_len(nrow(cd))) {
    sub <- cd[i, , drop = FALSE]
    cand <- !is.na(rowvar) & rowvar == sub$variable[1L]
    for (r in rowrefs) {
      if (!r$ref %in% names(sub) || is.na(sub[[r$ref]][1L])) next
      cand <- cand & as.character(out[[r$out]]) %in% cmp$recode(sub[[r$ref]][1L], r$ref, r$out)
    }
    if (!is.null(label_out) && ".label" %in% names(sub) && !is.na(sub$.label[1L])) {
      at <- cand & as.character(out[[label_out]]) %in% sub$.label[1L]
      if (any(at)) cand <- at
    }
    if (!any(cand)) next
    row <- which(cand)[1L]
    vals[[row]] <- c(vals[[row]], suppressWarnings(as.numeric(unlist(sub$stat)[1L])))
  }
  f <- switch(agg, max = max, min = min, sum)
  vapply(vals, function(z) {
    z <- z[!is.na(z)]
    if (length(z)) f(z) else NA_real_
  }, 0)
}

.ard_compare_place <- function(out, base, ord_rid, cmp, spec, rowrefs, labref,
                               label_out, recode, rounding, na, sep, n_id, across = FALSE) {
  bi <- match(ord_rid, base$.rid)
  rowvar <- as.character(base$.var[bi])
  byv <- if (!is.null(spec$by)) {
    if (!spec$by %in% names(cmp)) {
      .ard_stop(sprintf(paste0("plan_compare(by = \"%s\"): no such column in ",
                               "the comparison records."), spec$by))
    }
    as.character(cmp[[spec$by]])
  } else rep(NA_character_, nrow(cmp))
  by_lv <- if (is.null(spec$by)) NA_character_ else {
    v <- cmp[[spec$by]]
    if (is.factor(v)) intersect(levels(v), byv) else .ard_first_seen(byv[!is.na(byv)])
  }
  cn_of <- function(b, nm) {
    if (is.null(spec$by)) nm
    else if (length(spec$cols) == 1L) b
    else paste(b, nm, sep = sep)
  }
  new_cols <- unlist(lapply(by_lv, function(b)
    vapply(names(spec$cols), function(nm) cn_of(b, nm), "")), use.names = FALSE)
  clash <- intersect(new_cols, names(out))
  if (length(clash)) {
    .ard_stop(sprintf("plan_compare(): %s is a column of the table already.",
                      paste(sQuote(clash), collapse = ", ")))
  }
  vals <- matrix(NA_character_, nrow(out), length(new_cols),
                 dimnames = list(NULL, new_cols))
  keyref <- vapply(rowrefs, function(r) r$ref, "")
  gid <- do.call(paste, c(lapply(c("variable", "context", intersect(keyref, names(cmp)),
                                   if (".label" %in% names(cmp)) ".label"),
                                 function(k) as.character(cmp[[k]])),
                          list(byv), list(sep = "\r")))
  unused <- rep(FALSE, nrow(cmp))
  on_keys <- function(sub, cand) {
    for (r in rowrefs) {
      if (!r$ref %in% names(sub) || is.na(sub[[r$ref]][1L])) next
      want <- recode(sub[[r$ref]][1L], r$ref, r$out)
      cand <- cand & as.character(out[[r$out]]) %in% want
    }
    cand
  }
  lost <- character()
  say <- function(sub, ...) if (across) lost <<- unique(c(lost, paste0(sQuote(sub$variable[1L], FALSE), ": ", ...)))
  sets <- split(seq_len(nrow(cmp)), factor(gid, levels = unique(gid)))
  # `variable` across the columns: a row is no one variable's, so a comparison whose
  # variable has no row of its own stands on the row of its keys, after the others and
  # only in a cell they left empty (#1268)
  by_keys <- across & vapply(sets, function(ii) {
    sub <- cmp[ii[1L], , drop = FALSE]
    all(vapply(rowrefs, function(r) r$ref %in% names(sub) && !is.na(sub[[r$ref]][1L]), NA)) &&
      !any(on_keys(sub, !is.na(rowvar) & rowvar == sub$variable))
  }, NA)
  for (k in c(which(!by_keys), which(by_keys))) {
    ii <- sets[[k]]
    sub <- cmp[ii, , drop = FALSE]
    cand <- on_keys(sub, if (by_keys[k]) rep(TRUE, length(rowvar)) else !is.na(rowvar) & rowvar == sub$variable[1L])
    if (!is.null(label_out) && ".label" %in% names(sub) && !is.na(sub$.label[1L])) {
      at_lv <- cand & as.character(out[[label_out]]) %in% sub$.label[1L]
      if (any(at_lv)) cand <- at_lv
    }
    if (!any(cand)) {
      unused[ii] <- TRUE
      say(sub, "no row has its keys (", paste(vapply(rowrefs, function(r) r$out, ""), collapse = ", "), ")")
      next
    }
    took <- FALSE
    for (nm in names(spec$cols)) {
      entry <- .ard_lookup_cells(spec$cols[[nm]], sub$variable[1L], sub$context[1L],
                                 if (".kind" %in% names(sub)) sub$.kind[1L] else NA_character_)
      if (is.null(entry)) next
      cn <- cn_of(byv[ii][1L], nm)
      if (!cn %in% new_cols) next
      # cell_rows(): each line on the block's row of that label ("1" the
      # estimate, "2" its CI, as the body's lines are); otherwise one line,
      # on the block's first row
      labs <- entry$labels
      for (j in seq_along(entry$chains)) {
        at <- cand
        if (!is.null(labs) && nzchar(labs[j]) && !is.null(label_out)) {
          at <- cand & as.character(out[[label_out]]) %in% labs[j]
        }
        if (!any(at)) {
          if (by_keys[k]) say(sub, "no row of its keys has the label ", sQuote(labs[j], FALSE), " that cell_rows() names")
          next
        }
        row <- which(at)[1L]
        v <- .ard_chain_pick(entry$chains[[j]], sub, rounding)$v
        if (is.na(v)) next
        old <- vals[row, cn]
        if (!is.na(old) && by_keys[k]) {
          say(sub, "the column ", sQuote(cn, FALSE), " has another comparison on its row, which stays")
          next
        }
        if (!is.na(old) && !identical(old, v)) {
          .ard_stop(sprintf(paste0(
            "plan_compare(): two comparison records of %s reach the column '%s' ",
            "on one row (%s, %s).\n  Split them with `by =` (a column naming ",
            "each comparison)."), sQuote(sub$variable[1L]), cn, old, v))
        }
        vals[row, cn] <- v
        took <- TRUE
      }
    }
    if (!took) unused[ii] <- TRUE
  }
  vals[is.na(vals)] <- na
  vdf <- as.data.frame(vals, stringsAsFactors = FALSE, check.names = FALSE)
  list(out = .ard_compare_bind(out, vdf, spec, n_id), lost = lost,
       ignored = .ard_tally(cmp[unused, , drop = FALSE],
                            "a comparison record no row or column takes"))
}

# plan_compare()'s columns `vdf` beside the table `out`: last, or first
# after its `n_id` row-key and label columns.
.ard_compare_bind <- function(out, vdf, spec, n_id) {
  if (!ncol(vdf)) return(out)
  helper <- intersect(".sort_stat", names(out))
  body <- out[, setdiff(names(out), helper), drop = FALSE]
  res <- if (identical(spec$position, "first")) {
    cbind(body[, seq_len(n_id), drop = FALSE], vdf,
          body[, setdiff(seq_along(body), seq_len(n_id)), drop = FALSE])
  } else cbind(body, vdf)
  if (length(helper)) res[[helper]] <- out[[helper]]
  res
}

# The names of plan_compare()'s columns: the spec's names, or with `by` one
# comparison's value each (and the spec's name, with several).
.ard_compare_names <- function(spec, by_values, sep) {
  nm <- names(spec$cols)
  if (is.null(spec$by)) return(nm)
  unlist(lapply(by_values, function(v) if (length(nm) == 1L) v else
    paste(v, nm, sep = sep)), use.names = FALSE)
}

# plan_compare()'s columns with no comparison record to fill them: `n` rows
# of `na`, named from `levels` of the `by` column -- the only place a table
# with no comparison record can read them; without them no `by` column is
# made.  A name the table has already stops, as with records.
.ard_compare_empty <- function(spec, levels, sep, na, n, have) {
  b <- if (!is.null(spec$by)) as.character(unlist(levels[[spec$by]], use.names = FALSE))
  new_cols <- .ard_compare_names(spec, b, sep)
  clash <- intersect(new_cols, have)
  if (length(clash)) {
    .ard_stop(sprintf("plan_compare(): %s is a column of the table already.",
                      paste(sQuote(clash), collapse = ", ")))
  }
  as.data.frame(matrix(na, n, length(new_cols), dimnames = list(NULL, new_cols)),
                stringsAsFactors = FALSE, check.names = FALSE)
}

# plan_filter(): which long rows stay.  A record (a row's statistics in one
# column) passes when every condition holds over its statistics and keys;
# one whose statistics do not answer it is unknown.  A row stays when any
# column passes (`any = TRUE`) or all that answer do, and when no column
# answers at all; rows sharing the key `by` stay together when any of them
# stays (a statistic a row lacks read from its group), or as their own
# leading row (a SOC's) does when it answers.  A parent
# row (a SOC, its PT key empty) stays, with `parents = "keep"`, exactly when
# one of its children does; an overall row always stays.
.ard_filter_keep <- function(d, colkey, filter, rowrefs, labref) {
  conds <- filter$conds
  env <- filter$env %||% globalenv()
  any_col <- !isFALSE(filter$any)
  parents <- filter$parents %||% "keep"
  refs <- vapply(rowrefs, function(r) r$ref, "")
  refs <- refs[refs %in% names(d)]
  lab <- if (length(labref) && labref[[1L]]$ref %in% names(d)) labref[[1L]]$ref
  part <- function(cols) do.call(paste, c(lapply(cols, function(k)
    as.character(d[[k]])), list(sep = "\r")))
  rid <- part(c(refs, lab, "variable"))
  gid <- rid
  if (!is.null(filter$by)) {
    if (!filter$by %in% refs) {
      .ard_stop(sprintf(paste0(
        "plan_filter(by = \"%s\"): not a row key.  Row keys: %s"),
        filter$by, paste(sQuote(refs), collapse = ", ")))
    }
    gid <- part(refs[seq_len(match(filter$by, refs))])
  }
  # a record is a row in a column; with `by`, a statistic the row lacks is
  # read from its group (in the same column) when one row there has it --
  # a parameter's n / mean / sd as rows (#1205)
  rec <- paste(rid, colkey, d$context, sep = "\r")
  sn_all <- as.character(d$stat_name)
  single <- NULL
  if (!is.null(filter$by)) {
    # each group's statistics that one row alone has, found once
    grec <- paste(gid, colkey, d$context, sep = "\r")
    gs <- paste(grec, sn_all, sep = "\r")
    one <- which(!(duplicated(gs) | duplicated(gs, fromLast = TRUE)))
    single <- split(one, factor(grec[one], levels = unique(grec[one])))
    single_at <- match(grec, names(single))
  }
  cols <- as.list(d)
  pass <- vapply(split(seq_len(nrow(d)), factor(rec, levels = unique(rec))),
                 function(ii) {
    if (!is.null(single) && !is.na(single_at[ii[1L]])) {
      gi <- single[[single_at[ii[1L]]]]
      ii <- c(ii, gi[!sn_all[gi] %in% sn_all[ii]])
    }
    gd <- .ard_guard_data(.ard_records(cols, ii))
    ok <- vapply(conds, function(cnd) {
      v <- tryCatch(eval(cnd, gd, env), error = function(e) NA)
      if (!is.logical(v) || length(v) != 1L) NA else v
    }, NA)
    if (anyNA(ok)) { if (any(ok %in% FALSE)) FALSE else NA } else all(ok)
  }, NA)
  # a row passes on its columns (NA: none answers); a group of `by` stays
  # when any of its rows passes, and when none of them answers
  rec_rid <- rid[match(names(pass), rec)]
  row_pass <- vapply(split(pass, factor(rec_rid, levels = unique(rid))), function(p) {
    p <- p[!is.na(p)]
    if (!length(p)) return(NA)
    if (any_col) any(p) else all(p)
  }, NA)
  row_gid <- gid[match(names(row_pass), rid)]
  # a group led by its own row (a SOC with `by` = the SOC key: the keys after
  # `by` empty) is judged by that row when it answers
  deeper <- if (!is.null(filter$by)) refs[-seq_len(match(filter$by, refs))]
  lead <- if (length(deeper)) {
    unique(rid[Reduce(`&`, lapply(deeper, function(k) is.na(d[[k]])))])
  }
  row_lead <- names(row_pass) %in% lead
  grp_pass <- split(row_pass, factor(row_gid, levels = unique(gid)))
  grp_lead <- split(row_lead, factor(row_gid, levels = unique(gid)))
  grp_keep <- vapply(names(grp_pass), function(g) {
    p <- grp_pass[[g]]
    pl <- p[grp_lead[[g]] & !is.na(p)]
    if (length(pl)) return(any(pl))
    all(is.na(p)) || any(p, na.rm = TRUE)
  }, NA)
  unknown <- names(grp_pass)[vapply(grp_pass, function(p) all(is.na(p)), NA)]
  keep <- unname(grp_keep[gid])
  # a parent: its own keys set, a deeper key empty, and rows below it
  if (identical(parents, "keep") && length(refs) > 1L) {
    kv <- lapply(refs, function(k) as.character(d[[k]]))
    deep <- Reduce(`+`, lapply(kv, function(v) !is.na(v)))
    for (lvl in sort(unique(deep[deep < length(refs)]), decreasing = TRUE)) {
      at <- which(deep == lvl)
      if (!length(at)) next
      pre <- do.call(paste, c(lapply(kv[seq_len(lvl)], `[`, at), list(sep = "\r")))
      below <- deep > lvl
      cpre <- do.call(paste, c(lapply(kv[seq_len(lvl)], `[`, which(below)), list(sep = "\r")))
      has_kid <- pre %in% cpre
      kid_kept <- pre %in% cpre[keep[which(below)]]
      keep[at[has_kid]] <- kid_kept[has_kid]
    }
  }
  if (".overall" %in% names(d)) keep[d$.overall %in% TRUE] <- TRUE
  out <- keep %in% TRUE
  attr(out, "ignored") <- .ard_ignored_bind(
    .ard_tally(d[!out, , drop = FALSE], "dropped by plan_filter()"),
    .ard_tally(d[out & gid %in% unknown, , drop = FALSE],
               "kept by plan_filter(): no statistic answered its condition"))
  out
}

# `-n@group1[Total]`: the statistic, the row key whose group's own row it is
# read from, the spread column it is read from -- NULL when the text has
# neither `@` nor `[...]`, so every sort written before reads as it did.
.ard_sort_scoped <- function(nm) {
  # max(n), min(n), sum(n): the statistic's largest / smallest / total value
  # across the spread columns (a bare `n` is the total)
  a <- regmatches(nm, regexec("^(max|min|sum)[(]([^()@[]+)[)](.*)$", nm))[[1L]]
  agg <- if (length(a)) a[2L]
  if (length(a)) nm <- paste0(a[3L], a[4L])
  m <- regmatches(nm, regexec("^([^@[]+)(@([^@[]+))?([[](.+)[]])?$", nm))[[1L]]
  if (!length(m) || (is.null(agg) && !nzchar(m[3L]) && !nzchar(m[5L]))) return(NULL)
  list(stat = m[2L], key = if (nzchar(m[4L])) m[4L], col = if (nzchar(m[6L])) m[6L],
       agg = agg %||% "sum")
}

.ard_sort_scoped_value <- function(sc, s, base, d, rowrefs, labref, colkey, sep,
                                   out = NULL, cmp = NULL) {
  if (!sc$stat %in% d$stat_name && !is.null(cmp) && sc$stat %in% cmp$d$stat_name) {
    # a comparison's statistic: `[...]` names the comparison (plan_compare(by = ))
    v <- .ard_cmp_sort_values(sc$stat, cmp, out, base, rowrefs, by = sc$col,
                              agg = sc$agg %||% "sum", s = s)
    return(.ard_sort_carry(sc, s, v, base, rowrefs))
  }
  if (!sc$stat %in% d$stat_name) {
    .ard_stop(sprintf("`sort`: '%s' -- '%s' is not a statistic of this ARD.",
                      s, sc$stat))
  }
  sel <- d$stat_name == sc$stat
  if (!is.null(sc$col)) {
    hit <- !is.na(colkey) & (colkey == sc$col |
                               startsWith(colkey, paste0(sc$col, sep)))
    if (!any(hit)) {
      .ard_stop(sprintf(paste0("`sort`: '%s' -- no spread column '%s'.
",
                               "  Columns: %s"), s, sc$col,
                        paste(sQuote(unique(colkey)), collapse = ", ")))
    }
    sel <- sel & hit
  }
  f <- switch(sc$agg %||% "sum",
              max = function(z) if (any(!is.na(z))) max(z, na.rm = TRUE) else NA_real_,
              min = function(z) if (any(!is.na(z))) min(z, na.rm = TRUE) else NA_real_,
              function(z) sum(z, na.rm = TRUE))
  tot <- tapply(suppressWarnings(as.numeric(d$stat[sel])),
                rid_for_stat(d[sel, , drop = FALSE], rowrefs, labref, sc$stat), f)
  v <- as.numeric(tot[match(base$.rid, names(tot))])
  .ard_sort_carry(sc, s, v, base, rowrefs)
}

# `<stat>@<key>`: the group's own row's value carried to every row of the
# group (no `@`: the rows' own values)
.ard_sort_carry <- function(sc, s, v, base, rowrefs) {
  if (is.null(sc$key)) return(v)
  outs <- vapply(rowrefs, function(r) r$out, "")
  p <- match(sc$key, outs)
  if (is.na(p)) {
    .ard_stop(sprintf(paste0("`sort`: '%s' -- '%s' is not a row key.
",
                             "  Row keys: %s"), s, sc$key,
                      paste(sQuote(outs), collapse = ", ")))
  }
  # the group is the path of keys down to this one: a term under two parents
  # (a HLT under two SOCs, a SOC on two pages) is two groups
  g <- do.call(paste, c(lapply(outs[seq_len(p)], function(k) as.character(base[[k]])),
                        list(sep = "\r")))
  g[is.na(base[[sc$key]])] <- NA_character_
  # the group's own row: its shallowest, or the one whose later keys are empty
  later <- outs[-seq_len(p)]
  empty <- if (length(later)) Reduce(`&`, lapply(later, function(k) {
    x <- as.character(base[[k]]); is.na(x) | !nzchar(x)
  })) else rep(TRUE, nrow(base))
  dep <- base$.depth
  own <- if (!all(is.na(dep))) {
    m <- tapply(dep, g, function(z) suppressWarnings(min(z, na.rm = TRUE)))
    !is.na(dep) & dep == m[g]
  } else empty
  if (!is.null(base$.overall)) own <- own & !(base$.overall %in% TRUE)
  ownv <- tapply(v[own], g[own], function(z) z[!is.na(z)][1L])
  out <- as.numeric(ownv[g])
  # an overall row ("Any TEAE") keeps its own number
  ov <- base$.overall %in% TRUE
  out[ov] <- v[ov]
  out
}

# helper for sort_stat: rebuild the row identity on the long normalized frame
rid_for_stat <- function(d, rowrefs, labref, sort_stat) {
  sel <- d$stat_name == sort_stat
  parts <- lapply(rowrefs, function(r) as.character(d[[r$ref]][sel]))
  if (length(labref)) parts <- c(parts, list(as.character(d[[labref[[1]]$ref]][sel])))
  do.call(paste, c(parts, list(sep = "\r")))
}


# RStudio's own answer to "which pipe does this person write", read from the
# preference behind Ctrl+Shift+M: `insert_native_pipe_operator`, a boolean
# whose factory default is FALSE.  Asking the IDE beats guessing, and it is
# the same setting the author sees in Tools > Global Options > Code.
# Split in two so the mapping is testable without an RStudio to run in.
.ard_rstudio_pref <- function() {
  if (!requireNamespace("rstudioapi", quietly = TRUE)) return(NULL)
  ok <- tryCatch(rstudioapi::isAvailable(), error = function(e) FALSE)
  if (!isTRUE(ok)) return(NULL)
  tryCatch(
    rstudioapi::readRStudioPreference("insert_native_pipe_operator", NULL),
    error = function(e) NULL)
}

# NULL means "no answer" -- not RStudio, no rstudioapi, or the read failed --
# and the caller decides what to do about that.
.ard_pipe_rstudio <- function(pref = .ard_rstudio_pref()) {
  if (!is.logical(pref) || length(pref) != 1L || is.na(pref)) return(NULL)
  if (pref) "|>" else "%>%"
}

# The pipe operator the generated script is written with, resolved once:
# an explicit `pipe =`, then `getOption("rtfreporter.ard_pipe")`, then
# RStudio's own setting, then `%>%`.
#
# `%>%` is the floor rather than `|>` because the two are NOT
# interchangeable, and base R has not closed the gap: as of R 4.6 the
# placeholder `_` may still appear only once in a call and only as a named
# argument (or as the head of a `$`/`[`/`[[`/`@` chain), while magrittr's
# `.` is positional and may appear twice.  The generated pipeline itself
# uses no placeholder, so the choice only decides what the author may add
# at the seam -- which is why following the IDE is safe here, and why a
# study that wants one answer for everybody pins it ONCE --
#     options(rtfreporter.ard_pipe = "|>")
.ard_pipe_op <- function(x = NULL) {
  asked <- !is.null(x)
  if (is.null(x)) {
    x <- getOption("rtfreporter.ard_pipe")
    asked <- !is.null(x)
  }
  if (is.null(x)) x <- "rstudio"
  if (!is.character(x) || length(x) != 1L ||
        !x %in% c("%>%", "|>", "rstudio")) {
    .ard_stop(paste0(
      "`pipe` must be \"%>%\" (magrittr), \"|>\" (base R, needs no ",
      "package)\n  or \"rstudio\" (whichever RStudio's Insert Pipe ",
      "Operator inserts)."))
  }
  if (identical(x, "rstudio")) {
    got <- .ard_pipe_rstudio()
    if (is.null(got)) {
      # Silent when this was merely the default; a caller who NAMED
      # "rstudio" asked a question and is owed the answer.
      if (asked) {
        message("`pipe = \"rstudio\"`: no RStudio preference to read -- ",
                "not running in\n  RStudio, or rstudioapi is not ",
                "installed.  Writing \"%>%\".")
      }
      got <- "%>%"
    }
    x <- got
  }
  x
}

# What a template needs to know about an ARD, gathered once.  Two emitters
# read it -- .ard_template() writes the verbs, plan_template() writes the
# plan -- and neither should be re-deriving the same facts from the same
# tibble in two places.
.ard_template_facts <- function(ard, cols = NULL, hierarchy = character()) {
  d  <- normalize_ard(ard, hierarchy = hierarchy, drop_key_variables = FALSE)
  ra <- as.data.frame(ard)
  gcols <- grep("^group[0-9]+$", names(ra), value = TRUE)
  keys  <- unique(unlist(lapply(gcols, function(g) .ard_first_seen(ra[[g]]))))
  guessed <- is.null(cols)
  if (guessed) cols <- utils::head(keys, 1L)
  rest <- setdiff(keys, c(cols, hierarchy))

  vars <- setdiff(.ard_first_seen(d$variable), c(keys, hierarchy))
  vars <- setdiff(vars, c("..ard_total_n..", "..ard_hierarchical_overall.."))
  kinds <- .ard_first_seen(d$.kind[d$variable %in% vars])
  if (!length(kinds)) kinds <- .ard_first_seen(d$.kind)
  # Ask the RAW ard: normalize_ard() drops the sentinel rows when no
  # `overall =` was given, so looking at `d` would never find them.
  overall <- any(as.character(unlist(ra$variable)) ==
                   "..ard_hierarchical_overall..", na.rm = TRUE)

  # The decimal places are IN the ARD: cards stores `fmt_fun` per statistic,
  # and a study that sets its own ("mean to 2, SD to 3") records exactly that.
  dig <- list()
  if ("fmt_fun" %in% names(ra)) {
    sn <- as.character(unlist(ra$stat_name))
    for (j in seq_len(nrow(ra))) {
      f <- ra$fmt_fun[[j]]
      if (is.null(dig[[sn[j]]]) && is.numeric(f) && length(f) == 1L) {
        dig[[sn[j]]] <- as.integer(f)
      }
    }
  }
  tok <- function(stat) {
    dd <- dig[[stat]]
    if (is.null(dd)) paste0("{", stat, "}") else paste0("{", stat, ":.", dd, "f}")
  }

  q <- function(v) paste0("\"", v, "\"")
  vecq <- function(v) {
    if (length(v) == 1L) q(v) else paste0("c(", paste(q(v), collapse = ", "), ")")
  }

  # `rows` is derived, not merely reported: a key left out of the call is a
  # column of the table that silently goes missing.
  row_parts <- character(0)
  if (length(rest)) row_parts <- paste0(rest, " = ", q(rest))
  if (length(hierarchy)) {
    row_parts <- c(row_parts, paste0("group1 = ", q(hierarchy[1L])))
  } else if (length(vars) > 1L) {
    row_parts <- c(row_parts, "group = \"variable\"")
  }
  stub <- c(sub(" =.*$", "", row_parts), "label")

  list(d = d, ra = ra, keys = keys, cols = cols, guessed = guessed,
       rest = rest, vars = vars, kinds = kinds, overall = overall,
       dig = dig, tok = tok, q = q, vecq = vecq,
       row_parts = row_parts, stub = stub)
}

# ============================================================================
#  .ard_template()
# ============================================================================

# The second half of a generated script: the as_rtftables() call, plus the
# One banner line padded to a constant width, so the generated script reads
# as a script rather than as a dump.
.ard_bar <- function(text = "", char = "-", width = 70L) {
  if (!nzchar(text)) return(paste0("# ", strrep(char, width - 2L)))
  pad <- width - 5L - nchar(text)
  paste0("# ", strrep(char, 2L), " ", text, " ", strrep(char, max(pad, 3L)))
}

# `"name" = "value"` lines with the names padded to one width, so the reader
# sees the templates lined up and can delete whole rows cleanly.
.ard_aligned <- function(nms, vals, indent) {
  qn <- encodeString(nms, quote = "\"")
  paste0(indent, formatC(qn, width = max(nchar(qn)), flag = "-"),
         " = ", encodeString(vals, quote = "\""))
}

# Write the conversion code for you
#
# Reads an ARD and prints the runnable conversion code, filled in with the
# keys, hierarchy, contexts and statistics it actually found.  Because none
# of the structure is guessed from the object's attributes, the generated
# code is also a readable record of what the ARD contains.
#
# The emitted code is a starting point, not a finished table: in particular
# it does **not** invent a row order, because the level order of a factor is
# not recoverable from an ARD that was not built with `.attributes = TRUE`.
#
# @param ard A cards/cardx ARD.
# @param cols Key(s) that go across.  `NULL` (default) uses the first key
#   found and says so in a comment.
# @param hierarchy Optional nested hierarchy, outermost first.
# @section What it writes:
# Always three blocks, so the author deletes rather than remembers:
# the conversion written as the **pipe** --- `normalize_ard()`, a commented
# `dplyr::mutate()` and `widen_ard()` --- with the seam left open, because
# half of the users' report examples have to reach between the two steps
# (to derive a key from a statistic, to add a constant column, to indent a
# label); then the `col_header` (drafted from [pull_ard()] when one column
# key makes that decidable, and skipped entirely when
# several do, since `as_rtftables(header_sep = )` rebuilds the spanning
# header from the `"____"` in the names), and the [as_rtftables()]
# call with `stub = stub_spec()` derived from the row keys and the label column.
#
# @param pipe Which pipe to write the conversion with: `"%>%"` (magrittr),
#   `"|>"` (base R, which needs no package), or `"rstudio"` --- whichever
#   RStudio's own **Insert Pipe Operator** inserts, read from the
#   `insert_native_pipe_operator` preference (Tools > Global Options >
#   Code).  `NULL`, the default, reads `getOption("rtfreporter.ard_pipe")`,
#   then asks RStudio, then falls back to `"%>%"`, so the generated script
#   is written in the pipe you already write.  Pin it for everybody with
#   `options(rtfreporter.ard_pipe = "|>")` --- worth doing if two people
#   should get identical code from the same call, since the RStudio answer
#   is per-installation.  Outside RStudio (`Rscript`, CI, Positron) there
#   is nothing to read and the answer is `"%>%"`; naming `"rstudio"`
#   explicitly says so in a message, while the default stays quiet.
#
#   The fallback is magrittr's rather than base R's because the two are not
#   interchangeable in general: as of R 4.6 the placeholder `_` may still
#   appear only once per call and only as a named argument (or as the head
#   of a `$`/`[`/`[[`/`@` chain), while `%>%`'s `.` is positional and may
#   appear twice.  The generated pipeline uses no placeholder, so the two
#   are interchangeable *here* --- the choice decides what you may add at
#   the seam.  A `"%>%"` script opens with `library(magrittr)`; a `"|>"`
#   one needs no `library()` at all, because everything else is written
#   `rtfreporter::` / `rtfreporter::`-qualified.
# @param file Optional path to write the code to.
#
# @return The generated code, as an "rtfreporter_plan_code" character vector.
#
.ard_template <- function(ard, cols = NULL, hierarchy = character(),
                         file = NULL, pipe = NULL) {
  op <- .ard_pipe_op(pipe)
  f <- .ard_template_facts(ard, cols, hierarchy)
  d <- f$d; ra <- f$ra; keys <- f$keys; cols <- f$cols
  guessed <- f$guessed; rest <- f$rest; vars <- f$vars
  kinds <- f$kinds; overall <- f$overall; dig <- f$dig
  tok <- f$tok; q <- f$q; vecq <- f$vecq
  row_parts <- f$row_parts; stub <- f$stub

  # -- banner -----------------------------------------------------------
  L <- c(
    .ard_bar("", "="),
    "#  generated by rtfreporter::plan_template(form = \"widen\")",
    "#",
    paste0("#  keys       : ", paste(keys, collapse = ", ")),
    paste0("#  variables  : ",
           if (length(vars)) paste(utils::head(vars, 12), collapse = ", ")
           else "(none -- the rows come from `hierarchy`)"),
    paste0("#  kinds      : ", paste(kinds, collapse = ", ")),
    "#",
    "#  Three blocks follow.  Delete the ones this report does not need.",
    "#  Two things are NOT in the ARD and have to be added by hand:",
    "#    * row and column ORDER  ->  `levels = `",
    "#    * display labels        ->  `labels = `",
    if (guessed)
      "#  NOTE: `cols` was not given; the first key is used.  Check it."
    else NULL,
    if (length(rest))
      paste0("#  NOTE: keys outside `cols` became row keys: ",
             paste(rest, collapse = ", "))
    else NULL,
    if (overall)
      "#  NOTE: an overall sentinel is present; edit the `overall` label."
    else NULL,
    .ard_bar("", "="),
    "",
    # Everything else is `rtfreporter::` / `rtfreporter::`-qualified on purpose, so this is
    # the only line the script needs, and only for `%>%`.
    if (identical(op, "%>%"))
      c("library(magrittr)   # for %>% ; dplyr re-exports it too", "")
    else NULL)

  # -- 1. ARD -> table data.frame ---------------------------------------
  # Half the real reports need to reach between the two steps -- to derive a
  # key from a statistic, to add a constant column, to indent a label.
  # Showing the seam with an empty `mutate()` turns "you had to know to
  # split this" into "delete the line you do not need".
  norm_args <- c(
    if (length(hierarchy)) paste0("    hierarchy = ", vecq(hierarchy)) else NULL,
    if (overall) "    overall   = \"Any event\"        # <- label for the sentinel"
    else NULL)
  if (length(norm_args) > 1L) {
    norm_args[-length(norm_args)] <- paste0(norm_args[-length(norm_args)], ",")
  }
  head1 <- c(
    .ard_bar("1. ARD -> table data.frame"),
    paste0("tbl_df <- ard ", op),
    if (length(norm_args))
      c("  rtfreporter::normalize_ard(", norm_args, paste0("  ) ", op))
    else paste0("  rtfreporter::normalize_ard() ", op),
    # the trailing comment stays in one column whichever operator it is
    paste0("  # dplyr::mutate() ", op, strrep(" ", 34L - 20L - nchar(op)),
           "# <- a key derived from a statistic."),
    "  #                                  A constant heading or a label rule",
    "  #                                  goes in `rows` / `label` below.",
    "  rtfreporter::widen_ard(",
    paste0("    cols  = ", vecq(cols), ","),
    if (length(row_parts))
      paste0("    rows  = c(", paste(row_parts, collapse = ", "), "),")
    else NULL,
    if (length(hierarchy) > 1L)
      paste0("    label = c(label = ", q(utils::tail(hierarchy, 1L)), "),")
    else NULL)

  {
    cell_lines <- character(0)
    for (kd in kinds) {
      s <- d[!is.na(d$.kind) & d$.kind == kd, , drop = FALSE]
      have <- .ard_first_seen(s$stat_name)
      if (identical(kd, "continuous")) {
        cand <- c(
          "n"              = tok("N"),
          "Mean (SD)"      = paste0(tok("mean"), " (", tok("sd"), ")"),
          "Median"         = tok("median"),
          "Q1, Q3"         = paste0(tok("p25"), ", ", tok("p75")),
          "Min, Max"       = paste0(tok("min"), ", ", tok("max")),
          "CV (%)"         = tok("cv"),
          "Geometric Mean" = tok("geom_mean"),
          "95% CI"         = paste0(tok("conf.low"), ", ", tok("conf.high")))
        keepc <- vapply(cand, function(t)
          all(gsub("[{}]", "", gsub(":[^}]*", "", .ard_tokens(t))) %in% have),
          logical(1))
        cand <- cand[keepc]
        if (!length(cand)) next
        rows_txt <- .ard_aligned(names(cand), unname(cand), "        ")
        cell_lines <- c(cell_lines,
                        paste0("      ", kd, " = c("),
                        paste0(rows_txt, c(rep(",", length(rows_txt) - 1L), "")),
                        "      )")
      } else {
        tpl <- if (all(c("n", "p") %in% have)) paste0(tok("n"), " ({p:.1f%})")
               else if ("n" %in% have) tok("n") else paste0("{", have[1], "}")
        cell_lines <- c(cell_lines, paste0("      ", kd, " = ", q(tpl)))
      }
    }
    # a comma after every block but the last
    ends <- which(cell_lines == "      )" |
                    grepl("^      [a-z]+ = \"", cell_lines))
    if (length(ends) > 1L) {
      cell_lines[utils::head(ends, -1L)] <-
        paste0(cell_lines[utils::head(ends, -1L)], ",")
    }
    L <- c(L, head1, "    cells = list(", cell_lines, "    )", "  )")
  }

  # -- 2. column header --------------------------------------------------
  L <- c(L, "", .ard_bar("2. column header"))
  hdr_arg <- NULL
  if (length(cols) > 1L) {
    L <- c(L,
      "# Nothing to write here: as_rtftables(header_sep = ) rebuilds the",
      "# spanning header from the \"____\" in the column names.")
  } else {
    n <- tryCatch(pull_ard(ard, cols = cols), error = function(e) NULL)
    if (!is.null(n)) {
      L <- c(L,
        "# The denominator each percentage used, straight out of the ARD.",
        paste0("#   pull_ard() found  ",
               paste0(names(n), " = ", as.integer(n), collapse = ",  ")),
        paste0("arm_n      <- rtfreporter::pull_ard(ard, cols = ", vecq(cols), ")"),
        "col_header <- c(",
        "  \"Characteristic\",",
        paste0("  paste0(names(arm_n), \"\\nN = \", as.integer(arm_n))"),
        ")")
      hdr_arg <- "  col_header = col_header,"
    } else {
      L <- c(L,
        "# The header denominator is not decidable from this ARD alone.",
        paste0("# Run  rtfreporter::pull_ard(ard, cols = ", vecq(cols), ")"),
        "# read the list of candidates it prints, then name the one you want:",
        paste0("#   arm_n <- rtfreporter::pull_ard(ard, cols = ", vecq(cols),
               ", variable = \"<pick one>\")"))
    }
  }

  # -- 3. table data.frame -> RTF pages ----------------------------------
  L <- c(L, "",
    .ard_bar("3. table data.frame -> RTF pages"),
    "pages <- rtfreporter::as_rtftables(",
    "  tbl_df,",
    paste0("  stub       = stub_spec(", vecq(stub), "),   # row keys plus the label column"),
    hdr_arg,
    "  group_by   = \"indent\",",
    "  blank_rows = \"between_groups\",",
    "  split      = \"group_safe\",",
    "  max_rows   = 22,",
    "  border     = \"tfl\"",
    ")")

  code <- L[!vapply(L, is.null, logical(1))]
  if (!is.null(file)) writeLines(code, file)
  structure(code, class = "rtfreporter_plan_code")
}


# ============================================================================
#  package-level help
# ============================================================================

#' Tables from a cards/cardx ARD
#'
#' @description
#' A small family that turns an **ARD** (Analysis Results Data, as produced by
#' \pkg{cards} and \pkg{cardx}) into the table `data.frame` that
#' [as_rtftables()] consumes.  The target is *one ARD record, one table row*.
#' Layouts that print one record over two lines are done on the returned data
#' frame, or on the long frame from [normalize_ard()]; marginal totals are
#' made by [plan_total()] (`direction = `).
#'
#' @section The functions:
#' \describe{
#'   \item{[list_ard_keys()]}{What keys, variables, contexts and statistics an ARD
#'     actually holds.}
#'   \item{[normalize_ard()]}{ARD to a flat, explicitly keyed long table.}
#'   \item{[widen_ard()]}{Long table to the wide table data.frame.}
#'   \item{`plan_template(form = "widen")`}{Emit runnable conversion code for a given ARD.}
#'   \item{[overall_row()]}{Where the table's overall row comes from.}
#'   \item{[pull_ard()]}{A statistic keyed like the spread columns, for a
#'     column header or an overall row.}
#'   \item{tflspec}{The Excel definition of a table (`tflspec::tfl_table_spec()`)
#'     and `tflspec::tfl_table_plan()`, which builds a plan from it.}
#' }
#'
#' @section Nothing is read from the object's attributes:
#' A cards ARD carries attributes as well as rows, but they are not a contract:
#' `attr(ard, "args")` lists `by` and `variables` in a different order per
#' generator and cannot tell them apart, it keeps only the **first** operand's
#' value after `dplyr::bind_rows()`, and it is not updated when the ARD is
#' filtered.  The ARD's class survives `bind_rows()` with a differently shaped
#' ARD, so dispatching on it is no safer.  Every structural decision here comes
#' from an explicit argument instead; only the tibble's rows are inspected.
#'
#' @section The cell template grammar:
#' A template is a string with `{...}` tokens naming statistics:
#' \tabular{ll}{
#'   `{mean}`      \tab the value \pkg{cards} itself formatted (`fmt_fun`) \cr
#'   `{mean:.1f}`  \tab 1 decimal place, rounded per `rounding` \cr
#'   `{p:.1f\%}`   \tab multiplied by 100 first, then 1 decimal \cr
#'   `{mean:.3s}`  \tab 3 significant digits \cr
#'   `{n:d}`       \tab integer \cr
#'   `{n:stat}`    \tab the `stat` column, `as.character()`, untouched \cr
#'   `{mean:stat_fmt}` \tab the `stat_fmt` column, demanded
#' }
#' An ARD carries two values per statistic and both are reachable: a token
#' the two specs that reach them are spelled as the ARD spells them, so there
#' is no mapping to learn.  `:stat_fmt` takes the string \pkg{cards} formatted
#' and **errors** when this ARD has none, because that is a demand; `:stat`
#' takes the value untouched, character statistics such as `method` included;
#' any other spec formats `stat` here.  A **bare** token is the forgiving one
#' --- it prefers `stat_fmt` and falls back to `stat` --- since `stat_fmt` is
#' optional and an ARD built without `fmt_fun` would otherwise produce
#' nothing.  The two differ for a proportion: \pkg{cards} writes `61.6` into
#' `stat_fmt` while `stat` holds `0.616`, so `{p}` and `{p:.1f\%}` agree and
#' `{p:.1f}` does not.  For `stats = "rows"`, where a value goes into the cell without
#' a template, `widen_ard(value = )` makes the same choice.
#' A template whose statistics are not all present yields `NA`, which is what
#' lets `c("{n} ({p})", "{n}")` act as a fallback chain.  A **named** vector of
#' templates produces one table row per element, the name being the row label:
#' that is how `Min` and `Max` become a single `Min, Max` line.
#'
#' @section How a `cells` entry is chosen (and why it survives a cards upgrade):
#' `context` is a \pkg{cards} implementation detail and it moves.
#' `ard_continuous()` stamps `"continuous"`, but its rename (cards 0.7.0)
#' `ard_summary()` stamps `"summary"`; `ard_categorical()` stamps
#' `"categorical"`, but `ard_tabulate()` stamps `"tabulate"`.  Keying `cells`
#' on the context alone would tie your script to one \pkg{cards} generation and
#' produce **no cells at all** against another.
#'
#' So every summary -- a variable under one context -- is also classified
#' from what its rows actually contain, its **kind**:
#' \describe{
#'   \item{`"categorical"`}{the summary has levels to enumerate (some
#'     `variable_level` is present): a factor, a dichotomous value of interest,
#'     a hierarchy term.}
#'   \item{`"continuous"`}{it does not -- one row per statistic of one numeric
#'     variable.}
#' }
#' A variable both summarised and tabulated in one ARD is two summaries, and
#' gets one kind for each.
#' That reading is structural, so it is the same on every \pkg{cards} version,
#' past and future.  A `cells` entry is then matched in this order:
#' \enumerate{
#'   \item the analysis variable's own name;
#'   \item `context`, with the known spellings treated as equivalent;
#'   \item the kind, likewise;
#'   \item `"default"`.
#' }
#' Step 2 lets a context-specific entry win where you wrote one -- cardx's
#' `"proportion_ci"`, `"survival"`, `"stats_t_test"` and friends.  Step 3 is
#' what keeps `continuous` / `categorical` (or `summary` / `tabulate`, either
#' spelling) working when \pkg{cards} renames a verb again.
#'
#' [list_ard_keys()] prints both: the contexts, which are version-specific, and the
#' kinds, which are not.
#'
#' @section Where a value lives depends on how the ARD was built:
#' Two things a table needs have no fixed home in an ARD, because cards offers
#' more than one way to produce them.  Neither is guessed:
#' \describe{
#'   \item{the overall row}{`ard_stack_hierarchical(over_variables = TRUE)`
#'     writes an "any event" row as the sentinel variable
#'     `..ard_hierarchical_overall..`; summarise each level separately and bind
#'     the results and there is no sentinel -- that block counts the treatment
#'     itself, so the arm sits in `variable` / `variable_level`.
#'     [overall_row()] says which.}
#'   \item{the denominator}{in one ARD `stat_name == "N"` is the per-arm
#'     denominator on the summary rows and the **study** total on the by
#'     variable's own rows, where the per-arm count is `n` instead; and an
#'     author may compute their own.  [pull_ard()] names the statistic and
#'     lists the candidates when the choice is ambiguous.}
#' }
#' Column headers are rtfreporter's own job -- `col_header` takes a plain
#' character vector -- so [widen_ard()] builds the body only, and
#' [pull_ard()] is there when the header needs a number that must agree with
#' the percentages.
#'
#' @name ard-tables
#' @seealso [as_rtftables()], [stub_cols()]
NULL

# The ARD's key columns no role names (normalize_ard() puts the keys before
# `variable`): a group widen_ard() would have to spread, when `cols` is
# left out.  None: the table is one column.
.ard_free_keys <- function(d, rows, label) {
  at <- match("variable", names(d))
  if (is.na(at) || at <= 1L) return(character())
  keys <- names(d)[seq_len(at - 1L)]
  refs <- c(as.character(unlist(rows, use.names = FALSE)),
            as.character(unlist(label, use.names = FALSE)))
  keys <- setdiff(keys, c(refs, ".all"))
  keys[vapply(keys, function(k) {
    v <- as.character(d[[k]])
    any(!is.na(v) & nzchar(v))
  }, NA)]
}
