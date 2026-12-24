# ============================================================================
#  The row pagination as_rtftables() runs: data.frame -> per-page list
# ============================================================================
#
#  (The exported paginate() generic that once wrapped this was removed in
#  0.9.0; as_rtftables() is the entry point.)
#
#  Design notes
#  ------------
#  *  .paginate_df() returns a list of data.frames, each
#     with two attributes the rest of rtfreporter understands:
#         rtf_blank_rows      integer positions of blank separator rows
#         rtf_paginate_meta   list( strategy, group_col, page_index, ... )
#     so an unmodified `rtf_tables(list)` consumes the result directly.
#  *  The blank-row positions and the group / split logic are deliberately
#     pure-R / pure-data.frame -- they do not touch the renderer, the gt
#     formatting machinery, or any RTF-specific concept.  That keeps the
#     algorithm reusable for future table-object types.
#
#  Splitting strategies (selectable via `split =`)
#  ----------------------------------------------
#    "none"        return the input as one page; no row limit checked.
#    "rows"        cut at the explicit positions in `split_rows`.
#    "group_safe"  pack whole groups onto a page; spill on overflow.
#                  A group that on its own exceeds `max_rows` is
#                  force-split with (Cont.) continuation rows.
#    "group_force" cut every `max_rows`; when the cut falls inside a
#                  group, insert a (Cont.) header row at the top of the
#                  next page repeating the group label without the
#                  summary value.
#
#  Group identification
#  --------------------
#  `group_col = NULL` (default) auto-detects groups from the **first
#  column**: a row whose first column starts with a non-space character
#  opens a new group; subsequent rows starting with a space are sub-rows
#  of the same group.  This matches the standard clinical TFL convention
#  of indenting sub-rows under a parent label.
#
#  `group_col = "name"` or `group_col = 2L` treats consecutive identical
#  values of that column as a single group (RLE-based, order-preserving).
# ============================================================================


# Extract a gt_tbl's rendered body as a plain tibble/data.frame with gt's
# non-breaking spaces normalised to regular spaces (so indent-based group
# detection works).  Used by as_rtftables().
.extract_gt_body <- function(x) {
  .need_pkg("gt", "Reading a gt_tbl")
  body <- gt::extract_body(x, output = "rtf")
  body[] <- lapply(body, function(col) {
    if (is.character(col)) gsub("\u00a0", " ", col, fixed = TRUE) else col
  })
  body
}


# Internal core: the data.frame pagination algorithm as_rtftables() runs.
# Returns a list
# of per-page data.frames, each carrying `rtf_blank_rows` and
# `rtf_paginate_meta` attributes (and names() when the split is value-based).
.paginate_df <- function(x,
                                 max_rows    = NULL,
                                 split       = c("none", "rows",
                                                  "group_safe", "group_force",
                                                  "by_value"),
                                 split_rows  = NULL,
                                 group_col   = NULL,
                                 group_by    = c("auto", "indent", "value",
                                                 "filled"),
                                 page_by     = NULL,
                                 cont_label  = " (Cont.)",
                                 min_group_rows   = 2L,
                                 blank_rows       = NULL,
                                 blank_row_first  = FALSE,
                                 blank_row_end    = FALSE,
                                 count_blank_rows = FALSE,
                                 # Columns that will not be printed (the
                                 # `drop_cols` carriers).  A row whose only
                                 # content is in one of them is a blank row on
                                 # the page, which is what the page-edge
                                 # accounting has to see (#362).
                                 blank_ignore     = character(0),
                                 align_count_pct  = FALSE,
                                 cell_format      = NULL,
                                 na               = "",
                                 collapse_repeats = NULL,
                                 # A listing's record-id column: repeats are
                                 # judged within a record first (#505).
                                 collapse_record  = NULL,
                                 # rtf_tables(first_rows = ): the first page
                                 # holds these rows, the rest is paginated
                                 # as the other arguments say (R/flow.R)
                                 first_rows       = NULL,
                                 # Explicit blank positions already resolved
                                 # on this body (a page_by partition gets its
                                 # share of the whole body's, #1028)
                                 body_blanks      = NULL,
                                 ...) {
  # `split` is either one of the built-in strategy names (character) or a
  # user-supplied custom function that cuts the body into per-page chunks.
  is_custom_split <- is.function(split)
  if (!is_custom_split) split <- match.arg(split)
  group_by <- match.arg(group_by)

  # One positive whole number of rows: 0, a negative number, a fraction or
  # TRUE used to make the group-aware splits loop forever, NA or Inf to stop
  # with "missing value where TRUE/FALSE needed".
  .is_count <- function(v, min) {
    is.numeric(v) && length(v) == 1L && is.finite(v) && v >= min &&
      v == round(v)
  }
  if (!is.null(max_rows) && !.is_count(max_rows, 1)) {
    stop("`max_rows` must be a single positive whole number (rows) or NULL.",
         call. = FALSE)
  }
  if (!.is_count(min_group_rows, 0)) {
    stop("`min_group_rows` must be a single non-negative whole number (rows).",
         call. = FALSE)
  }
  if (!is.null(split_rows) &&
      (!is.numeric(split_rows) || anyNA(split_rows) ||
       any(!is.finite(split_rows)) || any(split_rows != round(split_rows)))) {
    stop("`split_rows` must be whole row positions (numbers) or NULL.",
         call. = FALSE)
  }
  if (!is.character(cont_label) || length(cont_label) != 1L ||
      is.na(cont_label)) {
    stop("`cont_label` must be a single string, e.g. \" (Cont.)\".",
         call. = FALSE)
  }
  for (a in c("blank_row_first", "blank_row_end", "count_blank_rows")) {
    v <- get(a)
    if (!is.logical(v) || length(v) != 1L || is.na(v)) {
      stop(sprintf("`%s` must be TRUE or FALSE.", a), call. = FALSE)
    }
  }
  if (!is_custom_split) {
    if (split %in% c("group_safe", "group_force") && is.null(max_rows)) {
      stop("`max_rows` is required when split = \"", split, "\".",
           call. = FALSE)
    }
    if (split == "rows" && is.null(split_rows)) {
      stop("`split_rows` is required when split = \"rows\".", call. = FALSE)
    }
  }

  # Optional cell-format pass: rewrite the body cells column-by-column to a
  # uniform display width BEFORE splitting, so every chunk inherits the
  # cleaned-up cells.  `cell_format` (a function, a built-in's name, or a list
  # of either) takes precedence; `align_count_pct = TRUE` is the long-standing
  # shorthand for the built-in "n (xx.x)" realigner, and a name there means
  # the same as it does in `cell_format`.
  #
  # `na` is a display substitution, not a formatting option, so it runs whether
  # or not either of those is set -- and it runs FIRST, which is what makes the
  # two compose: the aligners below then see the token as ordinary text and pad
  # it into the count field.  It is also why this belongs here rather than
  # further down: `collapse_repeats` writes `NA` per page, AFTER the split, to
  # blank out repeated values, and those must stay blank.
  na <- .check_na_text(na)
  x  <- .replace_na_df(x, na)
  fmt <- if (!is.null(cell_format)) cell_format else
    .resolve_align_count_pct(align_count_pct)
  if (!is.null(fmt)) {
    arg <- if (!is.null(cell_format)) "cell_format" else "align_count_pct"
    fl  <- .resolve_cell_format(fmt, ncol(x), arg)
    if (!is.null(fl)) x <- .apply_cell_format(x, fl, na = na)
  }

  # `page_by`: the OUTER level.  The body is partitioned on the BY column(s)
  # first -- a new page whenever the value changes -- and every setting below
  # (the split, max_rows, group_col/group_by, blank rows, collapse_repeats)
  # then applies WITHIN one partition.  This is done by recursing on this same
  # function, so there is no second pagination engine to keep in step: each
  # partition goes through the identical machinery, one level down, with the
  # body-wide passes above already applied (hence cell_format = NULL, na = "").
  if (!is.null(first_rows) && (is_custom_split || !is.null(page_by))) {
    stop("`first_rows` paginates one table by rows or groups: not with `page_by` or a custom `split`.",
         call. = FALSE)
  }
  if (!is.null(page_by)) {
    args <- mget(setdiff(names(formals(sys.function())), "..."))
    return(.paginate_by_page(args, list(...)))
  }

  # An explicit position in `blank_rows` counts rows of the WHOLE body, not of
  # each page (#1028): `c(3, 12)` is one blank after body row 3 and one after
  # body row 12, on whichever pages those rows land; 0 is before the body's
  # first row and -1 after its last.  So the positions are resolved here, once,
  # and carried to the pages by the body rows they follow; only the separator
  # rules ("between_groups", blank_rows_by_change() / _by_rule()) are resolved
  # per page.  A blank after a page's last row stays at that page's foot: it
  # is not carried to the top of the next page.
  bparts     <- .split_blank_spec(blank_rows)
  is_pos     <- function(s) is.numeric(s) && !is.list(s)
  body_pos   <- sort(unique(c(
    as.integer(body_blanks),
    .body_blank_positions(Filter(is_pos, bparts$explicit), nrow(x)))))
  blank_rest <- c(bparts$separator, Filter(Negate(is_pos), bparts$explicit))
  blank_rows <- if (length(blank_rest)) blank_rest else NULL

  # count_blank_rows: materialise the resolved blank positions as empty marker
  # rows BEFORE splitting, so they count toward `max_rows`.  Positions come from
  # the `blank_rows` spec (resolved on the full body, via set_blank_rows()) plus
  # any `rtf_blank_rows` attribute already on the input.  The markers are
  # collapsed back to the public attribute per page in Step 2.
  # `group_by = "auto"` has to be settled BEFORE the markers go in.  A
  # materialised blank leaves an EMPTY cell in the group column, and
  # .detect_group_mode() reads a value-grouped column with empty cells as
  # "filled" -- under which every non-empty cell opens a group, so every row
  # becomes its own group and `split = "group_safe"` is free to cut anywhere
  # (#330).  Resolving here is a no-op when nothing is materialised, because
  # the body the detector sees is then the same one.  `group_col = NULL` reads
  # the groups from column 1, so that column is settled the same way (#824).
  if (identical(group_by, "auto") && isTRUE(count_blank_rows)) {
    gidx <- tryCatch(.resolve_group_col(group_col, x), error = function(e) NULL)
    if (is.null(gidx) && ncol(x) >= 1L) gidx <- 1L
    if (!is.null(gidx) && length(gidx) == 1L && !is.na(gidx)) {
      group_by <- .detect_group_mode(as.character(x[[gidx]]))
    }
  }

  materialised_blanks <- FALSE
  if (isTRUE(count_blank_rows)) {
    # Separator-derived and explicitly-requested blanks are resolved apart, so
    # the markers can be told which is which.  Only the separators are subject
    # to the page-edge rule when the pages are cut (#332).
    parts <- .split_blank_spec(blank_rows)
    grab  <- function(spec) {
      if (is.null(spec)) return(integer(0))
      p <- attr(set_blank_rows(x, blank_rows = spec, group_col = group_col,
                               group_by = group_by),
                "rtf_blank_rows", exact = TRUE)
      if (is.numeric(p)) as.integer(p) else integer(0)
    }
    # The explicit positions are the whole body's (#1028), 0 included: a
    # marker before the first row takes a row of page 1 like any other.
    in_attr  <- attr(x, "rtf_blank_rows", exact = TRUE)
    in_attr  <- .body_blank_positions(
      list(if (is.numeric(in_attr)) in_attr), nrow(x))
    sep_pos  <- grab(parts$separator)
    exp_pos  <- c(body_pos, grab(parts$explicit), in_attr)
    keep <- function(p) unique(p[p >= 0L & p <= nrow(x)])
    sep_pos <- keep(sep_pos)
    exp_pos <- setdiff(keep(exp_pos), sep_pos)   # an explicit hit wins nothing
    pos     <- sort(c(sep_pos, exp_pos))
    if (length(pos) > 0L) {
      x <- .materialize_blank_markers(x, pos,
                                      separator = pos %in% sep_pos)
      materialised_blanks <- TRUE
    }
  } else if (length(body_pos)) {
    # Each row remembers its place in the body, so a page knows which of the
    # whole body's positions fall on it (a continuation row has none).
    x[[.BODY_ROW]] <- seq_len(nrow(x))
  }

  # Preserve the input's class chain (so a tibble in → tibbles out).
  # We re-apply this to each chunk at the end because some internal
  # operations (rbind() with mixed inputs, row-index subsetting with
  # `[`) can intermittently strip non-data.frame classes.
  input_class <- class(x)

  # Step 1: split into raw chunks.  A custom function implements only the
  # split; the shared post-processing below (blank rows, meta, and -- in
  # as_rtftables() -- per-page assembly + header/width/style replication) is
  # reused unchanged.  The function receives the (cell-formatted) body plus
  # context arguments and must return a non-empty list of data.frames; named
  # elements become page names (as with "by_value").
  if (is_custom_split) {
    chunks <- split(x, max_rows = max_rows, group_col = group_col,
                    group_by = group_by,
                    cont_label = cont_label, min_group_rows = min_group_rows)
    if (!is.list(chunks) || length(chunks) == 0L ||
        !all(vapply(chunks, is.data.frame, logical(1L)))) {
      stop("A custom `split` function must return a non-empty list of ",
           "data.frames.", call. = FALSE)
    }
  } else {
    # The built-in strategies, called directly.  They used to be reached
    # through exported page_split_*() factories, which existed only so a
    # strategy could be *configured* -- and configuring one meant `group_col`
    # could be named in two places at once, which is what made #328 possible.
    # With the factories gone there is one declaration site per setting, so
    # that class of disagreement is unrepresentable rather than fixed.
    need_rows <- function(what) {
      if (is.null(max_rows)) {
        stop(sprintf("`max_rows` is required for %s pagination.", what),
             call. = FALSE)
      }
      as.integer(max_rows)
    }
    # Under `count_blank_rows = TRUE`, `max_rows` is what the page PRINTS, so
    # the page-edge blanks count too (#362).  Under FALSE nothing inserted
    # counts, at the edges or between groups, and these stay off.
    edge_first <- isTRUE(count_blank_rows) && isTRUE(blank_row_first)
    edge_end   <- isTRUE(count_blank_rows) && isTRUE(blank_row_end)
    grouped <- function() {
      gidx <- .resolve_group_col(group_col, x)
      # The group-aware splits write the `" (Cont.)"` label back into the group
      # column, and a factor cannot take a value that is not one of its levels:
      # a data.frame silently turns the label into NA (with a warning) and a
      # tibble errors outright (#352).  So coerce that ONE column to character
      # here -- the point where all three group-aware strategies converge, and
      # late enough that nothing upstream sees the change: `sort_by` has already
      # ordered the body by the factor's LEVELS (coercing earlier would silently
      # re-sort it alphabetically), and the `na` / `cell_format` passes are done.
      # Doing it inside .split_group_force() instead would leave the pages cut
      # before the first continuation as factors and the rest as characters, and
      # .split_group_safe()'s buffer would then rbind() the two together.
      cidx <- if (is.null(gidx)) 1L else gidx
      if (ncol(x) >= cidx && !is.character(x[[cidx]]) && !is.list(x[[cidx]])) {
        x[[cidx]] <<- as.character(x[[cidx]])
      }
      info <- info_override %||% .compute_group_info(x, gidx, group_by)
      # A listing's group is a record, which has no heading to continue: a
      # record longer than a page goes on at the next page's top, with no
      # continuation row before it (#881, as a separator at a page edge is
      # dropped, #859).
      info$no_cont <- !is.null(collapse_record) && length(gidx) == 1L &&
        !is.na(gidx) && identical(names(x)[gidx], collapse_record)
      # A listing grouped by something larger than its record (a block of
      # one value) is cut between records, not inside one.
      if (!is.null(collapse_record) && !isTRUE(info$no_cont)) {
        info$record <- collapse_record
        info <- .record_whole_groups(info, x[[collapse_record]])
      }
      list(idx = gidx, info = info)
    }
    info_override <- NULL
    mgr <- as.integer(min_group_rows %||% 2L)
    # A `collapse_repeats` cell that repeats the row above prints empty, so a
    # listing record's blank row, which carries its key value down (#742),
    # still prints blank (#859).
    blank_repeat <- names(x)[.resolve_collapse_cols(collapse_repeats, x)]
    cut_rows <- function() switch(split,
      none        = list(x),
      rows        = {
        if (is.null(split_rows)) {
          stop("`split_rows` is required for row-position pagination.",
               call. = FALSE)
        }
        .split_by_rows(x, split_rows)
      },
      group_safe  = { g <- grouped()
                      .split_group_safe(x, g$info, need_rows("group_safe"),
                                        cont_label, g$idx, mgr,
                                        edge_first = edge_first,
                                        edge_end   = edge_end,
                                        blank_ignore = blank_ignore,
                                        blank_repeat = blank_repeat) },
      group_force = { g <- grouped()
                      .split_group_force(x, g$info, need_rows("group_force"),
                                         cont_label, g$idx, mgr,
                                         edge_first = edge_first,
                                         edge_end   = edge_end,
                                         blank_ignore = blank_ignore,
                                         blank_repeat = blank_repeat) },
      by_value    = { g <- grouped()
                      .split_by_value(x, g$info,
                                      if (is.null(max_rows)) NULL
                                      else as.integer(max_rows),
                                      cont_label, g$idx, mgr) }
    )
    if (is.null(first_rows) || as.integer(first_rows) >= nrow(x)) {
      chunks <- if (is.null(first_rows)) cut_rows() else list(x)
    } else {
      if (split %in% "by_value") {
        stop("`first_rows` paginates by rows or groups: not split = \"by_value\".",
             call. = FALSE)
      }
      fr <- seq_len(as.integer(first_rows))
      # A listing record is not cut by the first page either: the cut moves
      # back to where the record starts (unless it starts the page).
      if (!is.null(collapse_record) && collapse_record %in% names(x)) {
        rec <- x[[collapse_record]]
        k <- length(fr)
        if (!is.na(rec[k]) && !is.na(rec[k + 1L]) && rec[k] == rec[k + 1L]) {
          st <- k
          while (st > 1L && !is.na(rec[st - 1L]) && rec[st - 1L] == rec[k]) {
            st <- st - 1L
          }
          if (st > 1L) fr <- seq_len(st - 1L)
        }
      }
      # A group split reads the groups on the whole body, so the rest knows
      # whether it opens inside the group the first page cut (#856).
      g_all <- if (split %in% c("group_safe", "group_force")) {
        need_rows(split)
        grouped()
      }
      whole <- x
      x <- whole[-fr, , drop = FALSE]
      # (split = "rows": its row positions are the whole table's)
      if (identical(split, "rows")) {
        split_rows <- as.integer(split_rows) - length(fr)
        split_rows <- split_rows[split_rows > 0L]
      }
      if (!is.null(g_all)) {
        rest_info <- lapply(g_all$info[c("id", "label", "headers")],
                            function(v) v[-fr])
        rest_info$inner <- g_all$info$inner[-fr, , drop = FALSE]
        rest_info$mode <- g_all$info$mode
        rest_info$record <- g_all$info$record
        # The rest opens inside a group when a row of the cut group (not
        # only its separators: counted ones, or blank rows such as a listing
        # record's) follows the cut: it then opens with the group's
        # continuation row, which counts toward its first page's `max_rows`,
        # as a cut by `max_rows` does.  Not with `max_rows = 1`, where the
        # continuation row would fill the page alone.  A group whose only
        # rows past the cut are separators is not continued, and those
        # separators, which would open the rest, are dropped (#859).
        last <- length(fr)
        gid  <- g_all$info$id
        k <- last + 1L
        inside <- FALSE
        while (k <= nrow(whole) && !is.na(gid[last]) && !is.na(gid[k]) &&
               gid[k] == gid[last]) {
          if (!.is_separator_row(whole, k, blank_ignore, blank_repeat)) {
            inside <- TRUE; break
          }
          k <- k + 1L
        }
        if (!inside && k > last + 1L) {
          drop <- seq_len(k - last - 1L)
          x <- x[-drop, , drop = FALSE]
          rest_info <- lapply(rest_info[c("id", "label", "headers")],
                              function(v) v[-drop])
          rest_info$inner <- g_all$info$inner[-c(fr, last + drop), , drop = FALSE]
          rest_info$mode <- g_all$info$mode
          rest_info$record <- g_all$info$record
        }
        if (inside && as.integer(max_rows) >= 2L && !isTRUE(g_all$info$no_cont)) {
          label <- g_all$info$label[last]
          inner <- .inner_headings(g_all$info, k)
          inner <- inner[inner <= last]
          if (as.integer(max_rows) < length(inner) + 2L) inner <- integer(0)
          for (t in rev(c(label, g_all$info$inner$text[inner]))) {
            x <- add_cont_label(x, t, cont_label, col = g_all$idx %||% 1L)
          }
          add <- 1L + length(inner)
          rest_info$id      <- c(rep(gid[last], add), rest_info$id)
          rest_info$label   <- c(rep(label, add), rest_info$label)
          rest_info$headers <- c(TRUE, rep(FALSE, length(inner)), rest_info$headers)
          if (!is.null(rest_info$inner)) {
            rest_info$inner <- rbind(.cont_levels(g_all$info$inner, label, inner),
                                     rest_info$inner)
          }
        }
        info_override <- rest_info
      }
      rest <- if (nrow(x) > 0L) cut_rows() else list()
      info_override <- NULL
      x <- whole
      chunks <- c(list(whole[fr, , drop = FALSE]), unname(rest))
    }
  }
  strategy <- if (is_custom_split) "custom" else split

  # A page the cut left holding counted blanks and nothing else -- position 0
  # with no room beside the first group, say -- is not a page: its blanks had
  # no room where they belong, and are dropped (#1028).
  if (materialised_blanks && length(chunks) > 1L) {
    only_blank <- vapply(chunks, function(ch) {
      v <- suppressWarnings(as.integer(ch[[".__rtf_blank__"]]))
      nrow(ch) > 0L && length(v) == nrow(ch) && all(!is.na(v) & v != .MARK_DATA)
    }, logical(1L))
    if (any(only_blank) && !all(only_blank)) chunks <- chunks[!only_blank]
  }

  # Step 2: attach blank-row positions (via the standalone helper
  # set_blank_rows()) + paginate meta on each chunk.
  #
  # `collapse_repeats` (repeat suppression) is applied PER PAGE here, after the
  # split and after blank handling -- so the split still saw the original
  # repeated values (group boundaries / (Cont.) labels stay correct) and the
  # materialised blank-marker rows are already gone (they must not break a run).
  # Each page restarts the suppression, so a group continued onto the next page
  # shows its label again at the top.
  collapse_idx <- .resolve_collapse_cols(collapse_repeats, x)
  # A value split on a named group column cuts the pages on that column, so
  # each page knows its value by the column's name too (`page_values`, what
  # a `{<column>}` token is filled from).  Not for an indent-detected group:
  # that is a position in the body, not a column's value.
  by_value_col <- if (identical(strategy, "by_value") && !is.null(group_col)) {
    gi <- tryCatch(.resolve_group_col(group_col, x), error = function(e) NULL)
    if (length(gi) == 1L && !is.na(gi)) names(x)[gi]
  }
  n_pages     <- length(chunks)
  chunk_names <- names(chunks)        # may be NULL for non-named splits
  out <- lapply(seq_along(chunks), function(i) {
    chunk <- chunks[[i]]
    page_values <- if (!is.null(by_value_col) && !is.null(chunk_names)) {
      .column_page_value(chunk[[by_value_col]], by_value_col, chunk_names[i])
    }
    # Restore the input's class chain so tibble-ness survives.
    class(chunk) <- input_class
    rownames(chunk) <- NULL
    if (materialised_blanks) {
      # Collapse the materialised markers back to the public attribute; the
      # blank positions are already counted, so only blank_row_first/_end (page
      # furniture) are added on top here.
      # A position the whole body names that the cut left at the top of a
      # later page sits at the foot of the page before, which is full: it is
      # not carried over (#1028).
      chunk <- .collapse_blank_markers(chunk,
                                       blank_row_first = blank_row_first,
                                       blank_row_end   = blank_row_end,
                                       top_explicit    = i == 1L)
    } else {
      rows_in_body <- chunk[[.BODY_ROW]]
      chunk[[.BODY_ROW]] <- NULL
      # A continuation row ("B (Cont.)") opens the group it continues, so
      # "between_groups" must not read a group change between it and B's
      # rows: give it B's value while the blanks are placed (#824).
      cidx <- tryCatch(.resolve_group_col(group_col, chunk),
                       error = function(e) NULL) %||% 1L
      gv   <- if (nrow(chunk) >= 2L && ncol(chunk) >= cidx) chunk[[cidx]]
      is_cont <- is.character(gv) && !is.na(gv[2L]) && nzchar(cont_label %||% "") &&
        identical(gv[1L], paste0(gv[2L], cont_label))
      if (is_cont) chunk[[cidx]][1L] <- gv[2L]
      chunk <- set_blank_rows(chunk,
                               blank_rows      = blank_rows,
                               blank_row_first = blank_row_first,
                               blank_row_end   = blank_row_end,
                               group_col       = group_col,
                               group_by        = group_by)
      if (is_cont) {
        br <- attr(chunk, "rtf_blank_rows", exact = TRUE)
        chunk[[cidx]][1L] <- gv[1L]
        attr(chunk, "rtf_blank_rows") <- br
      }
      if (!is.null(rows_in_body)) {
        br <- sort(unique(c(attr(chunk, "rtf_blank_rows", exact = TRUE),
                            .body_blanks_local(body_pos, rows_in_body))))
        attr(chunk, "rtf_blank_rows") <- if (length(br)) br else NULL
      }
    }
    if (length(collapse_idx)) {
      rec <- if (!is.null(collapse_record) && collapse_record %in% names(chunk))
        chunk[[collapse_record]]
      # A continuation row ("MILD (Cont.)") that heads a listing's page
      # already shows the value its first record would repeat: that record
      # reads it as a repeat of the row above, and prints it blank.
      cvals <- NULL
      if (!is.null(rec) && nrow(chunk) >= 2L && nzchar(cont_label %||% "")) {
        cj <- tryCatch(.resolve_group_col(group_col, chunk),
                       error = function(e) NULL)
        gv <- if (length(cj) == 1L && !is.na(cj) && cj %in% collapse_idx)
          chunk[[cj]]
        if (is.character(gv) && !is.na(gv[2L]) &&
            identical(gv[1L], paste0(gv[2L], cont_label))) {
          cvals <- list(col = cj, label = gv[1L])
          chunk[[cj]][1L] <- gv[2L]
        }
      }
      chunk <- .collapse_repeats_chunk(chunk, collapse_idx, record = rec)
      if (!is.null(cvals)) chunk[[cvals$col]][1L] <- cvals$label
    }
    attr(chunk, "rtf_paginate_meta") <- list(
      strategy    = strategy,
      page_index  = i,
      total_pages = n_pages,
      group_col   = group_col,
      page_name   = if (!is.null(chunk_names)) chunk_names[i] else NULL
    )
    if (length(page_values)) {
      attr(chunk, "rtf_paginate_meta")$page_values <- page_values
    }
    # A value split's page is a GROUP page: record the group, the outer page
    # axis paginate_cols(order = ) sorts on (#824).  page_by + by_value
    # records it the same way (.order_and_name_pages()).
    if (identical(strategy, "by_value") && !is.null(chunk_names) &&
        !is.na(chunk_names[i]) && nzchar(chunk_names[i])) {
      attr(chunk, "rtf_paginate_meta")$page_group <- chunk_names[i]
    }
    chunk
  })
  # Carry chunk names through `lapply` (which otherwise drops them).
  if (!is.null(chunk_names)) names(out) <- .uniquify_page_names(chunk_names)
  out
}


# -- Internal: group identification ------------------------------------------

# Resolve a user-supplied group_col (name, integer, or NULL) to an integer

# ---------------------------------------------------------------------------
#  page_by: the OUTER page partition
# ---------------------------------------------------------------------------
#  `group_col` says where a GROUP boundary is; `page_by` says where a PAGE
#  boundary is, and what the page is called.  The two are different jobs, which
#  is why they are different arguments: the BY column starts a page and names
#  it, and the group column protects a block INSIDE that page.

# Resolve `page_by` to column indices in the body's own coordinates -- the same
# space as `group_col`, `sort_by`, `collapse_repeats` and `drop_cols`.
.resolve_page_by <- function(page_by, df) {
  if (is.null(page_by) || length(page_by) == 0L) return(integer(0))
  unique(as.integer(.resolve_col_indices(as.list(page_by), df, "page_by")))
}

# Last / next non-missing value carried onto the missing rows.
.carry_forward <- function(v) {
  i <- cumsum(!is.na(v))
  i[i == 0L] <- NA_integer_
  v[!is.na(v)][i]
}
.carry_back <- function(v) rev(.carry_forward(rev(v)))

# A row with no BY value of its own is a CONTINUATION, not a new page.
#
# The body reaching pagination is not always the source data: `stub_vars`
# inserts a LABEL ROW per hierarchy level, and such a row carries the stub text
# and nothing else -- every other column, the BY column included, is NA.  Keyed
# literally, each of those rows became its own partition: a one-row page
# holding only the stub label, splitting the run it was introducing in two.
#
# So a missing BY value takes the value of the row it introduces (the next real
# one) and, at the foot of the body where there is none, of the row it follows.
.fill_page_by_gaps <- function(v) {
  miss <- is.na(v) | !nzchar(trimws(v))
  if (!any(miss)) return(v)
  v[miss] <- NA_character_
  out <- .carry_back(v)
  prv <- .carry_forward(v)
  out <- ifelse(is.na(out), prv, out)
  ifelse(is.na(out), "", out)
}

# The record's own BY value, whole.  A listing wraps a value wider than its
# column over several lines, so the lines of one record are not the value: a
# page cut on them took "LIFE-", "THREATENIN" and "G" for three values and
# split one record over three pages.  The value comes from the data before it
# was wrapped (`values`, build_listing()'s record of it by record id); a body
# without it takes the record's lines joined.  A record with no value has ""
# -- a value of its own (a study's blank severity is a group of records, not a
# gap to fill from the neighbour).  NA for a row with no record (a stub's
# label row).
.record_by_value <- function(v, rec, values = NULL, name = NULL) {
  out <- rep(NA_character_, length(v))
  ok  <- !is.na(rec)
  if (!any(ok)) return(out)
  whole <- if (!is.null(values) && !is.null(name)) values[[name]]
  id <- as.integer(rec[ok])
  if (!is.null(whole) && all(id >= 1L & id <= length(whole))) {
    w <- as.character(whole)[id]
  } else {
    lines  <- ifelse(is.na(v) | !nzchar(trimws(v)), NA_character_, v)[ok]
    joined <- tapply(lines, id, function(z) paste(z[!is.na(z)], collapse = " "))
    w <- unname(joined[as.character(id)])
  }
  w[is.na(w)] <- ""
  out[ok] <- trimws(w)
  out
}

# The partitions `page_by` implies: one per DISTINCT BY value, holding every
# row that has it.  A page gathers its rows even when they are scattered --
# a value that comes back later belongs to the page it names, not to a new
# one -- and inside a page, and between pages, the body's own order stands.
#
# This is not the same as requiring the body to be sorted first.  Needing
# that is SAS's contract, not R's: R subsets by value and leaves the order
# alone, and a report whose rows are merely interleaved would otherwise lose
# half of each page without saying so.  On an already-grouped body -- the
# usual one -- this is exactly what the runs were.
.page_by_runs <- function(df, idx, record = NULL) {
  rec  <- if (!is.null(record) && record %in% names(df)) df[[record]]
  vals <- attr(df, "rtf_listing_values", exact = TRUE)
  keys <- lapply(idx, function(j) {
    v   <- as.character(df[[j]])
    out <- .fill_page_by_gaps(v)
    if (!is.null(rec)) {
      r <- .record_by_value(v, rec, vals, names(df)[j])
      out[!is.na(r)] <- r[!is.na(r)]
    }
    out
  })
  key  <- do.call(paste, c(keys, list(sep = "\r")))
  lab  <- do.call(paste, c(keys, list(sep = ", ")))
  cols <- names(df)[idx]
  lapply(unique(key), function(k) {
    rows <- which(key == k)
    # `values`: the same key by column, so a page can say which column it
    # was cut on as well as the value -- what a `{<column>}` token in a
    # title or a band is filled from (.page_values_of(), R/page_values.R).
    list(rows = rows, label = lab[rows[1L]],
         values = stats::setNames(vapply(keys, `[`, "", rows[1L]), cols))
  })
}

# ---------------------------------------------------------------------------
#  Page names: a HEADING, kept unique with a "...n" tail
# ---------------------------------------------------------------------------
#  Pages of one group / partition share a heading, so page names repeat -- and
#  a repeated name is a bad list name: `pages[["Period 1"]]`, RStudio's View()
#  and anything else that addresses a list BY NAME silently sees the first
#  match only.
#
#  So a repeated name carries a serial: "Period 1...1", "Period 1...2".  The
#  tail is "..." + digits, a spelling a real heading is unlikely to end in, and
#  everything that USES a page name as a heading -- `rtf_tables()`'s
#  auto_section / auto_title -- strips it first, so the printed heading is
#  "Period 1" and a run of them is still one section.  A name that occurs once
#  keeps no tail.
.PAGE_NAME_TAIL <- "[.][.][.][0-9]+$"

# The heading a page name carries, without its uniquifying tail.
.page_name_base <- function(nm) {
  if (is.null(nm)) return(nm)
  sub(.PAGE_NAME_TAIL, "", nm)
}

# Number the pages that share a heading, leaving a heading used once alone.
.uniquify_page_names <- function(nm) {
  if (is.null(nm)) return(nm)
  base <- .page_name_base(nm)
  out  <- base
  for (b in unique(base[nzchar(base) & !is.na(base)])) {
    i <- which(base == b)
    if (length(i) > 1L) out[i] <- paste0(b, "...", seq_along(i))
  }
  out
}

# `group_col` is the OUTER page axis, `page_by` the inner one.
#
# Only a value-based split ("by_value") turns a group into a page of its own,
# so only then is there a second page axis to order against.  When there is,
# a group's pages stay together and the BY values run in order inside it:
#
#     G1  G1  G2  G2      (BY values P1, P2 inside each group)
#
# The NAME is the outermost value alone -- the group when there is one, the BY
# value otherwise -- never the two joined.  A name is the heading
# `rtf_tables(auto_section = TRUE)` prints and the line a section breaks on, so
# joining them would split a group into a section per BY value.  Both values
# stay readable in `rtf_paginate_meta` (`page_group` / `page_by`).
#
# The pages are built BY partition (that is how the body is cut) and ordered
# afterwards -- pages are independent, so this is a reordering, not a rebuild.
.order_and_name_pages <- function(pages, grp, by, by_val = NULL) {
  n <- length(pages)
  if (n == 0L) return(pages)
  if (length(by_val) != n) by_val <- rep(list(NULL), n)
  has_grp <- length(grp) == n && !any(is.na(grp))
  if (has_grp) {
    ord   <- order(match(grp, unique(grp)), match(by, unique(by)), seq_len(n))
    pages <- pages[ord]; grp <- grp[ord]; by <- by[ord]; by_val <- by_val[ord]
  }
  # Several pages can share one name (a group that outgrew `max_rows`, or the
  # BY values inside a group), and they simply do: a page name is a HEADING --
  # what `rtf_tables(auto_section = TRUE)` prints -- not an identifier.
  nm <- if (has_grp) grp else by
  for (i in seq_len(n)) {
    meta <- attr(pages[[i]], "rtf_paginate_meta", exact = TRUE)
    if (!is.list(meta)) meta <- list()
    meta$page_group <- if (has_grp) grp[i] else NULL
    meta$page_by    <- by[i]
    meta$page_name  <- nm[i]
    meta$page_values <- .merge_page_values(by_val[[i]], meta$page_values)
    attr(pages[[i]], "rtf_paginate_meta") <- meta
  }
  names(pages) <- .uniquify_page_names(nm)
  pages
}

# Paginate one `page_by` partition at a time and concatenate.  `args` is
# .paginate_df()'s own argument list, captured AFTER the body-wide passes
# (`na`, `cell_format`) have run -- which is why they are switched off on the
# way down: they must see the whole body, so that one column width is shared by
# every page, not recomputed per partition.
#
# What comes back per partition is ordered by .order_and_name_pages(), which
# puts the group axis outside the BY axis when the inner split named its
# chunks (a "by_value" split does; the others do not).
.paginate_by_page <- function(args, dots) {
  x   <- args$x
  idx <- .resolve_page_by(args$page_by, x)
  args$page_by <- NULL
  if (length(idx) == 0L || nrow(x) == 0L) {
    return(do.call(.paginate_df, c(args, dots)))
  }

  # The group column defaults to the first column the BY key does NOT occupy.
  # Left at column 1 it would be the BY column itself, where every row of a
  # partition carries the same value and `group_by = "indent"` finds no
  # structure at all -- the trap the by-hand recipe had to know about.
  if (is.null(args$group_col)) {
    rest <- setdiff(seq_len(ncol(x)), idx)
    if (length(rest)) args$group_col <- rest[1L]
  }

  # Explicit blank positions, and a blank-row attribute already on the input,
  # are in WHOLE-body coordinates (#1028): slice them into each partition's
  # own.  0 (before the first row) falls in the partition that opens the body
  # and -1 (after the last) in the one that closes it.
  bparts  <- .split_blank_spec(args$blank_rows)
  is_pos  <- function(s) is.numeric(s) && !is.list(s)
  body_pos <- .body_blank_positions(Filter(is_pos, bparts$explicit), nrow(x))
  rest    <- c(bparts$separator, Filter(Negate(is_pos), bparts$explicit))
  args$blank_rows <- if (length(rest)) rest else NULL
  in_attr <- attr(x, "rtf_blank_rows", exact = TRUE)
  in_attr <- .body_blank_positions(list(if (is.numeric(in_attr)) in_attr),
                                   nrow(x))

  out <- list(); by_lab <- character(0); grp_lab <- character(0); by_val <- list()
  for (r in .page_by_runs(x, idx, args$collapse_record)) {
    part <- x[r$rows, , drop = FALSE]
    rownames(part) <- NULL
    pos <- .body_blanks_local(in_attr, r$rows)
    attr(part, "rtf_blank_rows") <- if (length(pos)) pos else NULL

    a <- args
    a$x               <- part
    a$body_blanks     <- .body_blanks_local(body_pos, r$rows)
    a$cell_format     <- NULL      # both already applied, body-wide
    a$align_count_pct <- FALSE
    a$na              <- ""
    chunks <- do.call(.paginate_df, c(a, dots))

    # the group's heading, without the "...n" tail a split gives the pages of
    # one value: the tail would order a group's pages by it, P1 and P2
    # interleaved, instead of together
    nm <- .page_name_base(names(chunks))
    for (k in seq_along(chunks)) {
      out[[length(out) + 1L]] <- chunks[[k]]
      by_val[[length(by_val) + 1L]] <- r$values
      by_lab  <- c(by_lab, r$label)
      grp_lab <- c(grp_lab,
                   if (!is.null(nm) && nzchar(nm[k] %||% "")) nm[k] else NA_character_)
    }
  }
  .order_and_name_pages(out, grp_lab, by_lab, by_val)
}

# column index -- or NULL for "auto-detect from leading whitespace".
.resolve_group_col <- function(group_col, df) {
  if (is.null(group_col)) return(NULL)
  if (is.character(group_col)) {
    idx <- match(group_col, names(df))
    if (is.na(idx)) {
      stop(sprintf("`group_col` '%s' not found in the table.", group_col),
           call. = FALSE)
    }
    return(idx)
  }
  # A position must be a whole number in range (#850): the shared resolver.
  .resolve_col_indices(list(group_col), df, "group_col")
}

# Resolve a `collapse_repeats` column spec (character names and/or integer
# indices, or NULL) to a vector of integer column indices, preserving the
# supplied order.  Hidden helper columns (".__rtf_*") are appended last, so the
# real columns keep their natural 1-based positions for integer indexing.
.resolve_collapse_cols <- function(cols, df) {
  if (is.null(cols) || length(cols) == 0L) return(integer(0))
  # A position must be a whole number in range (#850): the shared resolver.
  .resolve_col_indices(cols, df, "collapse_repeats")
}

# Blank out consecutive repeated values in the given columns of ONE page,
# keeping only the first of each run; replaced cells become NA (which the
# renderer draws as an empty cell, so no row is removed -- only the display
# text is suppressed).  Columns are processed in the supplied order: the first
# is collapsed on its own value; each later column is collapsed on the
# COMBINATION of itself with all earlier listed columns, so a change in any
# higher column resets the lower column's run (hierarchical repeat
# suppression).  Keys are built from the original (pre-blanking) values.
.collapse_repeats_chunk <- function(chunk, cols, record = NULL) {
  n <- nrow(chunk)
  if (n <= 1L || length(cols) == 0L) return(chunk)
  orig <- lapply(cols, function(j) as.character(chunk[[j]]))
  # A listing's lines of ONE record (`record`, the record id per row) are one
  # value, not several: a key column to the left that wraps ("Xanomeline" /
  # "High Dose") changes its text from line to line, and must not make the
  # carried key to its right look like a new value (#505).  Within a record a
  # column is a repeat when it equals its own previous line.
  same_rec <- if (is.null(record)) rep(FALSE, n - 1L) else
    record[-1L] == record[-n] & !is.na(record[-1L]) & !is.na(record[-n])
  # A value that wraps has no one line to carry down, so a repeat of it is
  # told by the record as a whole: all its lines in the column (and in the
  # columns before) equal the previous record's.  Then every line of the
  # record is blanked, whether the value wraps or not.
  run <- cumsum(c(TRUE, !same_rec))
  rec_txt <- function(v) {
    v[is.na(v)] <- ""
    vapply(split(v, run), function(z) {
      z <- z[seq_len(max(c(0L, which(nzchar(z)))))]
      # a value carried down the record's rows is one value, however many
      # rows the record has
      if (length(unique(z)) == 1L) z <- z[1L]
      paste(z, collapse = "\n")
    }, character(1L))
  }
  rec_key <- NULL
  for (k in seq_along(cols)) {
    key <- do.call(paste, c(orig[seq_len(k)], list(sep = "\r")))
    own <- orig[[k]]
    dup <- c(FALSE, key[-1L] == key[-n] |
                    (same_rec & own[-1L] == own[-n] & nzchar(own[-1L])))
    if (!is.null(record)) {
      txt     <- rec_txt(own)
      rec_key <- if (is.null(rec_key)) txt else paste(rec_key, txt, sep = "\r")
      m       <- length(txt)
      rdup    <- c(FALSE, rec_key[-1L] == rec_key[-m] & nzchar(txt[-1L]))
      dup     <- dup | rdup[run]
    }
    if (any(dup)) {
      colv      <- chunk[[cols[k]]]
      colv[dup] <- NA
      chunk[[cols[k]]] <- colv
    }
  }
  chunk
}

# Indent characters that mark a cell as a sub-row of the current group: a
# regular space, a tab, or a non-breaking space (U+00A0) -- gt/tfrmt bake
# row-label indentation as leading NBSPs.
.GROUP_INDENT_CHARS <- c(" ", "\t", intToUtf8(160L))

# Auto-detect the group-detection mode from one column's content:
#   * any non-empty cell that begins with indentation  -> "indent"
#   * otherwise, empty / NA cells interspersed among non-empty ones -> "filled"
#   * otherwise (all non-empty, no indentation)         -> "value"
.detect_group_mode <- function(col) {
  nonempty <- !is.na(col) & nzchar(col)
  first_ch <- substr(col, 1L, 1L)
  if (any(nonempty & first_ch %in% .GROUP_INDENT_CHARS)) return("indent")
  if (any(!nonempty) && any(nonempty)) return("filled")
  "value"
}

# A group opens only where a record does (#1051).  A record printed on several
# lines -- a listing's wrapped value, an rlistings cell holding "\n" -- can
# show a new value in the group column on a later line ("S-0" / "01"); that
# line continues the record, and so the group, rather than opening another.
# `rec` is the record id per row; the ids are renumbered from the headers.
# Only where a group is opened by a heading ("filled", "indent"): under
# group_by = "value" every change of value opens one, as documented.
.record_whole_groups <- function(info, rec) {
  n <- length(info$id)
  if (n < 2L || length(rec) != n || is.null(info$headers) ||
      identical(info$mode, "value")) {
    return(info)
  }
  same <- c(FALSE, !is.na(rec[-1L]) & !is.na(rec[-n]) & rec[-1L] == rec[-n])
  if (!any(same & info$headers)) return(info)
  h   <- info$headers & !same
  raw <- cumsum(h)
  info$id      <- ifelse(raw == 0L, NA_integer_, as.integer(raw))
  info$label   <- ifelse(raw == 0L, info$label, info$label[which(h)][pmax(raw, 1L)])
  info$headers <- h
  info
}

# Compute per-row group id + label, used by all group-aware split modes.
# Returns list(id, label, headers) all length nrow(df).
#
# `group_idx` is the column the grouping is detected on (NULL -> column 1).
# `group_by` selects the detection logic:
#   "indent" -- a row is a group *header* when its cell is non-empty and does
#               NOT start with indentation; indented / empty cells are members.
#   "value"  -- each maximal run of identical cell values is one group.
#   "filled" -- a row is a header when its cell is non-empty; only NA / "" cells
#               are members of the current group.
#   "auto"   -- pick one of the above from the column content (.detect_group_mode).
# Rows before the first header (indent / filled) have id = NA.
.compute_group_info <- function(df, group_idx, group_by = "auto") {
  n <- nrow(df)
  if (n == 0L) {
    return(list(id = integer(0), label = character(0), headers = logical(0)))
  }
  idx <- if (is.null(group_idx)) 1L else as.integer(group_idx)
  col <- as.character(df[[idx]])
  mode <- if (identical(group_by, "auto")) .detect_group_mode(col) else group_by

  if (mode == "value") {
    # count_blank_rows marker transparency: a materialised blank row joins the
    # preceding group (carry the previous group value forward) so it does not
    # break the run-length grouping.
    if (".__rtf_blank__" %in% names(df)) {
      mk <- as.logical(df[[".__rtf_blank__"]]); mk[is.na(mk)] <- FALSE
      for (i in seq_len(n)) if (mk[i]) col[i] <- if (i > 1L) col[i - 1L] else col[i]
    }
    rl  <- rle(col)
    id  <- as.integer(rep(seq_along(rl$lengths), rl$lengths))
    labels <- rep(rl$values, rl$lengths)
    headers <- c(TRUE, id[-1L] != id[-n])
    return(list(id = id, label = labels, headers = headers,
                mode = "value"))
  }

  # "indent" / "filled": header-based grouping.  A materialised blank row has an
  # empty cell, so it is naturally treated as a member of the current group.
  # Belt and braces: flag it explicitly too, so a marker can never open a group
  # even if some future format leaves a non-empty cell behind (#330).
  first_ch <- substr(col, 1L, 1L)
  nonempty <- !is.na(col) & nzchar(col)
  if (".__rtf_blank__" %in% names(df)) {
    mk <- as.logical(df[[".__rtf_blank__"]]); mk[is.na(mk)] <- FALSE
    nonempty <- nonempty & !mk
  }
  is_header <- if (mode == "filled") {
    nonempty
  } else {
    nonempty & !(first_ch %in% .GROUP_INDENT_CHARS)
  }
  raw_id <- cumsum(is_header)
  id <- ifelse(raw_id == 0L, NA_integer_, as.integer(raw_id))
  labels <- character(n)
  current <- ""
  for (i in seq_len(n)) {
    if (isTRUE(is_header[i])) current <- col[i]
    labels[i] <- current
  }
  list(id = id, label = labels, headers = is_header, mode = mode,
       inner = if (mode == "indent") .row_levels(col, nonempty, is_header))
}

# The level of each row of an indented label column, for the headings inside a
# group (a preferred term between its SOC and its grades, #1260).  Every level
# is one step of blanks, as stub_cols() and plan_nest() write them; the step is
# the usual indent of a group's first row.  Blanks a label has of its own, fewer
# than a step, make no level.  NA for a row without a label: a blank row is no
# heading and stands under none.  `text` is what a continuation row repeats,
# `cont` marks those rows.
.row_levels <- function(col, nonempty, is_header) {
  rest <- sub(paste0("^[", paste(.GROUP_INDENT_CHARS, collapse = ""), "]+"), "", col)
  nonempty <- nonempty & nzchar(rest)
  ind  <- ifelse(nonempty, nchar(col) - nchar(rest), NA_integer_)
  at   <- which(nonempty)
  first <- at[-1L][is_header[at[-length(at)]] & !is_header[at[-1L]]]
  if (!length(first)) return(NULL)
  step <- sort(ind[first])[(length(first) + 1L) %/% 2L]
  data.frame(level = ind %/% step, text = col, cont = FALSE, stringsAsFactors = FALSE)
}

# The headings inside its group that row `k` stands under, outermost first: the
# nearest row above of a lower level, then that row's, up to the group's own
# heading, which is not among them.  None in a table of one or two levels, nor
# in a listing.
.inner_headings <- function(info, k) {
  lv <- info$inner$level
  if (is.null(lv) || isTRUE(info$no_cont) || !is.null(info$record) || is.na(lv[k])) {
    return(integer(0))
  }
  out <- integer(0)
  cur <- lv[k]
  i <- k - 1L
  # (a continuation row is not the group's start: a page without room for all
  # headings has the outer one alone, and the rows before it still say them)
  while (cur > 1L && i >= 1L && identical(info$id[i], info$id[k]) &&
         (!isTRUE(info$headers[i]) || info$inner$cont[i])) {
    if (!isTRUE(info$headers[i]) && !is.na(lv[i]) && lv[i] < cur) {
      cur <- lv[i]
      if (cur > 0L) out <- c(i, out)
    }
    i <- i - 1L
  }
  out
}

# The rows of `inner` a page's continuation headings add: the group's own, then
# those of the headings `at`.
.cont_levels <- function(inner, label, at) {
  rbind(data.frame(level = 0L, text = label, cont = TRUE, stringsAsFactors = FALSE),
        transform(inner[at, ], cont = rep(TRUE, length(at))))
}


#' Prepend a continuation label row to a paginated chunk
#'
#' A small helper for writing custom `split=` functions for [as_rtftables()].
#' When a group is split across pages, clinical tables repeat the group label
#' at the top of the continuation page with a `" (Cont.)"` suffix.
#' `add_cont_label()` builds that row: it prepends a blank row to `chunk` and
#' places `paste0(label, cont_label)` in column `col`, leaving every other cell
#' empty (`""` for character columns, `NA` otherwise).  A **factor** `col` is
#' coerced to character first, so it can hold the suffixed label.
#'
#' @param data A data.frame -- a single continuation page produced by your
#'   split function.
#' @param label Character scalar: the group label to repeat (without the
#'   continuation suffix).
#' @param cont_label Character scalar appended to `label`. Default
#'   `" (Cont.)"`, matching the built-in group strategies.
#' @param col Integer or character column where the label is placed. Default
#'   `1` (the row-label column).
#'
#' @return `data` with one extra row prepended.
#'
#' @seealso [as_rtftables()] for the `split=` custom-function contract.
#'
#' @examples
#' df <- data.frame(group = c("B", "B"), value = c("3", "4"))
#' add_cont_label(df, label = "Group B")
#'
#' @export
add_cont_label <- function(data, label, cont_label = " (Cont.)", col = 1L) {
  chunk <- data
  if (!is.data.frame(chunk)) {
    stop("`data` must be a data.frame.", call. = FALSE)
  }
  if (!is.character(label) || length(label) != 1L) {
    stop("`label` must be a single string.", call. = FALSE)
  }
  if (is.character(col)) {
    j <- match(col, names(chunk))
    if (is.na(j)) stop("`col` '", col, "' not found in `data`.", call. = FALSE)
  } else {
    j <- as.integer(col)
    if (is.na(j) || j < 1L || j > ncol(chunk)) {
      stop("`col` index ", col, " out of range (1..", ncol(chunk), ").",
           call. = FALSE)
    }
  }
  # The label column has to be able to hold `paste0(label, cont_label)`, which
  # a factor cannot (#352).  Coerce the WHOLE column, not just the new cell, so
  # the rbind() below does not mix a character row into a factor column.
  if (!is.character(chunk[[j]]) && !is.list(chunk[[j]])) {
    chunk[[j]] <- as.character(chunk[[j]])
  }
  cont_row <- chunk[1L, , drop = FALSE]
  for (k in seq_len(ncol(cont_row))) {
    cont_row[1L, k] <- if (is.character(chunk[[k]])) "" else NA
  }
  cont_row[1L, j] <- paste0(label, cont_label)
  out <- rbind(cont_row, chunk)
  rownames(out) <- NULL
  out
}


# -- Pagination strategy factories -------------------------------------------

# -- count_blank_rows: materialise / collapse blank markers -------------------

# Insert empty "marker" rows into `df` at the given blank positions so the
# split strategies count them toward max_rows.  `positions` are in the same
# convention as set_blank_rows() (k = after data row k, 0 = before row 1); the
# page-edge furniture is blank_row_first/end's, added in the collapse step, so
# only the body's own 0..nrow positions are materialised here.  A hidden
# logical column `.__rtf_blank__` flags the inserted rows.
# The flag column is an integer code rather than a bare logical so a marker
# remembers where it came from: 1 = a separator (subject to the page-edge rule),
# 2 = an explicit position the caller named.  `as.logical()` still reads both as
# TRUE, so every existing "is this a marker" test keeps working.
.MARK_DATA <- 0L; .MARK_SEP <- 1L; .MARK_EXPLICIT <- 2L

# -- printed-row accounting for the page edges (#362) -------------------------
#
#  `count_blank_rows = TRUE` means `max_rows` is the number of rows the page
#  actually PRINTS, so the `blank_row_first` / `blank_row_end` furniture has to
#  be counted -- it was not, and a page could print `max_rows + 2` rows.
#
#  It cannot be a flat reserve of two, because `blank_row_normalize = "detect"`
#  merges a page-edge blank into an adjacent blank row: the edge costs a row
#  only when the row it sits against is not blank itself.  A listing ends every
#  record's block with a blank row, so a flat reserve would throw away a row on
#  every page.  Hence: ask each candidate page what it would print.
#
#  A row counts as blank either because it is a materialised marker (the
#  `.__rtf_blank__` flag) or because every one of its cells is empty -- an
#  all-`NA` / `""` row in the source data is a blank row, which is the same
#  rule `blank_row_normalize` applies.

#  `ignore` names the columns that will not be printed -- the `drop_cols`
#  carriers (a listing's hidden record column, a sort key) and the internal
#  helper columns.  A row whose only content is in a column nobody sees is a
#  blank row on the page, which is what the edge accounting has to reason
#  about.
.row_is_blank <- function(df, i, ignore = character(0)) {
  if (is.null(df) || nrow(df) == 0L || is.na(i) || i < 1L || i > nrow(df)) {
    return(FALSE)
  }
  mk <- df[[".__rtf_blank__"]]
  if (!is.null(mk) && !is.na(mk[[i]]) && !identical(as.integer(mk[[i]]),
                                                    .MARK_DATA)) {
    return(TRUE)
  }
  cols <- setdiff(names(df),
                  c(".__rtf_blank__", ".__rtf_sidx__", .BODY_ROW, ignore))
  if (length(cols) == 0L) return(TRUE)
  vals <- vapply(cols, function(k) {
    v <- df[[k]][[i]]
    if (is.null(v) || length(v) == 0L) return("")
    v <- as.character(v)
    if (is.na(v)) "" else v
  }, character(1L))
  all(!nzchar(trimws(vals)))
}

# A row that separates a group from the next rather than being one of its
# rows: a counted separator (count_blank_rows = TRUE), or a data row that
# prints blank -- a listing record's blank row.  A `blank_repeat` cell
# (a collapse_repeats column) that repeats the row above is suppressed on the
# page, so it reads as empty: a listing carries its key value into the
# record's blank row (#742).  An explicit blank position counts here too: it
# is the whole body's, after the row it follows, so it is not carried to the
# next page either (#1028).
# A group whose only rows past a cut are separators is not continued, and
# those separators, which would open the next page, are dropped (#824, #859).
.is_separator_row <- function(df, i, ignore = character(0),
                              blank_repeat = character(0)) {
  if (i < 1L || i > nrow(df)) return(FALSE)
  mk <- df[[".__rtf_blank__"]]
  if (!is.null(mk) && !is.na(mk[[i]])) {
    code <- as.integer(mk[[i]])
    if (code != .MARK_DATA) return(TRUE)
  }
  if (length(blank_repeat) && i > 1L) {
    same <- vapply(blank_repeat, function(k) {
      identical(as.character(df[[k]][[i]]), as.character(df[[k]][[i - 1L]]))
    }, logical(1L))
    ignore <- c(ignore, blank_repeat[same])
  }
  .row_is_blank(df, i, ignore)
}

# Rows the page-edge furniture adds to a chunk: 1 for an edge that is switched
# on and does not fall against a blank row, 0 otherwise.
.edge_cost <- function(df, edge_first = FALSE, edge_end = FALSE,
                       ignore = character(0)) {
  if (is.null(df) || nrow(df) == 0L) return(0L)
  n <- nrow(df)
  (if (isTRUE(edge_first) && !.row_is_blank(df, 1L, ignore)) 1L else 0L) +
    (if (isTRUE(edge_end) && !.row_is_blank(df, n, ignore)) 1L else 0L)
}

.materialize_blank_markers <- function(df, positions, separator = TRUE) {
  n <- nrow(df)
  ord <- order(as.integer(positions))
  positions <- as.integer(positions)[ord]
  separator <- rep_len(as.logical(separator), length(positions))[ord]
  ok <- !duplicated(positions) & positions >= 0L & positions <= n
  positions <- positions[ok]; separator <- separator[ok]
  flag_col <- ".__rtf_blank__"
  df[[flag_col]] <- .MARK_DATA
  if (length(positions) == 0L) return(df)

  # Build one empty row template (matching df's column types).
  blank_row <- df[1L, , drop = FALSE]
  for (j in seq_along(blank_row)) {
    blank_row[1L, j] <- if (is.character(df[[j]])) "" else NA
  }

  pieces <- list()
  prev <- 0L
  for (k in seq_along(positions)) {
    p <- positions[[k]]
    if (p > prev) pieces[[length(pieces) + 1L]] <- df[(prev + 1L):p, , drop = FALSE]
    mk <- blank_row
    mk[[flag_col]] <- if (isTRUE(separator[[k]])) .MARK_SEP else .MARK_EXPLICIT
    pieces[[length(pieces) + 1L]] <- mk
    prev <- p
  }
  if (prev < n) pieces[[length(pieces) + 1L]] <- df[(prev + 1L):n, , drop = FALSE]
  out <- do.call(rbind, pieces)
  rownames(out) <- NULL
  out
}

# Reverse of the above, applied per page: turn the marker rows back into a
# `rtf_blank_rows` attribute (relative to the page's DATA rows), drop the marker
# rows and the flag column, and suppress a blank at the very top of the page.
# Returns the cleaned chunk; `extra` are additional positions (blank_row_first /
# _end) to union in afterwards.
.collapse_blank_markers <- function(chunk, blank_row_first = FALSE,
                                    blank_row_end = FALSE,
                                    top_explicit = TRUE) {
  flag_col <- ".__rtf_blank__"
  if (!flag_col %in% names(chunk)) return(chunk)
  code <- suppressWarnings(as.integer(chunk[[flag_col]]))
  code[is.na(code)] <- .MARK_DATA
  mk <- code != .MARK_DATA

  # Position of each marker = number of DATA rows at or above it (0 = top).
  data_above <- cumsum(!mk)
  pos     <- data_above[mk]
  is_sep  <- code[mk] == .MARK_SEP

  data <- chunk[!mk, , drop = FALSE]
  data[[flag_col]] <- NULL
  rownames(data) <- NULL

  # A separator may only sit BETWEEN rows: at a page edge it separates nothing,
  # and the edges belong to blank_row_first / blank_row_end (#332).  An
  # explicitly named position is honoured wherever it lands.
  n <- nrow(data)
  # The whole body's positions (#1028): one at the top of a later page is a
  # blank after the previous page's last row, and is not carried over.
  exp <- pos[!is_sep]
  if (!isTRUE(top_explicit)) exp <- exp[exp > 0L]
  pos <- c(.trim_page_edges(pos[is_sep], n), exp)

  if (isTRUE(blank_row_first)) pos <- c(0L, pos)
  if (isTRUE(blank_row_end))   pos <- c(pos, n)
  pos <- sort(unique(as.integer(pos)))
  pos <- pos[pos >= 0L & pos <= nrow(data)]
  attr(data, "rtf_blank_rows") <- if (length(pos)) pos else NULL
  data
}


# -- Internal: split helpers -------------------------------------------------

.split_by_rows <- function(df, split_rows) {
  n <- nrow(df)
  if (n == 0L) return(list(df))
  positions <- sort(unique(as.integer(split_rows)))
  positions <- positions[positions >= 2L & positions <= n]
  if (length(positions) == 0L) return(list(df))
  starts <- c(1L, positions)
  ends   <- c(positions - 1L, n)
  lapply(seq_along(starts),
         function(i) df[starts[i]:ends[i], , drop = FALSE])
}

# Force-split at every `max_rows` rows; when the cut falls inside a group,
# insert a Cont. row at the top of the next chunk that repeats the group
# label without any of the summary-value cells.
#
# `min_group_rows` (default 2) is widow/orphan control: if a page would end on
# a group that *starts* on that page while showing fewer than `min_group_rows`
# of the group's child rows, the whole group is pushed to the next page (the
# cut is moved to just before its header) -- this prevents a lone group header
# stranded at the foot of a page with none (or too few) of its members.  Set
# `min_group_rows = 0` to disable (the original behaviour).
.split_group_force <- function(df, info, max_rows, cont_label, group_idx,
                               min_group_rows = 2L,
                               edge_first = FALSE, edge_end = FALSE,
                               blank_ignore = character(0),
                               blank_repeat = character(0)) {
  if (nrow(df) == 0L) return(list(df))
  cont_col <- if (is.null(group_idx)) 1L else group_idx
  # A counted separator (count_blank_rows = TRUE) is read as a row of the group
  # before it, but it is not one of the group's rows: a group whose only rows
  # past a cut are its separators is not continued -- no continuation row, and
  # the separators, which would open the next page, are dropped (a separator
  # never prints on a page edge, FR-IX324) (#824).  A blank row that ends a
  # group, such as a listing record's, is such a separator too (#859).
  is_sep <- function(i) {
    v <- df[[".__rtf_blank__"]]
    !is.null(v) && isTRUE(as.integer(v[[i]]) == .MARK_SEP)
  }
  is_gap <- function(i) .is_separator_row(df, i, blank_ignore, blank_repeat)
  continues <- function(e) {
    k <- e + 1L
    while (k <= nrow(df) && !is.na(info$id[k]) && !is.na(info$id[e]) &&
           info$id[k] == info$id[e]) {
      if (!is_gap(k)) return(TRUE)
      k <- k + 1L
    }
    FALSE
  }
  # the row that goes on after a cut at `e`: the first that is no separator
  next_row <- function(e) {
    k <- e + 1L
    while (k < nrow(df) && is_gap(k)) k <- k + 1L
    k
  }
  result <- list()
  pos <- 1L
  while (pos <= nrow(df)) {
    # the last of the continuation rows this page opens with
    top <- pos
    while (isTRUE(info$inner$cont[top + 1L])) top <- top + 1L
    # The page edges print rows too when they are counted (#362): give this
    # page the budget that is left after them.  The leading edge is settled by
    # `pos`; the trailing one depends on where the cut lands, so take it off
    # and give it back when the cut turns out to fall on a blank row anyway.
    budget <- max_rows -
      (if (isTRUE(edge_first) &&
           !.row_is_blank(df, pos, blank_ignore)) 1L else 0L) -
      (if (isTRUE(edge_end)) 1L else 0L)
    if (budget < 1L) budget <- 1L
    end <- min(pos + budget - 1L, nrow(df))
    if (isTRUE(edge_end) && end < nrow(df) &&
        .row_is_blank(df, end + 1L, blank_ignore)) {
      end <- min(end + 1L, nrow(df))   # the trailing edge merges with it
    }

    # Widow/orphan control, only when the boundary group is actually being
    # split (it continues past `end`):
    #   * ORPHAN -- the group starts on this page and shows fewer than
    #     `min_group_rows` of its children -> move the whole group down.
    #   * WIDOW  -- the cut would leave fewer than `min_group_rows` rows of the
    #     group for the continuation page -> pull the cut back so the tail is
    #     at least `min_group_rows` (without leaving < `min_group_rows` here).
    if (min_group_rows > 0L && end < nrow(df)) {
      end_gid  <- info$id[end]
      next_gid <- info$id[end + 1L]
      cut_here <- !is.na(end_gid) && !is.na(next_gid) && end_gid == next_gid &&
                  continues(end)
      if (cut_here) {
        hpos <- end
        while (hpos > pos && !isTRUE(info$headers[hpos])) hpos <- hpos - 1L
        starts_here <- hpos > pos && isTRUE(info$headers[hpos]) &&
                       !is.na(info$id[hpos]) && info$id[hpos] == end_gid
        child_rows  <- end - hpos          # rows after the header on this page
        if (starts_here && child_rows < min_group_rows) {
          end <- hpos - 1L                 # ORPHAN: push the group to next page
        } else {
          # WIDOW: count the same-group rows that would spill past `end`.
          tail_n <- 0L; n_sep <- 0L; k <- end + 1L
          while (k <= nrow(df) && !is.na(info$id[k]) &&
                 info$id[k] == end_gid) {
            if (is_sep(k)) n_sep <- n_sep + 1L else tail_n <- tail_n + 1L
            k <- k + 1L
          }
          # The tail's counted separators count too when they print on the
          # next page, i.e. when the next group can join the tail there
          # (heading plus `min_group_rows` children, or all of it if smaller).
          # Otherwise they fall on that page's edge and are dropped (#824).
          # Leaving a printed one out pulls the cut back a row too far and
          # under-fills this page.
          if (n_sep > 0L && tail_n > 0L && k <= nrow(df)) {
            nxt <- k; ng <- 0L
            while (nxt <= nrow(df) && identical(info$id[nxt], info$id[k])) {
              if (!is_sep(nxt)) ng <- ng + 1L
              nxt <- nxt + 1L
            }
            nb <- max_rows - (if (isTRUE(edge_first)) 1L else 0L) -
              (if (isTRUE(edge_end)) 1L else 0L)
            if (1L + tail_n + n_sep + min(ng, 1L + min_group_rows) <= nb) {
              tail_n <- tail_n + n_sep
            }
          }
          if (tail_n > 0L && tail_n < min_group_rows) {
            new_end <- end - (min_group_rows - tail_n)
            # First row of this group on the current page (a (Cont.) header
            # shares the group id, so this stops at `pos` for a continuation).
            gstart <- end
            while (gstart > pos && !is.na(info$id[gstart - 1L]) &&
                   info$id[gstart - 1L] == end_gid) gstart <- gstart - 1L
            if (new_end > top && (new_end - gstart + 1L) >= min_group_rows) {
              end <- new_end
            }
          }
        }
        # ORPHAN, inside the group: a heading that goes on with fewer than
        # `min_group_rows` of its rows here moves down too, and then the one it
        # stands under (#1260).  Not when nothing but headings would be left.
        if (continues(end)) {
          inner <- .inner_headings(info, next_row(end))
          cut <- end
          for (h in rev(inner[inner <= end])) if (cut - h < min_group_rows) cut <- h - 1L
          if (cut < end) {
            whole <- hpos > pos && isTRUE(info$headers[hpos]) && cut - hpos < min_group_rows
            if (whole) cut <- hpos - 1L
            if (whole || cut > top) end <- cut
          }
        }
      }
    }

    # A listing record is not cut across pages unless it is longer than one:
    # the cut moves back to where the record starts.  (The continuation row
    # has no record, so a page is never left with only that.)
    if (!is.null(info$record) && end < nrow(df)) {
      rec <- df[[info$record]]
      if (!is.na(rec[end]) && !is.na(rec[end + 1L]) && rec[end] == rec[end + 1L]) {
        st <- end
        while (st > pos && !is.na(rec[st - 1L]) && rec[st - 1L] == rec[end]) {
          st <- st - 1L
        }
        if (st > pos && any(!is.na(rec[pos:(st - 1L)]))) end <- st - 1L
      }
    }

    result[[length(result) + 1L]] <- df[pos:end, , drop = FALSE]

    # The blank rows that end the cut group, when nothing else of it is left,
    # would open the next page: drop them (#859).
    if (end < nrow(df) && !continues(end)) {
      while (end < nrow(df) && !is.na(info$id[end + 1L]) &&
             identical(info$id[end + 1L], info$id[end]) && is_gap(end + 1L)) {
        df <- df[-(end + 1L), , drop = FALSE]
        info$id      <- info$id[-(end + 1L)]
        info$label   <- info$label[-(end + 1L)]
        info$headers <- info$headers[-(end + 1L)]
        info$inner   <- info$inner[-(end + 1L), , drop = FALSE]
      }
    }

    # Mid-group cut?  Inject a Cont. header row before end+1 -- when the next
    # page has room for it and a row (with a budget of one row it would hold
    # only that header, injected again before the same row, forever).
    if (end < nrow(df) && budget >= 2L && !isTRUE(info$no_cont)) {
      end_gid  <- info$id[end]
      next_gid <- info$id[end + 1L]
      if (!is.na(end_gid) && !is.na(next_gid) && end_gid == next_gid &&
          continues(end)) {
        label <- info$label[end]
        # the headings inside the group that go on as well, when the page has
        # room for them all and a row (#1260)
        inner <- .inner_headings(info, next_row(end))
        inner <- inner[inner <= end]
        if (max_rows - isTRUE(edge_first) - isTRUE(edge_end) < length(inner) + 2L) {
          inner <- integer(0)
        }
        n_cont <- 1L + length(inner)
        cont_row <- df[rep(end + 1L, n_cont), , drop = FALSE]
        # Zero-out every cell, then place the (Cont.) label in cont_col.
        for (j in seq_len(ncol(cont_row))) {
          cont_row[seq_len(n_cont), j] <- if (is.character(df[[j]])) "" else NA
        }
        cont_row[seq_len(n_cont), cont_col] <-
          paste0(c(label, info$inner$text[inner]), cont_label)
        df <- rbind(df[1:end, , drop = FALSE], cont_row,
                     df[(end + 1L):nrow(df), , drop = FALSE])
        info$id      <- append(info$id,      rep(end_gid, n_cont), after = end)
        info$label   <- append(info$label,   rep(label, n_cont),   after = end)
        info$headers <- append(info$headers, c(TRUE, rep(FALSE, length(inner))), after = end)
        if (!is.null(info$inner)) {
          at <- seq_len(nrow(info$inner))
          info$inner <- rbind(info$inner[at <= end, ],
                              .cont_levels(info$inner, label, inner),
                              info$inner[at > end, ])
        }
      }
    }
    pos <- end + 1L
    while (pos <= nrow(df) && is_sep(pos)) pos <- pos + 1L
  }
  result
}

# One chunk per detected group, NEVER packed.  Each chunk is named by
# the group's label (col-1 indent text when group_col = NULL, else the
# value of df[[group_col]]).  When a group exceeds `max_rows` (and
# max_rows is set) it is force-split with .split_group_force() and every
# resulting sub-chunk keeps the SAME label -- the pages of one group share
# their heading rather than being numbered apart.
.split_by_value <- function(df, info, max_rows, cont_label, group_idx,
                            min_group_rows = 2L) {
  if (nrow(df) == 0L) return(list(df))
  gid <- ifelse(is.na(info$id), 0L, info$id)
  # A VALUE-based group is a key, so its page gathers every row that has
  # it, scattered or not, and those rows keep the order they were in.  An
  # indent/filled group is a POSITION in the body -- there is no key to
  # gather by -- so it stays a run.  Gathering is also what the
  # by_value + stub_vars path in as_rtftables() has always done.
  if (identical(info$mode, "value")) {
    lab <- as.character(info$label)
    lab[is.na(lab)] <- ""
    gid <- match(lab, unique(lab))
  }
  unique_gids <- unique(gid)

  result <- list()
  for (g in unique_gids) {
    rows  <- which(gid == g)
    g_n   <- length(rows)
    chunk <- df[rows, , drop = FALSE]
    label <- info$label[rows][1L]
    if (!nzchar(label)) label <- paste0("group_", g)

    if (!is.null(max_rows) && g_n > max_rows) {
      # A value's rows gathered from several runs are ONE group: its first
      # row is its only header.  The later runs' headers would read as a new
      # group starting mid-page, which the widow control moved down again
      # and again, a continuation row each time, forever.
      hd <- info$headers[rows]
      if (identical(info$mode, "value")) hd <- seq_len(g_n) == 1L
      sub_info <- list(id      = gid[rows],
                       label   = info$label[rows],
                       headers = hd,
                       mode    = info$mode,
                       no_cont = info$no_cont,
                       inner   = info$inner[rows, , drop = FALSE])
      sub <- .split_group_force(chunk, sub_info, max_rows,
                                 cont_label, group_idx, min_group_rows)
      names(sub) <- rep(label, length(sub))
      result <- c(result, sub)
    } else {
      one <- list(chunk)
      names(one) <- label
      result <- c(result, one)
    }
  }
  result
}

# Pack whole groups onto each chunk; spill on overflow.  If a single
# group exceeds max_rows it is force-split via .split_group_force().
.split_group_safe <- function(df, info, max_rows, cont_label, group_idx,
                              min_group_rows = 2L,
                              edge_first = FALSE, edge_end = FALSE,
                              blank_ignore = character(0),
                              blank_repeat = character(0)) {
  if (nrow(df) == 0L) return(list(df))

  # What this page would PRINT if it ended with `tail`: the rows themselves,
  # plus whatever the page edges add against the page's first row and `tail`'s
  # last one (#362).  With both edges off this is just the row count, which is
  # what it was before.
  printed <- function(head_df, tail_df) {
    n <- (if (is.null(head_df)) 0L else nrow(head_df)) + nrow(tail_df)
    first_src <- if (is.null(head_df) || nrow(head_df) == 0L) tail_df else head_df
    n +
      (if (isTRUE(edge_first) &&
           !.row_is_blank(first_src, 1L, blank_ignore)) 1L else 0L) +
      (if (isTRUE(edge_end) &&
           !.row_is_blank(tail_df, nrow(tail_df), blank_ignore)) 1L else 0L)
  }

  # NA group ids (rows before any header) become id = 0L so they form a
  # synthetic "preamble" group.
  gid <- ifelse(is.na(info$id), 0L, info$id)
  unique_gids <- unique(gid)

  # The page buffer is a data.frame (not row indices) so the tail of a
  # force-split group -- which contains a synthetic "(Cont.)" row not present
  # in `df` -- can stay in the buffer and have following whole groups packed
  # onto it, instead of being stranded on a near-empty page of its own.
  result <- list()
  buf     <- NULL
  flush <- function() {
    if (!is.null(buf)) { result[[length(result) + 1L]] <<- buf; buf <<- NULL }
  }

  # A counted separator (count_blank_rows = TRUE) is read as a row of the
  # group before it.  It is not part of that group's size: it costs a row only
  # where the next group joins this one's page, and it is dropped where the
  # next group opens a page, since a separator never prints on a page edge
  # (FR-IX324).  So a group's trailing separators are held back (`pend`) and
  # put between it and the next group only when the two share a page (#824).
  mk  <- df[[".__rtf_blank__"]]
  sep <- if (is.null(mk)) rep(FALSE, nrow(df)) else {
    v <- suppressWarnings(as.integer(mk)); !is.na(v) & v == .MARK_SEP
  }
  pend <- NULL

  for (g in unique_gids) {
    rows <- which(gid == g)
    k    <- length(rows)
    while (k >= 1L && sep[rows[k]]) k <- k - 1L
    trail <- if (k < length(rows)) df[rows[(k + 1L):length(rows)], , drop = FALSE]
    rows  <- rows[seq_len(k)]
    if (k == 0L) {                       # nothing but separators
      pend <- if (is.null(pend)) trail else rbind(pend, trail)
      next
    }
    gdf  <- df[rows, , drop = FALSE]
    held <- if (is.null(buf) || is.null(pend)) buf else rbind(buf, pend)

    if (printed(NULL, gdf) > max_rows) {
      flush()
      sub_info <- list(id      = info$id[rows],
                       label   = info$label[rows],
                       headers = info$headers[rows],
                       no_cont = info$no_cont,
                       record  = info$record,
                       inner   = info$inner[rows, , drop = FALSE])
      sub <- .split_group_force(gdf, sub_info, max_rows, cont_label,
                                group_idx, min_group_rows,
                                edge_first = edge_first, edge_end = edge_end,
                                blank_ignore = blank_ignore,
                                blank_repeat = blank_repeat)
      # All but the last sub-chunk are full pages; keep the last (the tail)
      # in the buffer so the next group(s) can pack onto it.
      if (length(sub) > 1L) result <- c(result, sub[-length(sub)])
      buf <- sub[[length(sub)]]
    } else if (!is.null(held) && printed(held, gdf) > max_rows) {
      flush()
      buf <- gdf
    } else {
      buf <- if (is.null(held)) gdf else rbind(held, gdf)
    }
    pend <- trail
  }
  flush()
  result
}


# -- Internal: blank-row spec resolution per page ---------------------------

# Resolve the user's blank_rows spec into an integer vector of positions
# valid for ONE page (a chunk).  Accepts:
#   NULL                        -> integer(0)
#   integer / numeric           -> positions (passed through, clipped to chunk)
#   "between_groups"            -> fill between detected group transitions,
#                                  using `group_by` (auto / indent / value /
#                                  filled)
#   blank_rows_by_change() /
#   blank_rows_by_rule() object -> delegated to the shared spec resolver, so
#                                  the same specs work per page here
#   list                        -> union of any of the above
# Is this one `blank_rows` item a SEPARATOR (a rule that infers where a break
# belongs) rather than a position the caller named outright?
.is_separator_blank <- function(s) {
  (is.character(s) && length(s) == 1L && identical(s, "between_groups")) ||
    inherits(s, "rtf_blank_rows_by_change") ||
    inherits(s, "rtf_blank_rows_by_rule")
}

# Partition a `blank_rows` spec into its separator items and its explicit ones,
# so the two can be resolved apart and only the separators get the page-edge
# rule.  Either half may be NULL.
.split_blank_spec <- function(spec) {
  if (is.null(spec) || length(spec) == 0L) {
    return(list(separator = NULL, explicit = NULL))
  }
  # A classed spec object is itself a list, so only a PLAIN list is a
  # collection of items -- the same test .resolve_pagewise_blanks() uses.
  is_collection <- is.list(spec) &&
    !inherits(spec, "rtf_blank_rows_by_change") &&
    !inherits(spec, "rtf_blank_rows_by_rule")
  items <- if (is_collection) spec else list(spec)
  sep <- Filter(.is_separator_blank, items)
  exp <- Filter(function(s) !.is_separator_blank(s), items)
  list(separator = if (length(sep)) sep else NULL,
       explicit  = if (length(exp)) exp else NULL)
}

# A separator blank belongs BETWEEN rows.  Position 0 (before the first row)
# and `n` (after the last row) are the page's edges, and those are decided by
# `blank_row_first` / `blank_row_end` alone -- a group boundary that happens to
# coincide with a page boundary must not put one there, because on that page it
# separates nothing (#332).
#
# Explicit integer positions are NOT separators and never come through here:
# `blank_rows = 3` is a direct request for "after row 3 of the body" and is
# honoured on the page that row lands on, at its foot if it ends the page.
.trim_page_edges <- function(pos, n) {
  pos <- pos[!is.na(pos)]
  pos[pos > 0L & pos < n]
}

# The hidden column that carries each row's place in the body through the
# split, so a page can find the whole body's blank positions on it (#1028).
.BODY_ROW <- ".__rtf_brow__"

# The explicit positions of `items` (numeric vectors) on a body of `n` rows:
# -1 read as after the last row, NA and anything outside 0..n dropped
# (as_rtftables() has already stopped on those, #853), sorted and unique.
.body_blank_positions <- function(items, n) {
  p <- as.integer(unlist(items, use.names = FALSE))
  p <- p[!is.na(p)]
  p[p == -1L] <- as.integer(n)
  sort(unique(p[p >= 0L & p <= n]))
}

# The whole body's positions `pos` on a page (or partition) whose rows are the
# body rows `rows` (NA for a row the split added, a continuation row): a blank
# after body row k goes after that row where it lands, 0 before body row 1.
.body_blanks_local <- function(pos, rows) {
  if (!length(pos) || !length(rows)) return(integer(0))
  at <- ifelse(pos == 0L, match(1L, rows) - 1L, match(pos, rows))
  sort(unique(as.integer(at[!is.na(at)])))
}

.resolve_pagewise_blanks <- function(spec, chunk, group_idx,
                                     group_by = "auto") {
  if (is.null(spec) || length(spec) == 0L) return(integer(0))

  one <- function(s) {
    if (is.numeric(s) && !is.list(s)) {
      # -1 is after the page's last row; it used to be dropped as negative
      s <- as.integer(s)
      s[!is.na(s) & s == -1L] <- nrow(chunk)
      return(s)
    }
    if (is.character(s) && length(s) == 1L && s == "between_groups") {
      info <- .compute_group_info(chunk, group_idx, group_by = group_by)
      if (length(info$id) <= 1L) return(integer(0))
      # Find rows where id changes from previous row.  Skip the first row
      # (that is the start of the chunk, not a transition).
      changes <- which(c(FALSE, info$id[-1L] != info$id[-length(info$id)]))
      # blank position = row index BEFORE the change row, so a blank is
      # inserted after that row.
      return(as.integer(changes - 1L))
    }
    if (inherits(s, "rtf_blank_rows_by_change") ||
        inherits(s, "rtf_blank_rows_by_rule")) {
      # A separator, so the page-edge rule applies: it may only sit BETWEEN
      # rows.  `"between_groups"` above gets this by construction (a change
      # can never be at row 1, so `changes - 1L` is never 0 or nrow); here it
      # has to be said (#332).
      return(.trim_page_edges(.resolve_blank_rows(s, chunk), nrow(chunk)))
    }
    stop("Unrecognised `blank_rows` entry: ", paste(s, collapse = " "),
         call. = FALSE)
  }

  # A classed spec object (by_change / by_rule) is itself a list, so treat only
  # a *plain* list as a collection of items to union.
  is_collection <- is.list(spec) &&
    !inherits(spec, "rtf_blank_rows_by_change") &&
    !inherits(spec, "rtf_blank_rows_by_rule")
  positions <- if (is_collection) unlist(lapply(spec, one)) else one(spec)
  positions <- positions[!is.na(positions)]
  positions <- positions[positions >= 0L & positions <= nrow(chunk)]
  sort(unique(as.integer(positions)))
}
