# ============================================================================
#  Tables from a cards / cardx ARD: the plan (deferred form)
# ----------------------------------------------------------------------------
#  Moved here from tflspec (plan E of the design discussion, #491).  See
#  R/ard_tables.R for the immediate form the plan resolves to.
# ============================================================================

# ============================================================================
#  A deferred, last-wins plan for the ARD half (#474)
# ============================================================================
#
#  The plan: the ARD conversion written as declarations that are resolved
#  once at the end.  Moved from rtfreporter (#474) with R/ard.R; the two
#  share internals and are one unit.
#
#
#  ---------------------------------------------------------------------------
#  What it is
#  ---------------------------------------------------------------------------
#
#  `normalize_ard()` and `widen_ard()` do the work the moment they are
#  called.  This is the same conversion written as DECLARATIONS that are
#  resolved once at the end:
#
#      ard |>
#        normalize_ard() |>                              # run, not declared
#        table_plan(cols = "TRT01P", rows = c(group = "variable")) |>
#        plan_cells(continuous = c("n"         = "{N:d}",
#                                  "Mean (SD)" = "{mean} ({sd})"),
#                   categorical = "{n} ({p:%})") |>
#        plan_digits(2) |>                # everything to 2 dp ...
#        plan_digits(AGE = 0) |>          # ... except AGE          <- LAST WINS
#        plan_apply()
#
#  ---------------------------------------------------------------------------
#  Two rules, and no new vocabulary
#  ---------------------------------------------------------------------------
#
#  1. LAST WINS.  Every verb adds a layer; layers are merged in order and a
#     later one overwrites what an earlier one said about the same key.  That
#     is what makes "set everything, then fix one variable" a two-line edit
#     instead of a rewrite.
#
#     Note this is a DIFFERENT rule from `widen_ard(cells = )`, which picks
#     by SPECIFICITY (variable, then context, then kind, then default) and
#     ignores order.  Both are defensible; the point of the spike is to find
#     out which one is nicer to write.  They do not conflict, because the plan
#     resolves its layers into a `cells` map and then hands it to the existing
#     engine -- specificity still decides what a variable with no layer of its
#     own gets.
#
#  2. THE ROLES ARE SAID ONCE, WHERE THE DATA IS.  `table_plan()` takes the
#     NORMALIZED frame and only the columns
#     that play a part in the table: `cols` across, `rows` down, `label`
#     for the row identity.  Every other verb reads them from there, so
#     the stub, the group carrier and the header's denominator are not
#     restated and cannot disagree.
#
#     Normalising is NOT deferred.  Nothing in the plan feeds it, nothing
#     overrides it later, and deferring it meant `table_plan()` had to GUESS
#     whether what it was handed still needed flattening -- a guess that
#     silently skipped the step for every report once already.  Run it,
#     look at it, then name its columns.
#
#     Beyond that the keys are the ones you already know: `plan_cells()`
#     takes exactly what `widen_ard(cells = )` takes, and the display
#     verbs take `as_rtftables()`'s own arguments.
#
#  ---------------------------------------------------------------------------
#  Why it resolves to arguments rather than re-implementing anything
#  ---------------------------------------------------------------------------
#
#  `plan_apply()` builds `widen_ard()`'s argument list and calls it.  Nothing about the conversion is duplicated, so the
#  plan cannot drift away from the immediate form -- and `plan_apply(stage =
#  "args")` can SHOW the call the plan amounts to, which is the honest answer
#  to "what is this thing going to do".
#
#  ---------------------------------------------------------------------------
#  Known gaps (a spike states them rather than hiding them)
#  ---------------------------------------------------------------------------
#
#  * A token that states its own digits (`{mean:.2f}`) keeps them;
#    `plan_digits()` only fills tokens that left the question open (`{mean}`,
#    or `{p:%}`, which is plan-only notation for "percent, digits from the
#    plan").  The alternative -- a later `plan_digits()` overriding an
#    explicit token -- would make house-library templates tunable per study,
#    and is the first thing to reconsider.
#  * The call site recorded on a layer (.plan_site()) is the verb's call as
#    written, so an error names the statements that declared it.  It is
#    found by the verb's FUNCTION, so a call made through do.call() is
#    attributed to the right verb too.
#  * `plan_*` collides with the verb names on design/plan-resolver.  That is
#    informative rather than accidental -- both spikes want the same namespace
#    -- but the two would have to be reconciled before either shipped.
#


# -- layer plumbing ----------------------------------------------------------

# A plan is the ARD, untouched, plus an ordered list of declarations.  The ARD
# is held rather than transformed, so a plan can be printed, inspected and
# re-pointed at a new data cut without anything having been computed yet.
# The call the author actually wrote.  A plan is ONE statement, so when
# the resolver fails at the end there is no line number to go on -- and
# that was the one clear advantage the immediate form still had.  Walk out
# to the nearest frame whose FUNCTION is one of the exported plan verbs and
# keep its call, with the verb's name put in front.  The frame is found by
# the function, not by the name in the call: do.call(plan_style, args) puts
# the function object there, and an outer plan_cells(<lazy plan>) call
# still on the stack must not be taken for the site of every layer.
.plan_verbs <- new.env(parent = emptyenv())

.plan_verb_list <- function() {
  if (is.null(.plan_verbs$fns)) {
    ns <- asNamespace("rtfreporter")
    nms <- sort(grep("^plan_|^table_plan$", getNamespaceExports(ns),
                     value = TRUE))
    .plan_verbs$fns <- stats::setNames(
      lapply(nms, function(n) get(n, envir = ns)), nms)
  }
  .plan_verbs$fns
}

.plan_site <- function() {
  verbs <- .plan_verb_list()
  # sys.call(0) is this function, -1 is .plan_layer(), -2 the verb (or a
  # verb further out): the innermost verb is met first.
  for (i in seq_len(max(sys.nframe() - 1L, 0L))) {
    fn <- sys.function(-i)
    for (nm in names(verbs)) {
      if (identical(fn, verbs[[nm]])) {
        cl <- sys.call(-i)
        cl[[1L]] <- as.name(nm)
        return(cl)
      }
    }
  }
  NULL
}

# Which statements built the call that has just failed.  With one layer
# per kind this is exact; with several it is the short list to look at.
.plan_blame <- function(plan, kinds) {
  cl <- Filter(Negate(is.null),
               lapply(plan$layers, function(l)
                 if (l$kind %in% kinds) l$site else NULL))
  if (!length(cl)) return("")
  # `|>` is syntax: sys.call() sees the desugared nesting, so the first
  # argument is the whole pipeline so far.  Drop it and show the verb with
  # its OWN arguments, which is what the author wrote on that line.
  txt <- vapply(cl, function(z) {
    if (length(z) > 1L) z <- z[-2L]
    paste(deparse(z), collapse = " ")
  }, "")
  txt <- ifelse(nchar(txt) > 64L, paste0(substr(txt, 1L, 61L), "..."), txt)
  # the same statement once, with how many layers it set up
  n <- table(factor(txt, levels = unique(txt)))
  txt <- paste0(names(n), ifelse(n > 1L, paste0(" (", n, " times)"), ""))
  paste0("\n  declared by:\n",
         paste0("    ", txt, collapse = "\n"))
}

# Run a stage and, if it fails, say which statements set it up.
.plan_stage <- function(expr, plan, kinds) {
  withCallingHandlers(expr, error = function(e) {
    # A role nobody declared has no layer to blame: say where it goes.
    if (inherits(e, "rtfreporter_missing_role")) {
      .ard_stop(conditionMessage(e), "\n  Declare it with table_plan(",
                e$role, " = ).")
    }
    # the message gains its layers; a class of this package's (an ARD with
    # every row filtered out) still leaves plan_apply() (#1181)
    cls <- grep("^rtfreporter_", class(e), value = TRUE)
    stop(structure(class = c(cls, "simpleError", "error", "condition"),
                   list(message = paste0(conditionMessage(e), .plan_blame(plan, kinds)),
                        call = NULL)))
  })
}

.plan_layer <- function(plan, kind, fields) {
  if (!inherits(plan, "table_plan")) {
    .ard_stop("Expected a table_plan; pipe from table_plan(ard).")
  }
  fields <- fields[!vapply(fields, is.null, logical(1L))]
  # Recorded even when empty: calling the verb is the declaration, and
  # `plan_rtf()` with nothing in it still means "make pages".
  plan$layers[[length(plan$layers) + 1L]] <-
    list(kind = kind, fields = fields, site = .plan_site())
  # A fresh cache per plan VALUE.  The environment is shared by reference
  # between copies, so a derived plan must not inherit its parent's --
  # that is how a stale column list would outlive the layer that changed
  # it.  Replacing it here makes staleness impossible by construction.
  plan$cache <- new.env(parent = emptyenv())
  plan
}

# The layers of one kind, in the order they were declared.
# How far the plan goes is a fact about what it DECLARES, not something
# the caller should have to repeat.  Anything that only makes sense once
# there are pages -- the as_rtftables() settings, the header, the cell
# styles, the steps after -- means the answer is pages; otherwise the
# plan stops at the table data.frame.
.plan_reach <- function(plan) {
  kinds <- vapply(plan$layers, `[[`, "", "kind")
  if (any(kinds %in% c("group", "hide", "blanks", "pages", "colpages",
                       "style", "header", "styles", "after",
                       "columns", "restyle",
                       "titles", "footnotes", "listing"))) "pages"
  # a finished table has no cells to make: plan_cells(na = ) on it is
  # what the pages print for a missing value
  else if (identical(plan$kind, "wide") && "cell_options" %in% kinds) "pages"
  # an empty table's footnote is the pages'
  else if (any(vapply(plan$layers, function(l) identical(l$kind, "empty") &&
                        !is.null(l$fields$footnote), NA))) "pages"
  else "table"
}

# The long frame the roles are named against: the data as handed in,
# with the ARD column names it was told about.  There is nothing to
# compute -- flattening and any dplyr happen before the plan -- so
# print() can always answer what the roles may name.
.plan_long <- function(plan) {
  if (!is.null(plan$cache$long)) return(plan$cache$long)
  if (is.null(plan$data)) return(NULL)
  v <- tryCatch(.plan_prepare(plan, plan$data),
                error = function(e) plan$data)
  if (!is.null(v)) plan$cache$long <- v
  v
}

# What a stage left behind, remembered as it goes.  plan_apply() fills
# these in, so a print() after a run costs nothing and shows everything.
.plan_remember <- function(plan, what, x) {
  plan$cache[[what]] <- x
  invisible(NULL)
}

.plan_of <- function(plan, kind) {
  keep <- vapply(plan$layers, function(l) identical(l$kind, kind), logical(1L))
  lapply(plan$layers[keep], `[[`, "fields")
}

# Last wins, per field.  `levels` and `labels` merge one name at a time so a
# later layer can add one variable's order without restating the rest -- which
# is the whole point of the rule at the granularity that matters.
.plan_merge <- function(layers, deep = character()) {
  out <- list()
  for (fields in layers) {
    for (nm in names(fields)) {
      if (nm %in% deep && is.list(out[[nm]]) && is.list(fields[[nm]])) {
        for (k in names(fields[[nm]])) out[[nm]][[k]] <- fields[[nm]][[k]]
      } else {
        out[[nm]] <- fields[[nm]]
      }
    }
  }
  out
}

# A verb records only what its call says: an argument left out is NULL and
# is not written, so a later call of the same verb cannot reset what an
# earlier one set.  The defaults those arguments stand for are applied
# here, once the layers are merged -- and only when the verb was called at
# all.  Each entry: the defaults, and the order the verb writes its fields
# in, so one call resolves to the fields it always had.
.plan_defaults <- list(
  stub  = list(defaults = function(m) list(before = FALSE),
               order = c("vars", "name", "indent", "group_summary", "before",
                         "heading")),
  total = list(defaults = function(m) list(label = "Total", position = "last"),
               order = c("label", "position", "direction", "row_label", "over")),
  empty = list(defaults = function(m) c(
                 if (!isTRUE(m$.no_text)) list(text = "No subjects met the criteria."),
                 list(when = "auto", position = "last", .no_text = FALSE)),
               order = c("text", "when", "position", "footnote", "border_top", "align", ".no_text")),
  sort  = list(defaults = function(m) list(.keep = TRUE),
               order = c("sort", "sort_stat", ".keep")),
  # `.keep` is plan_paginate_group()'s; plan_row_group() shares the kind
  group = list(defaults = function(m) if (isTRUE(m$.page)) list(.keep = TRUE),
               order = c("group_col", ".keep", ".page", ".heading", ".heading_at"))
)

# The layers of one kind merged (last wins, per field), with the defaults
# of the arguments no call gave.  Not called: an empty list.
.plan_resolve <- function(plan, kind) {
  layers <- .plan_of(plan, kind)
  out <- .plan_merge(layers)
  d <- .plan_defaults[[kind]]
  if (!length(layers) || is.null(d)) return(out)
  def <- d$defaults(out)
  miss <- setdiff(names(def), names(out))
  if (!length(miss)) return(out)
  # each default goes in before the field that follows it in the verb's
  # order, the others staying where the merge put them
  for (nm in miss) {
    after <- d$order[seq_along(d$order) > match(nm, d$order)]
    nms <- names(out) %||% character()
    at <- match(intersect(after, nms)[1L], nms)
    one <- stats::setNames(list(def[[nm]]), nm)
    out <- if (is.na(at)) c(out, one) else
      c(out[seq_len(at - 1L)], one, out[seq.int(at, length.out = length(out) - at + 1L)])
  }
  out
}


# -- digits ------------------------------------------------------------------

# Fill the tokens that left their format open.  `{mean}` becomes `{mean:.2f}`
# and `{p:%}` becomes `{p:.1f%}`; `{N:d}` and `{mean:.3f}` are left alone
# because they already answered the question.
# How many digits a STATISTIC gets.  `cands` are the declarations that
# could apply, most specific first; the first that names the statistic
# wins, and a declaration that names nothing (one number for every
# token) wins at its own level.  So `plan_digits(c(mean = 2, sd = 3))`
# as the house rule and `plan_digits(AGE = c(mean = 1, sd = 2))` for
# one variable is two lines, and `plan_digits(AGE = c(mean = 1))`
# leaves that variable's `sd` to the house rule.
.plan_digits_for <- function(cands, stat) {
  for (d in cands) {
    if (is.null(d) || !length(d)) next
    nm <- names(d)
    if (is.null(nm)) return(d[[1L]])
    i <- match(stat, nm)
    if (!is.na(i)) return(d[[i]])
    j <- which(!nzchar(nm))
    if (length(j)) return(d[[j[1L]]])
  }
  NULL
}

.plan_fill_one <- function(tpl, cands) {
  if (!is.character(tpl) || !length(tpl)) return(tpl)
  for (i in seq_along(tpl)) {
    for (tok in unique(.ard_tokens(tpl[i]))) {
      pt <- .ard_token_parts(tok)
      if (identical(pt$spec, "") || identical(pt$spec, "%")) {
        d <- .plan_digits_for(cands, pt$name)
        if (is.null(d) || all(is.na(d))) next
        # a number is decimals; "4s" is significant digits, which is
        # the token grammar's own distinction (`.4f` / `.4s`) rather
        # than a second argument to learn
        sg <- is.character(d) && grepl("^[0-9]+s$", trimws(d))
        fmt <- if (sg) paste0(".", sub("s$", "", trimws(d)), "s")
               else paste0(".", as.integer(d), "f")
        new <- paste0("{", pt$name, ":", fmt,
                      if (identical(pt$spec, "%")) "%" else "", "}")
        tpl[i] <- gsub(tok, new, tpl[i], fixed = TRUE)
      }
    }
  }
  tpl
}

# A cells entry is a bare template, a named vector of row templates, a chain
# (an unnamed list, possibly holding formulas), a named list of row chains
# (`list(`Mean (SD)` = list(N < 3 ~ "{mean} (-)", "{mean} ({sd})"))`) or an
# cell_rows object.  Only templates can be rewritten: a bare one, and the
# template of a guard (`cond ~ "tpl"`, whose condition and environment are
# kept).  One rule for every template a cell can print, guarded or not, at
# whatever depth the entry holds it.
.plan_fill_entry <- function(entry, cands) {
  if (is.null(entry) || !length(cands)) return(entry)
  if (is.character(entry)) return(.plan_fill_one(entry, cands))
  if (inherits(entry, "formula")) return(.plan_fill_formula(entry, cands))
  if (is.list(entry)) {
    for (i in seq_along(entry)) {
      if (is.character(entry[[i]])) {
        entry[[i]] <- .plan_fill_one(entry[[i]], cands)
      } else if (inherits(entry[[i]], "formula")) {
        entry[[i]] <- .plan_fill_formula(entry[[i]], cands)
      } else if (is.list(entry[[i]])) {
        entry[[i]] <- .plan_fill_entry(entry[[i]], cands)
      }
    }
  }
  entry
}

# A guard `cond ~ "tpl"` with its template filled; the condition and the
# formula's own environment are kept.  A one-sided formula or one whose
# right side is no string is returned as it was.  With `key` and `val` the
# condition becomes `(key == "val") & (cond)`.
.plan_fill_formula <- function(f, cands, key = NULL, val = NULL) {
  if (length(f) != 3L || !is.character(f[[3L]])) return(f)
  lhs <- f[[2L]]
  if (!is.null(key)) {
    lhs <- call("&", call("(", call("==", as.name(key), val)),
                call("(", lhs))
  }
  stats::as.formula(call("~", lhs, .plan_fill_one(f[[3L]], cands)),
                    env = environment(f))
}

# Digits keyed by a row key's value (#751): `plan_digits(PARAMCD = c(ALT = 1,
# BILI = 3))`, a define's SignificantDigits one parameter at a time.  Such a
# key is a column of the long frame that is no analysis variable, and the
# names of its value are values of that column.
.plan_row_key_digits <- function(dig, x, vars) {
  rk <- setdiff(names(dig), c("default", ".rows", vars))
  rk <- rk[rk %in% names(x)]
  for (k in rk) {
    nm <- names(dig[[k]])
    if (is.null(nm) || !all(nzchar(nm))) {
      .ard_stop(paste0(
        "plan_digits(", k, " = ) names a row key, so its digits are given ",
        "value by value:\n  `", k, " = c(<value> = 1, ...)`, or `", k,
        " = list(<value> = c(mean = 1, sd = 2), ...)`."))
    }
  }
  rk
}

# A cells entry with its digits filled in, the rows that carry a value of a
# row key (`rk`) taking that value's own.  Every template of a chain becomes
# `KEY == "<value>" ~ <template, the value's digits>` for each value the
# rows `sel` carry, followed by the template with the digits it had; a guard
# of the caller's (`cond ~ "tpl"`) is split the same way, `(KEY == "<value>") &
# (cond)` first, so its place in the chain is kept.  So a variable's own digits win, then the
# value's, then the context's, the kind's and the default.
# Returns list(entry, filled = the entry without the values' digits, check =
# whether a row can reach that entry, so its open tokens need an answer).
.plan_fill_keyed <- function(entry, dig, rk, sel, v, ctx, knd, variable = TRUE,
                             group = NA_character_, whole = FALSE) {
  plain  <- dig[setdiff(names(dig), rk)]
  filled <- .plan_fill_entry(entry, .plan_pick(plain, v, ctx, knd, group, whole))
  out <- list(entry = filled, filled = filled, check = TRUE)
  if (is.null(entry) || !length(rk)) return(out)
  # `v` an analysis variable: its own digits come before the value's; a
  # key of the cells map (`continuous`) comes after them
  own <- variable && !is.na(v) && v %in% names(plain)
  rest <- if (own) .plan_pick(plain[setdiff(names(plain), v)], NA_character_, ctx, knd,
                              group, whole)
          else .plan_pick(plain, v, ctx, knd, group, whole)
  own <- if (own) list(plain[[v]]) else list()
  guards <- list()
  for (k in rk) {
    seen <- unique(as.character(sel[[k]]))
    seen <- seen[!is.na(seen)]
    vals <- intersect(names(dig[[k]]), seen)
    for (val in vals) {
      guards[[length(guards) + 1L]] <-
        list(key = k, val = val, cands = c(own, list(dig[[k]][[val]]), rest))
    }
    if (length(seen) && all(seen %in% vals)) out$check <- FALSE
  }
  if (!length(guards)) return(out)
  base <- .plan_pick(plain, v, ctx, knd, group, whole)
  one_chain <- function(ch) {
    if (inherits(ch, "formula")) ch <- list(ch)
    els <- list()
    for (el in as.list(ch)) {
      isf <- inherits(el, "formula")
      if (isf && (length(el) != 3L || !is.character(el[[3L]]))) {
        els[[length(els) + 1L]] <- el
        next
      }
      if (!isf && !is.character(el)) {
        els[[length(els) + 1L]] <- el
        next
      }
      tpl <- if (isf) .plan_fill_formula(el, base) else .plan_fill_one(el, base)
      for (g in guards) {
        if (isf) {
          if (identical(.plan_fill_one(el[[3L]], g$cands), tpl[[3L]])) next
          els[[length(els) + 1L]] <-
            .plan_fill_formula(el, g$cands, g$key, g$val)
        } else {
          mine <- .plan_fill_one(el, g$cands)
          if (identical(mine, tpl)) next
          els[[length(els) + 1L]] <- stats::as.formula(
            call("~", call("==", as.name(g$key), g$val), mine),
            env = baseenv())
        }
      }
      els[[length(els) + 1L]] <- tpl
    }
    els
  }
  out$entry <- if (inherits(entry, "cell_rows")) {
    structure(lapply(unclass(entry), one_chain), class = class(entry))
  } else if (!is.null(names(entry)) && any(nzchar(names(entry)))) {
    lapply(as.list(entry), one_chain)
  } else {
    one_chain(entry)
  }
  out
}

# `{p:%}` is plan-only notation.  A template that reaches the engine still
# carrying it never had a `plan_digits()` to answer it, and the engine's own
# message ("Unknown format spec") would not say that, so this one does.
.plan_check_open <- function(entry, key) {
  # every template the entry can print: bare, a guard's right side, and
  # those of a row's own chain (a named list of chains), the same walk as
  # .plan_fill_entry()
  tpls_of <- function(e) {
    if (is.character(e)) return(e)
    if (inherits(e, "formula")) {
      return(if (length(e) == 3L && is.character(e[[3L]])) e[[3L]] else character())
    }
    if (is.list(e)) return(unlist(lapply(e, tpls_of), use.names = FALSE))
    character()
  }
  tpls <- tpls_of(entry)
  for (tpl in tpls) {
    for (tok in .ard_tokens(tpl)) {
      if (identical(.ard_token_parts(tok)$spec, "%")) {
        .ard_stop(paste0(
          "`", tok, "` asks the plan for its digits, but nothing declared ",
          "them for ", sQuote(key), ".\n",
          "  Add `plan_digits(", key, " = <n>)`, or a plan-wide ",
          "`plan_digits(<n>)`,\n",
          "  or write the digits in the template: `{",
          .ard_token_parts(tok)$name, ":.1f%}`."))
      }
    }
  }
  invisible(NULL)
}


# -- what kind of thing is this? ---------------------------------------------

# Four answers, decided by the columns and nothing else -- no class, no
# attribute, because an ARD keeps its class through a bind_rows() with a
# frame of a different shape and so cannot be trusted to say what it is.
#
#   "ard"        a cards/cardx ARD: needs flattening first
#   "normalized" already through normalize_ard(): our own .label / .kind
#   "long"       somebody's OWN long summary: stat_name + stat and no more
#   "wide"       one row per printed row: the ARD half has nothing to do
#
# The "long" case is the point of the classifier.  A statistician who
# summarised with dplyr has a frame with keys, a statistic name and a
# value, which is everything `widen_ard()` reads -- so the cell template
# language, the row templates and the last-wins digits are all usable with
# no cards anywhere.
.plan_source_kind <- function(x, roles = NULL) {
  if (!is.data.frame(x)) return("ard")
  nm <- names(x)
  # A frame that SAYS which of its columns are the statistic and its
  # value is a long frame, whatever those columns are called.  Judging
  # it by the cards names alone would call it a finished table.
  for (k in c("variable", "stat_name", "stat")) {
    src <- roles[[k]]
    if (!is.null(src) && as.character(src)[1L] %in% nm) nm <- c(nm, k)
  }
  if (any(c(".label", ".kind") %in% nm)) return("normalized")
  if (all(c("stat_name", "stat") %in% nm)) {
    # cards' own shape still needs flattening: it says so with `context`
    # or with the group pairs.  A frame carrying neither was built by hand.
    if ("context" %in% nm || any(grepl("^group[0-9]+$", nm))) return("ard")
    return("long")
  }
  "wide"
}


# -- the constructor ---------------------------------------------------------

#' A deferred, last-wins plan for a table
#'
#' `table_plan()` starts a plan, and takes the **roles**: which column goes
#' across the table, which go down it, which carries the row identity.
#' The names must be columns of the data you hand it, so you can check them
#' by looking.  Every `plan_*()`
#' verb after it adds a declaration, and nothing runs until [plan_apply()].
#'
#' The rule is **last wins** --- a later layer overwrites what an earlier one
#' said about the same key --- so "set everything, then fix one variable" is a
#' two-line edit:
#'
#' ```r
#' plan_digits(2) |> plan_digits(AGE = 0)
#' ```
#'
#' Last wins argument by argument.  An argument whose value is a named list
#' or named vector, such as `plan_columns(widths = c(AGE = 1200, SEX =
#' 900))`, is replaced as a whole: a later `plan_columns(widths = c(AGE =
#' 1500))` leaves `AGE` only, and the names it leaves out are not kept from
#' the earlier call.  An argument the later call leaves out keeps its
#' earlier value.  [plan_levels()], [plan_labels()] and [plan_nest()] are
#' the exception: they merge one key at a time.
#'
#' Within one layer the keys are
#' picked by specificity, as [widen_ard()]'s `cells` are: an analysis
#' variable before a kind, a kind before the default.
#'
#' @param x What the table is built from.  A plan does **not** flatten:
#'   `cols` / `rows` / `label` name columns of what you hand it, so
#'   flatten first and look at the result.
#'   * a frame through [normalize_ard()] --- the ordinary case;
#'   * **any long frame of statistics**: keys, a `stat_name` and a `stat`,
#'     built with dplyr and no cards anywhere.  [plan_cells()] does the
#'     work;
#'   * a frame that is already the table, for the display half on its own;
#'   * a frame of subject records, with [plan_listing()].
#'
#'   A raw cards ARD is refused, with the line to write.
#' @param cols The key that goes **across** the table, as
#'   `widen_ard(cols = )` takes it: one or more columns, optionally
#'   renamed `c(new = old)`.  The order of its values across the table is
#'   the ARD's (a factor's levels) unless `plan_levels(<key> = c(...))`
#'   says otherwise.  Left out when the ARD has no group to spread (one
#'   arm): one column, `All` (see [widen_ard()]).  On data with no row
#'   (an ARD of no record), a `cols` or `rows` key that is a plain name
#'   and no column of the data is made empty, so [plan_empty()] prints
#'   its sentence: a misspelled key is not caught then.
#' @param rows The keys that go **down** it, likewise.  Left out, the
#'   analysis variable is used (as `group`).
#'   \describe{
#'     \item{Names}{Each name is the column the finished table gets, and
#'       later verbs refer to it by that name ([plan_stub()],
#'       `plan_paginate_group(col = )`, [plan_hide()]); left unnamed, a
#'       key keeps its column's name (`rows = "variable"` gives a column
#'       `variable`).}
#'     \item{`"variable"`}{The column that holds the analysis variable's
#'       name, so `c(group = "variable")` makes one block of rows per
#'       analysis variable (AGE, SEX, ...).}
#'     \item{Subgroups}{Subgroups from different variables laid one under
#'       another come from `normalize_ard(stack = )`; see the article
#'       *Tables from an ARD, step by step* (*Subgroups*).}
#'   }
#' @param label The column carrying the **row identity** --- the text in
#'   the label column.  `".label"` by default (what [normalize_ard()]
#'   builds), `NA` for a table that has none, or a guarded template.
#'   `.label` holds, per row: the category (`variable_level`) for a
#'   categorical variable; the deepest level's value in a `hierarchy`; and
#'   `NA` for a continuous variable, whose rows are named by the
#'   [plan_cells()] template names (`"Mean (SD)"`).
#' @param show_keys Row keys this table also shows **as variables**.
#'   `NULL` (default): none.
#'   \describe{
#'     \item{What it does}{A key's own counts
#'       (`cards::ard_tabulate(adsl, by = TRT, variables = SEX)`), which
#'       [normalize_ard()] marks as a key's own tabulation once SEX is a
#'       key anywhere in the ARD (a subgroup layer of another analysis), go
#'       to the body instead of only to the header's `{n}`.}
#'     \item{Example}{With `rows = c(block = "variable", grp = "subgroup",
#'       lvl = "subgroup_level")` SEX's n (%) is a block of its own beside
#'       the ORR's SEX subgroups.}
#'     \item{Refused}{A column key (its counts are the columns'
#'       populations).}
#'   }
#' @param stat Which of **your** columns play the three parts [widen_ard()]
#'   reads by name, as a named vector:
#'   \describe{
#'     \item{`variable`}{the analysis variable, what [plan_cells()] and
#'       [plan_digits()] key on;}
#'     \item{`name`}{which statistic a row is;}
#'     \item{`value`}{what it is worth.}
#'   }
#'   `stat = c(variable = "PARAMCD", name = "STAT", value = "AVAL")`.  A
#'   frame from \pkg{cards} already calls them `variable`, `stat_name` and
#'   `stat` and needs none of this; a summary somebody built with dplyr says
#'   so here, once, instead of being asked again by every verb.  Name only
#'   the parts your frame calls something else.
#' @param value For a frame of **records** (an ADaM, one row a record): the
#'   column whose value a cell prints, `value = "AVAL"`.  That makes a
#'   records plan: one row a `rows` key (a subject: `rows = c(subject = ~
#'   "{USUBJID}/{AGE}/{SEX}")`), the records' values spread across `cols`,
#'   one cell template (`plan_cells("{value:.3s}", na = "BLQ")`) -- a
#'   listing laid out as a table, with nothing reshaped by hand.  Two
#'   records of one key and column (the row key as resolved, a template
#'   included) with different values stop, naming the key, the column and
#'   the values; the same value twice is one.  See [plan_append()] for its
#'   summary under it.
#'
#' @section Where the other settings went:
#' `table_plan()` takes the **roles** and nothing else.  Every other setting
#' belongs to the verb whose job it is:
#'
#' * a template per cell or a row per statistic, `stat` / `stat_fmt`, the empty-cell text: [plan_cells()] (`stats =`, `value =`, `na =`)
#' * the statistic a frequency order totals: [plan_sort()] (`stat =`)
#' * reporting what the templates did not use: [plan_cells()] (`notes =`)
#' * the separator several `cols` keys are joined with in the column names: [plan_columns()] (`sep =`)
#'
#' @return An object of class `table_plan`.
#'
#' @examples
#' if (requireNamespace("cards", quietly = TRUE)) {
#'   ard <- cards::ard_stack(
#'     cards::ADSL, .by = ARM,
#'     cards::ard_summary(variables = c(AGE, BMIBL)),
#'     cards::ard_tabulate(variables = SEX))
#'
#'   ard |>
#'     normalize_ard() |>
#'     table_plan(cols = "ARM", rows = c(group = "variable")) |>
#'     plan_cells(continuous  = c("Mean (SD)" = "{mean} ({sd})"),
#'                categorical = "{n} ({p:%})") |>
#'     plan_digits(2) |>
#'     plan_digits(AGE = 0, SEX = 1) |>
#'     plan_apply()
#' }
#' @seealso [plan_apply()], [normalize_ard()], [widen_ard()]
#' @export
table_plan <- function(x = NULL, cols = NULL, rows = NULL, label = NULL,
                       stat = NULL, show_keys = NULL, value = NULL) {
  data <- x
  # A frame of records (an ADaM, one row a record) with `value`: a RECORDS
  # plan.  One row a `rows` key, the records' values spread across `cols`,
  # one cell template (plan_cells("{value:.3s}", na = "BLQ")).  Inside it is
  # the long route with one statistic, `value`, and no row identity but the
  # keys: nothing is reshaped by hand.
  if (!is.null(value)) {
    if (!is.character(value) || length(value) != 1L || is.na(value)) {
      .ard_stop("table_plan(value = ) names one column of the records: the value a cell prints.")
    }
    if (!is.data.frame(data) || !value %in% names(data)) {
      .ard_stop(sprintf(paste0(
        "table_plan(value = %s): no such column.\n  Columns: %s"),
        sQuote(value), paste(utils::head(names(data), 12L), collapse = ", ")))
    }
    if (is.null(rows) && is.null(label)) {
      .ard_stop(paste0(
        "table_plan(value = ): a records plan needs `rows` -- the key(s) one ",
        "row stands for\n  (a subject: rows = c(subject = ~ \"{USUBJID}/{AGE}/{SEX}\"))."))
    }
    if (!is.null(stat)) .ard_stop("table_plan(value = ) takes no `stat`: the records are not statistics.")
    data$variable <- rep("value", nrow(data))
    data$stat_name <- rep("value", nrow(data))
    data$stat <- data[[value]]
    if (is.null(label)) {
      data$.label <- rep(NA_character_, nrow(data))
      label <- NA
    }
  }
  # Internally the three parts keep the names widen_ard() reads them by.
  parts <- .plan_stat_roles(stat)
  roles <- list(cols = cols, rows = rows, label = label,
                variable = parts[["variable"]], stat_name = parts[["name"]],
                stat = parts[["value"]], show_keys = show_keys)
  roles <- roles[!vapply(roles, is.null, logical(1L))]
  if (is.null(data)) {
    .ard_stop(paste0(
      "`x` (the data) is required.  The roles name its columns, and that ",
      "is what lets a typo\n  be caught here rather than three stages later.\n",
      "  A house style that serves every study is an ordinary ",
      "function:\n",
      "    my_dm <- function(d) table_plan(d, cols = ...) |> ",
      "plan_cells(...)"))
  }
  kind <- .plan_source_kind(data, roles)
  if (identical(kind, "ard")) {
    .ard_stop(paste0(
      "table_plan() takes the NORMALIZED frame, not a raw ARD, so that ",
      "`cols` / `rows` / `label`\n  name columns you can see.  ",
      "Flatten it first:\n",
      "    ard |>\n",
      "      normalize_ard() |>\n",
      "      table_plan(cols = ...)\n",
      "  normalize_ard() is what adds `.label`, `.kind` and `.depth`, ",
      "and names the\n  hierarchy levels -- which is what `rows` ",
      "and `label` then point at."))
  }
  data <- .plan_check_roles(data, roles)
  p <- structure(list(data = data, kind = kind, roles = roles,
                      layers = list(), records = value,
                      cache = new.env(parent = emptyenv())),
                 class = "table_plan")
  p
}

# `stat = c(variable = , name = , value = )` -> its three parts, checked.
# One argument for the three because they are one question -- "what does
# your frame call the parts of a statistic" -- asked once.
.plan_stat_roles <- function(stat) {
  if (is.null(stat)) return(list())
  stat <- as.list(stat)
  nm <- names(stat)
  known <- c("variable", "name", "value")
  if (is.null(nm) || !all(nzchar(nm)) || !all(nm %in% known) ||
      anyDuplicated(nm)) {
    .ard_stop(paste0(
      "table_plan(stat = ) names the parts of a statistic your frame calls ",
      "something else:
",
      "    stat = c(variable = \"PARAMCD\", name = \"STAT\", value = \"AVAL\")
",
      "  Each part at most once, and only these three names."))
  }
  ok <- vapply(stat, function(v) is.character(v) && length(v) == 1L &&
                 !is.na(v) && nzchar(v), logical(1L))
  if (!all(ok)) {
    .ard_stop("table_plan(stat = ): each part is one column name.")
  }
  stat
}

# `a | b | c` -> c("a", "b", "c"): how a header cell lists its columns.
.plan_split_bar <- function(x) {
  if (is.null(x) || is.na(x)) return(character())
  v <- trimws(strsplit(x, "|", fixed = TRUE)[[1L]])
  v[nzchar(v)]
}

# One header cell, given as a row of a data frame (a workbook's row, or one
# written in R), to its typed values: `line` a whole number, `bold` TRUE /
# FALSE, the rest text (quoted to keep spaces; `\n` a line break).  NA says
# nothing, and nothing is what the cell then carries.
.plan_header_cell_types <- c(line = "int", cols = "text", span = "text",
                             text = "text", align = "text", bold = "bool",
                             border_top = "text", border_bottom = "text")

.plan_header_cell <- function(row) {
  out <- list()
  for (cn in names(.plan_header_cell_types)) {
    x <- if (cn %in% names(row)) row[[cn]] else NULL
    if (is.null(x) || is.na(x)) next
    bad <- function(what) .ard_stop(sprintf("`col_header$%s` must be %s; got %s.",
                                             cn, what, sQuote(x)))
    out[[cn]] <- switch(.plan_header_cell_types[[cn]],
      int = {
        v <- suppressWarnings(as.numeric(x))
        if (is.na(v) || v != round(v)) bad("a whole number")
        as.integer(v)
      },
      bool = if (is.logical(x)) x else {
        u <- toupper(trimws(x))
        if (u %in% c("TRUE", "YES", "Y", "1")) TRUE
        else if (u %in% c("FALSE", "NO", "N", "0")) FALSE
        else bad("TRUE or FALSE")
      },
      text = {
        x <- as.character(x)
        q <- regmatches(x, regexec("^([\"'])(.*)\\1$", x))[[1L]]
        if (length(q)) x <- q[3L]
        gsub("\\n", "\n", gsub("\r\n", "\n", x, fixed = TRUE), fixed = TRUE)
      })
  }
  out
}

# The header as cell rows, resolved against the page it heads: `cols` are
# names / `.values` / positions / `KEY = value`, `span` makes one cell,
# one per column, or one per value of a key.  What comes back is what a
# hand-written rtf_col_header() would have been, so the tokens and the
# rest of the header machinery see nothing new.
.plan_header_cells_resolve <- function(sh, page_names, spread, plan) {
  keys <- unname(as.character(unlist(plan$roles$cols)))
  # the stub: the columns it folded, and the page's column they became (its
  # name, else the first column, where stub_cols() puts it)
  stub <- .plan_resolve(plan, "stub")
  folded <- character()
  stub_col <- NA_character_
  if (length(stub)) {
    folded <- as.character(unlist(stub$vars %||% c(.plan_row_keys(plan),
                                                   .plan_label_name(plan))))
    stub_col <- if (!is.null(stub$name) && stub$name %in% page_names) stub$name else
      if (length(page_names) && !page_names[1L] %in% spread) page_names[1L] else NA_character_
  }
  sep <- .plan_sep(plan)
  # each spread column's key values: from the data where it can be
  # rebuilt, by splitting the name otherwise
  d <- plan$data
  kv <- list()
  if (length(keys) && all(keys %in% names(d))) {
    combo <- unique(as.data.frame(lapply(d[keys], as.character),
                                  stringsAsFactors = FALSE))
    combo <- combo[stats::complete.cases(combo), , drop = FALSE]
    nm <- do.call(paste, c(unname(as.list(combo)), sep = sep))
    for (i in seq_along(nm)) kv[[nm[i]]] <- unlist(combo[i, ], use.names = FALSE)
  }
  key_of <- function(col, key) {
    k <- match(key, keys)
    if (is.na(k)) {
      .ard_stop(sprintf(paste0("`col_header`: %s is not a column key; ",
                               "the keys are %s."), sQuote(key),
                        paste(sQuote(keys), collapse = ", ")))
    }
    v <- kv[[col]] %||% strsplit(col, sep, fixed = TRUE)[[1L]]
    if (k <= length(v)) v[[k]] else NA_character_
  }
  # a column's values of the keys up to `key` (the outer keys first), one
  # string: an inner key's span is one cell per value under each outer one
  path_of <- function(col, key) {
    key_of(col, key)
    v <- kv[[col]] %||% strsplit(col, sep, fixed = TRUE)[[1L]]
    paste(v[seq_len(min(match(key, keys), length(v)))], collapse = sep)
  }
  n <- length(page_names)
  sel <- function(x) {
    out <- integer()
    for (it in .plan_split_bar(x)) {
      m <- regmatches(it, regexec("^(.+?)\\s*=\\s*(.+)$", it))[[1L]]
      r <- regmatches(it, regexec("^([0-9]+)\\s*:\\s*([0-9]+|last)$", it))[[1L]]
      if (identical(it, ".values")) {
        out <- c(out, match(spread, page_names))
      } else if (length(r)) {
        to <- if (identical(r[3L], "last")) n else as.integer(r[3L])
        out <- c(out, seq(as.integer(r[2L]), to))
      } else if (grepl("^[0-9]+$", it)) {
        out <- c(out, as.integer(it))
      } else if (length(m) && !it %in% page_names) {
        hit <- spread[vapply(spread, function(cc)
          identical(key_of(cc, trimws(m[2L])), trimws(m[3L])), NA)]
        out <- c(out, match(hit, page_names))
      } else if (it %in% page_names) {
        out <- c(out, match(it, page_names))
      } else if (!is.na(stub_col) && it %in% folded) {
        # a row key the stub folded (a study's plan_stub(name = ) on a
        # template's `group`): the stub column it is now
        out <- c(out, match(stub_col, page_names))
      } else {
        .ard_stop(sprintf(paste0("`col_header`: no column %s on the page.",
                                 "\n  Columns: %s"), sQuote(it),
                          paste(page_names, collapse = ", ")))
      }
    }
    out <- sort(unique(out[!is.na(out)]))
    if (any(out < 1L | out > n)) {
      .ard_stop(sprintf("`col_header`: position outside 1..%d in %s.", n,
                        sQuote(x)))
    }
    out
  }
  units <- list()
  for (cl in sh$cells) {
    pos <- sel(cl[["cols"]])
    if (!length(pos)) next
    sp <- cl[["span"]]
    groups <- if (is.null(sp)) list(pos)
      else if (identical(sp, "each")) as.list(pos)
      else {
        v <- vapply(page_names[pos], function(cc) path_of(cc, sp), "")
        unname(split(pos, factor(v, levels = unique(v))))
      }
    # a cell that spans a column key says its number at that key's level
    # (its columns may be one: an arm with a single column, whose own full
    # key the numbers do not carry)
    nd <- if (!is.null(sp) && !identical(sp, "each")) match(sp, keys)
    for (g in groups) {
      # a cell with a text over columns that are not next to each other would
      # stand over the columns between them too: say so, as col_cell() does
      if (length(g) > 1L && any(diff(g) > 1L) && nzchar(cl[["text"]] %||% "")) {
        between <- setdiff(seq(min(g), max(g)), g)
        key <- if (grepl("^[^=|]+=[^|]+$", cl[["cols"]])) trimws(sub("=.*$", "", cl[["cols"]]))
        .ard_stop(sprintf(paste0(
          "`col_header`: the cell %s (`cols = %s`) matches columns that are not next to each other: %s.",
          "\n  The columns between them (%s) would be under its text too.",
          "\n  Write one cell for each run of adjacent columns%s."),
          sQuote(cl[["text"]]), sQuote(cl[["cols"]]),
          paste(page_names[g], collapse = ", "), paste(page_names[between], collapse = ", "),
          if (!is.null(key)) sprintf(" (`span = %s`: one cell for each value of %s under each outer value)",
                                     dQuote(key, FALSE), key)
          else sprintf(" (a `span` naming a column key does it), or `cols = %d:%d` for all the columns between them too",
                       min(g), max(g))))
      }
      units[[length(units) + 1L]] <- list(
        line = cl[["line"]], pos = range(g), text = cl[["text"]] %||% "",
        n_depth = if (length(g) == 1L && grepl("{n", cl[["text"]] %||% "", fixed = TRUE)) nd,
        n_span = if (grepl("{n", cl[["text"]] %||% "", fixed = TRUE)) nd,
        align = cl[["align"]], bold = cl[["bold"]],
        top = cl[["border_top"]], bottom = cl[["border_bottom"]])
    }
  }
  lines <- sort(unique(vapply(units, `[[`, 1L, "line")))
  rows <- lapply(lines, function(ln) {
    u <- Filter(function(x) identical(x$line, ln), units)
    u <- .plan_header_later_stands(u)
    u <- u[order(vapply(u, function(x) x$pos[1L], 1L))]
    # a line of plain cells (each over one column, no align / bold / border,
    # no N of a spanning cell) is a character vector
    plain <- all(vapply(u, function(x) x$pos[1L] == x$pos[2L] &&
      is.null(x$n_depth) && is.null(x$align) && is.null(x$bold) &&
      is.null(x$top) && is.null(x$bottom), NA))
    if (plain) {
      r <- rep("", n)
      for (x in u) r[x$pos[1L]] <- x$text
      return(r)
    }
    lapply(u, function(x) {
      a <- list(pos = if (x$pos[1L] == x$pos[2L]) x$pos[1L] else x$pos,
                label = x$text)
      if (!is.null(x$align)) a$align <- x$align
      if (!is.null(x$bold)) a$bold <- x$bold
      b <- list(top = x$top, bottom = x$bottom)
      b <- b[!vapply(b, is.null, NA)]
      if (length(b)) a$border <- do.call(rtf_border, b)
      cc <- do.call(col_cell, a)
      if (!is.null(x$n_depth)) attr(cc, "n_depth") <- x$n_depth
      if (isTRUE(x$n_cut)) attr(cc, "n_cut") <- TRUE
      cc
    })
  })
  do.call(rtf_col_header, rows)
}

# Of two unstyled cells of one header line on the same column the later one
# stands (#1242 for cells over one column).  An earlier cell that spans
# several columns gives up the columns a later cell sits on, from its ends
# (#1250): what is left of it stands over the columns that stay.  A cell that
# would be cut in the middle, or that is styled (align / bold / border), is
# left alone: the line then stops as before.
.plan_header_later_stands <- function(u) {
  styled <- function(x) !is.null(x$align) || !is.null(x$bold) ||
    !is.null(x$top) || !is.null(x$bottom)
  if (length(u) < 2L || any(vapply(u, styled, NA))) return(u)
  keep <- rep(TRUE, length(u))
  for (i in seq_along(u)[-1L]) {
    mine <- u[[i]]$pos[1L]:u[[i]]$pos[2L]
    for (j in seq_len(i - 1L)[keep[seq_len(i - 1L)]]) {
      cols <- u[[j]]$pos[1L]:u[[j]]$pos[2L]
      hit <- intersect(cols, mine)
      if (!length(hit)) next
      rest <- setdiff(cols, hit)
      if (!length(rest)) {
        keep[j] <- FALSE
      } else if (all(diff(rest) == 1L)) {
        u[[j]]$pos <- range(rest)
        # left over one column, it says its number at its key's level
        if (length(rest) == 1L) { u[[j]]$n_depth <- u[[j]]$n_span; u[[j]]$n_cut <- TRUE }
      }
    }
  }
  u[keep]
}

# `.values` is every spread column; a name is itself.  What a page prints
# is read off the page, so the answer holds however many columns the data
# turned out to have.
.plan_col_names <- function(want, page_names, spread) {
  out <- character()
  for (w in want) {
    out <- c(out, if (identical(w, ".values")) intersect(page_names, spread)
                  else intersect(w, page_names))
  }
  unique(out)
}

.plan_col_widths <- function(pages, widths, spread, hidden = character()) {
  skipped <- character()
  shown <- character()
  one <- function(tb) {
    nm <- names(tb$data)
    # a name that is no column of the table is skipped with a warning: one
    # set of widths serves tables whose columns differ (a one-arm and a
    # two-arm study), and a typo is still named.  A hidden column's width
    # is harmless: it is not printed.
    bad <- setdiff(names(widths), c(nm, ".values", hidden))
    if (length(bad)) {
      skipped <<- union(skipped, bad)
      shown <<- union(shown, nm)
    }
    w <- rep(NA_real_, length(nm))
    if (".values" %in% names(widths)) w[nm %in% spread] <- widths[[".values"]]
    own <- intersect(names(widths), nm)
    w[match(own, nm)] <- widths[own]
    if (anyNA(w)) {
      .ard_stop(paste0(
        "The `columns` sheet gives widths, but not for: ",
        paste(sQuote(nm[is.na(w)]), collapse = ", "), ".
",
        "  Give every printed column a width (`.values` covers the value ",
        "columns)."))
    }
    tb$col_rel_width <- w
    tb
  }
  pages <- if (inherits(pages, "rtftable")) one(pages) else {
    pages[] <- lapply(pages, one)
    pages
  }
  if (length(skipped)) {
    warning(paste0(
      "plan_columns(widths = ) names ", paste(sQuote(skipped, FALSE), collapse = ", "),
      ", not a column of the table: skipped.\n",
      "  Its printed columns: ", paste(sQuote(shown, FALSE), collapse = ", "),
      " (`.values` covers the value columns)."), call. = FALSE)
  }
  pages
}

# Widths said twice: relative (`widths`) and absolute (`column_widths_twips`)
.plan_widths_both <- function() {
  .ard_stop(paste0(
    "plan_columns(): `widths` and `column_widths_twips` both set the columns' widths.\n",
    "  Give one: `widths` (relative, by name or in order) or ",
    "`column_widths_twips` (absolute, one a column)."))
}

# The whole point of naming the roles beside the data is that the names can
# be CHECKED there, so a typo blames table_plan() rather than the resolver.
# Only plain strings are checked: a constant (`~ "Worst Post-Baseline"`) and
# a guarded template (`.label %in% x ~ "  {.label}"`) are not column names,
# and `label = NA` says there is no label column at all.
.plan_check_roles <- function(data, roles) {
  if (!is.data.frame(data)) return(data)
  # `label = c(label = c(f1, f2))`: c() names the formulas label1, label2 --
  # a chain of guards written inside a name it cannot keep
  lb <- roles[["label"]]
  if (is.list(lb) && length(lb) > 1L &&
      all(vapply(lb, inherits, logical(1L), what = "formula")) &&
      !is.null(names(lb)) && all(grepl("^[A-Za-z._][A-Za-z0-9._]*[0-9]+$", names(lb))) &&
      length(unique(sub("[0-9]+$", "", names(lb)))) == 1L) {
    .ard_stop(sprintf(paste0(
      "table_plan(label = ): %s is a named list of formulas (%s): c() numbers a name ",
      "it is given around a vector.\n",
      "  Write the chain itself: label = c(is.na(.label) ~ \"Total\", ~ \"{.label}\") ",
      "(its column is \"label\")."),
      sQuote(paste0("c(", sub("[0-9]+$", "", names(lb)[1L]), " = c(...))")),
      paste(names(lb), collapse = ", ")))
  }
  nm <- names(data)
  # Data with no row (an ARD of no record, rtfreporter#1215): a `cols` /
  # `rows` key that is a plain name and no column is made, empty, so that
  # plan_empty() prints its sentence.  A misspelled key is not caught then.
  none <- is.data.frame(data) && nrow(data) == 0L
  for (r in c("cols", "rows", "label", "variable", "stat_name", "stat")) {
    v <- roles[[r]]
    if (is.null(v) || inherits(v, "formula")) next
    v <- if (is.list(v)) v else as.list(v)
    v <- v[vapply(v, is.character, logical(1L))]
    v <- as.character(unlist(v, use.names = FALSE))
    v <- v[!is.na(v) & nzchar(v)]
    # `.stat_group` is plan_stat_groups()'s key, made when the plan runs
    miss <- setdiff(v, c(nm, ".stat_group"))
    if (none && r %in% c("cols", "rows")) {
      plain <- grepl("^[A-Za-z.][A-Za-z0-9._]*$", miss)
      for (m in miss[plain]) data[[m]] <- character()
      nm <- names(data)
      miss <- miss[!plain]
    }
    if (length(miss)) {
      arg <- switch(r, variable = "stat = c(variable",
                    stat_name = "stat = c(name", stat = "stat = c(value", r)
      .ard_stop(sprintf(paste0(
        "table_plan(%s = ): no column %s in the data.\n",
        "  Columns: %s%s\n",
        "  A column you derive has to exist first: dplyr::mutate() ",
        "it before table_plan()."),
        arg, paste(sQuote(miss), collapse = ", "),
        paste(utils::head(nm, 12L), collapse = ", "),
        if (length(nm) > 12L) ", ..." else ""))
    }
  }
  data
}

#' @export
print.table_plan <- function(x, ...) {
  cat("<table_plan>  ",
      switch(x$kind %||% "normalized",
             normalized = "from a normalized frame, ",
             long       = "from a long frame of statistics, ",
             wide       = "from a table, ",
             ""),
      length(x$layers), " layer",
      if (length(x$layers) == 1L) "" else "s",
      "  ->  ",
      if (identical(.plan_reach(x), "pages")) "RTF pages"
      else "table data.frame",
      "\n", sep = "")
  # The roles first: every other verb is read against them.
  for (r in c("cols", "rows", "label")) {
    v <- x$roles[[r]]
    if (is.null(v)) next
    one <- function(i) {
      z <- v[[i]]
      txt <- if (inherits(z, "formula"))
               paste(deparse(z), collapse = " ")
             else shQuote(as.character(z), type = "cmd")
      nm <- names(v)[i] %||% ""
      if (length(nm) && !is.na(nm) && nzchar(nm))
        paste0(nm, " = ", txt) else txt
    }
    txt <- paste(vapply(seq_along(v), one, ""), collapse = ", ")
    if (nchar(txt) > 52L) txt <- paste0(substr(txt, 1L, 49L), "...")
    cat(sprintf("      %-6s %s\n", r, txt))
  }
  if (!length(x$layers)) {
    cat("  (no layers -- add plan_cells() / plan_digits())\n")
    return(invisible(x))
  }
  # In declaration order, because that is the order that decides the result.
  for (i in seq_along(x$layers)) {
    l <- x$layers[[i]]
    what <- paste(names(l$fields), collapse = ", ")
    cat(sprintf("  %2d. %-10s %s\n", i, l$kind, what))
  }
  # What `cols` / `rows` / `label` may name.  Normalising is the cheap
  # half, so this costs a flatten and answers the question that otherwise
  # needs a run.
  # The column names change three times -- normalize_ard() builds them,
  # widen_ard() replaces them, and folding the stub replaces them again
  # -- and different verbs name different ones.  Show every list that is
  # to hand.  Normalising is computed if it has not been; spreading is
  # not, because it is the expensive half.
  say <- function(lbl, d, note) {
    if (is.null(d)) return(invisible(NULL))
    cat("  ", lbl, "\n", sep = "")
    cat(strwrap(paste(setdiff(names(d), c(".overall", ".key_own")), collapse = ", "),
                width = 72, prefix = "      "), sep = "\n")
    if (nzchar(note)) cat("      ", note, "\n", sep = "")
  }
  say("in                -- what cols / rows / label may name:",
      .plan_long(x), "")
  say("after widen       -- for plan_stub / plan_paginate_group / plan_hide:",
      x$cache$table, "")
  say("as printed        -- for plan_cell_style / plan_style / header:",
      x$cache$printed, "")
  if (is.null(x$cache$table)) {
    cat("  after widen       -- not computed yet; run it once and this",
        " print fills in\n", sep = "")
  }
  # What a header cell may say.  The values come from the ARD and the
  # columns from the spread, so neither is visible in the call.
  tk <- tryCatch(.plan_header_tokens(x), error = function(e) NULL)
  if (!is.null(tk) && nrow(tk)) {
    cat("  header tokens     -- what a plan_col_header() cell may ",
        "carry:\n", sep = "")
    w <- max(nchar(tk$token))
    for (i in seq_len(nrow(tk))) {
      cat(sprintf("      %-*s  %s\n", w, tk$token[i], tk$text[i]))
    }
  }
  cat(if (identical(.plan_reach(x), "pages"))
        "  rtf_tables(doc, x) renders it"
      else "  plan_apply(x) returns it",
      ";  plan_apply(x, \"args\") shows the call\n", sep = "")
  invisible(x)
}


# -- the verbs ---------------------------------------------------------------

#' @title Declare the table, one layer at a time
#'
#' @description
#' Each verb adds a layer to an [table_plan()].  **A later layer wins.**
#' It wins argument by argument, and an argument that is a named list or
#' named vector (`widths`, `values`, the digits or template of a key) is
#' replaced as a whole.  Only [plan_levels()], [plan_labels()] and
#' [plan_nest()] merge one key at a time.
#' The roles --- which column goes across, which go down, which carries
#' the row identity --- are said once, on [table_plan()]; these verbs are
#' the things a report really does declare twice.  Their arguments are
#' the ones [widen_ard()] and [as_rtftables()] already take, so the
#' layering is the only new idea.  Nothing runs until the plan is handed
#' to [plan_apply()] or [rtf_tables()].
#'
#' This page is the overview of the verbs, in the order a report is
#' usually written; each has a page of its own.  Every verb takes the plan
#' first, as `.plan`: the pipe passes it by position, and the dot keeps a
#' name in `...` such as `p` (cards' percentage) from being taken for it.
#'
#' **The cells**
#' * [plan_cells()]: the cell templates, how each cell is made from the
#'   statistics.
#' * [plan_digits()]: the decimals (or significant digits) of the open tokens.
#' * [plan_stat_groups()]: one record's statistics split into named groups.
#'
#' **The rows**
#' * [plan_filter()]: drop rows by a condition over their statistics.
#' * [plan_sort()]: the row order, alphabetical or by frequency.
#' * [plan_levels()]: the order of values (and of the analysis variables).
#' * [plan_labels()]: the text values and variables print as.
#' * [plan_nest()]: one variable's rows under one level of another.
#' * [plan_empty()]: what a table with no events says.
#'
#' **More columns**
#' * [plan_total()]: a Total column (or row) from the ARD's overall rows.
#' * [plan_compare()]: columns read from comparison records (a p-value, a
#'   difference).
#'
#' **The layout**
#' * [plan_stub()]: fold the row keys into one row-heading column.
#' * [plan_row_group()]: how a run of rows sharing a value shows.
#' * [plan_blanks()]: where the blank rows go.
#' * [plan_hide()]: columns that do their work without being printed.
#' * [plan_columns()]: widths, decimal alignment and row titles, by name.
#' * [plan_cell_style()]: bold, italic, colour, alignment of cells.
#' * [plan_style()]: the whole table's borders, font and row heights.
#'
#' **The pages**
#' * [plan_paginate_group()]: a page per value of a column.
#' * [plan_paginate_rows()]: the row budget, and what a break may cut.
#' * [plan_paginate_cols()]: column blocks, and how the page axes nest.
#'
#' **The header and the text around the table**
#' * [plan_col_header()]: the column header and the numbers it prints.
#' * [plan_titles()]: the block of titles above the table.
#' * [plan_footnotes()]: the block of footnotes below the table.
#'
#' **The rest**
#' * [plan_listing()]: lay a frame of records out as a listing.
#' * [plan_append()]: another plan's rows under this table's.
#' * [plan_after()]: your own functions, run on the finished pages.
#'
#' @section Where each argument goes:
#' Each verb has **one job**, and its arguments keep the names of the
#' function that does it.  This is what each one hands on.
#'
#' * `plan_cells(..., stats, value, na, notes)`: how a cell is made. Goes to [widen_ard()]: `cells`, `stats`, `value`, `na`, `notes`; a finished table [as_rtftables()]: `na`.
#' * `plan_digits(..., rounding)`: the digits. Goes to the open tokens of the templates; on a finished table [fmt_numeric()].
#' * `plan_levels()`, `plan_labels()`: the order and text of values. Goes to [widen_ard()]: `levels`, `labels`. A named element of `plan_levels()` is a value and its text, as [base::factor()]'s `levels` and `labels` (`plan_levels(SEX = c(F = "Female", M = "Male"))`, `variable = c(AGE = "Age (years)", "SEX")`); `plan_labels()` names without ordering, and wins value by value over a name `plan_levels()` gives.
#' * `plan_total(label, position)`: a Total column from the ARD's overall rows. Goes to [widen_ard()]: those rows as one more value of the column key, and its place in `levels`; the header's `{n}` there is the study total.
#'   `plan_levels(.drop_empty = )` leaves out the levels no record has, before the table is made.
#' * `plan_stat_groups(...)`: the statistics in named groups. Goes to [widen_ard()]: `stat_groups` (the key `.stat_group`).
#' * `plan_filter(..., any, parents, by)`: rows dropped by a condition over the record. Goes to [widen_ard()]: `filter`.
#' * `plan_compare(..., by, position)`: columns read from comparison records (a test's p-value, a difference and its CI). Goes to [widen_ard()]: `compare`.
#' * `plan_sort(..., stat, keep)`: the row order. Goes to [widen_ard()]: `sort`, `sort_stat`; a finished table [as_rtftables()]: `sort_by`, `sort_desc` from `-name`.
#' * `plan_stub(vars, name, indent, group_summary, before)`: the row headings. Goes to [stub_cols()]: `vars`, `label`, `indent`, `group_summary`.
#' * `plan_cell_style(cols, header, where, bold, italic, align, color, background, border, underline, indent_twips, row)`: how cells look. Goes to [style_header()] (`row` with it), [style_cols()] (on the header, `color` and `background` as `header_color` and `header_background`), or [rtftable()]'s `cell_styles` for a condition.
#' * `plan_paginate_group(col, keep, heading, heading_at)`: a page per value. Goes to [as_rtftables()]: `split = "by_value"`, `group_col`; `keep = FALSE` adds it to `drop_cols`; `heading` names each page from a template (`{value}`, `{n}`), the name `rtf_tables(auto_section = TRUE)` prints; `heading_at` says where it prints (`"section"`, `"title"`, `"none"`): the default of `rtf_tables(auto_section = , auto_title = )`.
#' * `plan_row_group(mode, collapse, group_col)`: groups down the body. Goes to [as_rtftables()]: `group_by`, `collapse_repeats`, `group_col` (a finished table).
#' * `plan_hide(...)`: columns not printed. Goes to [as_rtftables()]: `drop_cols`.
#' * `plan_empty(text, when, position, footnote, border_top, align)`: a table of no events: one row saying so (`"No subjects met the criteria."`), and a footnote, only when the table has no row or its overall row is 0.
#' * `plan_blanks(where, first, last, counted)`: blank rows. Goes to [as_rtftables()]: `blank_rows`, `blank_row_first`, `blank_row_end`, `count_blank_rows`; a listing's `where = "records"` / `"none"` is [listing_spec()]'s `blank_row = TRUE` / `FALSE`.
#' * `plan_paginate_rows(max_rows, split, break_before, min_group_rows, cont_label, page_by, heading, heading_at, na_label)`: the row budget, inside the BY pages. Goes to [as_rtftables()]: `max_rows`, `split`, `split_rows`, `min_group_rows`, `cont_label`, `page_by`; `heading` and `heading_at` name each BY page, and say where the name prints, as `plan_paginate_group()`'s do; `na_label` is the text a blank BY value prints as.
#' * `plan_paginate_cols(at, cut_by, every, keep, col_header, fit, allow_span_break, order)`: column blocks. Goes to [paginate_cols()], whose arguments have the same names.
#' * `plan_style(border, ..., border_header, ..., header_bold, ..., table_width_twips, ...)`: the whole table. Goes to [rtftable()] / [as_rtftables()] by the same names; `border_*` and the default look (`header_align`, `header_bold`, `header_italic`, `align`, `bold`, `italic`, `underline`) via [rtf_table_style()]; `border` with `border_*` is the preset with each zone merged on, as [style_zone()].
#' * `plan_columns(widths, decimal, row_title, auto_width, sep, cell_format, column_widths_twips)`: the columns. Goes to [rtftable()]: `col_rel_width`, `row_title`, `column_widths_twips`; [set_decimal_split()]: `cols`; [as_rtftables()]: `auto_width`, `cell_format`; [widen_ard()]: `sep`.
#' * `plan_col_header(header, values, header_sep, col_header_align, lines, span)`: the column header. Goes to [set_col_header()]: the header (or `lines`, the header a row at a time) and a data frame of `values`; a population fills its `{n}` tokens; [as_rtftables()]: `header_sep`; [rtftable()]: `col_header_align`.
#' * `plan_listing(..., type, sep, spacer, spacer_rel_width, layout, wrap, align, record)`: a listing. Goes to [listing_spec()], the same names.
#' * `plan_titles()`, `plan_footnotes()`: the blocks above and below. Goes to [rtf_titles()], [rtf_footnotes()].
#' * `plan_after(...)`: anything else. Goes to your functions of the pages.
#'
#' `plan_columns()` declares the columns **of this table** --- widths,
#' alignment, the key separator --- and is not [rtf_columns()], which
#' addresses the columns of finished pages by their printed names.
#'
#' @section Two kinds of names:
#' `plan_levels()`, `plan_labels()`, `plan_filter()`, `plan_nest()`,
#' `plan_stat_groups()` and `plan_compare()` read the normalized ARD's
#' columns (`variable`, the keys as the ARD names them); `plan_hide()`,
#' `plan_paginate_group(col = )`, `plan_row_group()`, `plan_cell_style()`,
#' `plan_columns()` and `plan_col_header()` read the finished table's
#' columns (the names `table_plan(rows = )` gave, `row_label`, the arms).
#'
#' The styles `plan_cell_style()` declares run on the pages in the order
#' written (after the header and the decimal alignment, before any
#' `plan_after()` step).  Its `cols` may be column names, and `.values`
#' stands for every value column, so a reordered table keeps them.
#'
#' @examples
#' # Invented summary statistics of two arms, one row a statistic
#' st <- data.frame(
#'   ARM       = rep(c("Placebo", "Active"), each = 4),
#'   variable  = rep(c("AGE", "AGE", "SEX", "SEX"), 2),
#'   .label    = rep(c(NA, NA, "F", "M"), 2),
#'   .kind     = rep(c("continuous", "continuous", "categorical",
#'                     "categorical"), 2),
#'   stat_name = rep(c("mean", "sd", "n", "n"), 2),
#'   stat      = c(61.2, 9.81, 12, 8, 63.5, 10.2, 9, 11))
#'
#' # The roles once, then one verb a declaration; plan_apply() runs it
#' pages <- table_plan(st, cols = "ARM", rows = c(group = "variable")) |>
#'   plan_cells(continuous  = c("Mean (SD)" = "{mean:.1f} ({sd:.2f})"),
#'              categorical = "{n}") |>
#'   plan_labels(AGE = "Age (years)", SEX = "Sex") |>
#'   plan_stub(name = "Characteristic") |>
#'   plan_col_header(rtf_col_header(c("Characteristic", "{col}"))) |>
#'   plan_titles("Table 14.1.1", "Demographics") |>
#'   plan_apply()
#' pages[[1]]
#'
#' @name plan_verbs
#' @seealso [table_plan()], [plan_apply()], [plan_layers()]
NULL

# The order values appear in, and the text they appear as.  These are the
# two declarations a report really does make twice -- one order for
# everything, then one variable's own -- so they are layers, merged one
# KEY at a time: a later plan_levels() adds a variable without restating
# the rest.  The roles are said once, on table_plan(); these are not roles.
#' Order the values of a key, and the analysis variables
#'
#' `plan_levels()` says the order the values of a column or analysis
#' variable appear in --- the arms across the top, the categories of SEX
#' down the side, or the blocks of rows themselves --- and may give each
#' value its text on the way.  It is a layer like every verb after
#' [table_plan()]: it merges one key at a time, so a later call adds a
#' variable without restating the rest.  Values left out follow in the
#' data's order.  On a records plan (`table_plan(value = )`) a value named
#' for a column key that no record has is an empty column in its place, said
#' in one message (a misspelt value shows there); a row key's, a page's
#' included, makes no row and no page.
#'
#' @param .plan A [table_plan()].
#' @param ... One entry per column or analysis variable, named by it; the
#'   value is the order.  An order may name its values' text, as
#'   [base::factor()]'s `levels` and `labels` do:
#'   \describe{
#'     \item{`<key> = c("M", "F")`}{the order of a key's values (`ARM`,
#'       `SEX`, a value of `table_plan(cols = )` or `rows = `).}
#'     \item{`<key> = c(F = "Female", M = "Male")`}{the order F, M, and
#'       the text each prints as; an element without a name is the value
#'       as it is.}
#'     \item{`variable = c("AGE", "SEX")`}{the order of the analysis
#'       variables (the blocks of rows); a named element also gives the
#'       block's heading, `variable = c(AGE = "Age (years)", "SEX")`.}
#'   }
#'   A single unnamed argument that is itself a named list or vector is
#'   taken as the whole map.  [plan_labels()] names values without
#'   ordering them, and wins value by value over a text given here.
#' @param .drop_empty Variables whose levels **no record has** are not
#'   shown: a level whose `n` is 0 (or missing) in every column, as an ARD
#'   made with a code list's full set of levels has (a factor's unused
#'   level, counted 0).  `NULL` (default): every level the data has is
#'   shown.  A level that some column counts stays; a variable summarised
#'   without `n` is untouched.  Several calls add up.
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb; [plan_labels()] for text without
#'   order.
#' @examples
#' # Invented counts, one row a statistic: SEX has an "Unknown" level
#' # that no subject has.
#' st <- data.frame(
#'   ARM       = rep(c("Active", "Placebo"), each = 4),
#'   variable  = rep(c("AGE", "SEX", "SEX", "SEX"), 2),
#'   .label    = rep(c(NA, "F", "M", "U"), 2),
#'   .kind     = rep(c("continuous", "categorical", "categorical",
#'                     "categorical"), 2),
#'   stat_name = rep(c("mean", "n", "n", "n"), 2),
#'   stat      = c(63.5, 9, 11, 0, 61.2, 12, 8, 0))
#' p <- table_plan(st, cols = "ARM", rows = c(group = "variable")) |>
#'   plan_cells(continuous = c(Mean = "{mean:.1f}"), categorical = "{n}")
#'
#' # Minimal: males first
#' p |> plan_levels(SEX = c("M", "F", "U")) |> plan_apply("table")
#'
#' # Placebo on the left, the SEX block first with its heading, each sex
#' # spelled out, and the empty "Unknown" row dropped
#' p |>
#'   plan_levels(ARM = c("Placebo", "Active"),
#'               variable = c(SEX = "Sex", AGE = "Age (years)"),
#'               SEX = c(F = "Female", M = "Male", U = "Unknown"),
#'               .drop_empty = "SEX") |>
#'   plan_apply("table")
#'
#' # A records plan: the visits of the code list, "Week 2" an empty column
#' recs <- data.frame(USUBJID = c("01", "02", "01", "02"),
#'                    VISIT = c("Week 1", "Week 1", "Week 4", "Week 4"),
#'                    AVAL = c(5.1, 6.2, 5.3, 6.4))
#' table_plan(recs, cols = "VISIT", rows = list(subject = ~ "{USUBJID}"),
#'            value = "AVAL") |>
#'   plan_cells(default = "{value}") |>
#'   plan_levels(VISIT = c("Week 1", "Week 2", "Week 4")) |>
#'   plan_apply("table")
#' @export
plan_levels <- function(.plan, ..., .drop_empty = NULL) {
  v <- if (...length()) .plan_map(list(...), "plan_levels")
  if (!is.null(.drop_empty) &&
      (!is.character(.drop_empty) || anyNA(.drop_empty))) {
    .ard_stop("plan_levels(.drop_empty = ) takes variable names.")
  }
  .plan_layer(.plan, "levels",
              c(if (!is.null(v)) list(levels = v),
                if (!is.null(.drop_empty)) list(drop_empty = .drop_empty)))
}

#' Give values and variables the text they print as
#'
#' `plan_labels()` says the text a value, a column or an analysis variable
#' prints as, without changing the order ([plan_levels()] does that).
#' Write the plan with the data's own codes and rename at the end: one
#' entry per key, merged one key at a time, so a later call relabels one
#' variable and leaves the others.  It is read when the table is made, so
#' it can come anywhere in the pipe after [table_plan()].
#'
#' @param .plan A [table_plan()].
#' @param ... One entry per value, column or analysis variable, named by
#'   it.  The shape of the value says which:
#'   \describe{
#'     \item{`<value> = "text"`}{one text: that value's text wherever it
#'       appears.  An analysis variable's name is a value too, so
#'       `AGE = "Age (years)"` is the heading of AGE's block of rows.}
#'     \item{`<key> = c(code = "text", ...)`}{a named vector: a dictionary
#'       for that key only --- a column key (`ARM = c(Active = "Drug X 10
#'       mg")`) or an analysis variable's levels (`SEX = c(F = "Female", M
#'       = "Male")`).  Its entry under the variable's own name is the
#'       variable's heading: `SEX = c(SEX = "Sex", F = "Female")`.  So the
#'       same code can mean two things on two axes: a shift table's `"0"`
#'       is `"Grade 0"` down the side and `"Baseline 0"` across the top.}
#'   }
#'   A value may be named by itself or by the text a [plan_levels()] order
#'   gave it; this text wins over that one.  A later call replaces an
#'   entry of the same name whole.  A single unnamed argument that is
#'   itself a named vector is taken as the whole map:
#'   `plan_labels(study_labels)`.  An entry for a value, column or variable
#'   the table does not have is not used, so one study-wide map serves
#'   every table.  Each entry is text (`""` prints an empty text); an
#'   entry that is `NA`, `NULL`, a number, a factor, `character(0)`, two
#'   texts without names or a dictionary with an `NA` or an unnamed text
#'   stops.
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb.
#' @examples
#' st <- data.frame(
#'   ARM       = rep(c("Placebo", "Active"), each = 3),
#'   variable  = rep(c("AGE", "SEX", "SEX"), 2),
#'   .label    = rep(c(NA, "F", "M"), 2),
#'   .kind     = rep(c("continuous", "categorical", "categorical"), 2),
#'   stat_name = rep(c("mean", "n", "n"), 2),
#'   stat      = c(61.2, 12, 8, 63.5, 9, 11))
#' p <- table_plan(st, cols = "ARM", rows = c(group = "variable")) |>
#'   plan_cells(continuous = c(Mean = "{mean:.1f}"), categorical = "{n}")
#'
#' # Minimal: the headings of the two blocks
#' p |> plan_labels(AGE = "Age (years)", SEX = "Sex") |> plan_apply("table")
#'
#' # The study keeps its labels in one vector.  This table also spells
#' # out the sexes and names the active arm's dose; AGE keeps the study's
#' study_labels <- c(AGE = "Age (years)", SEX = "Sex")
#' p |>
#'   plan_labels(study_labels) |>
#'   plan_labels(SEX = c(SEX = "Sex, n", F = "Female", M = "Male"),
#'               ARM = c(Active = "Drug X 10 mg")) |>
#'   plan_apply("table")
#' @export
plan_labels <- function(.plan, ...) {
  v <- .plan_map(list(...), "plan_labels")
  # Each entry is text: an NA stopped with a base-R message when the table
  # was made, a factor printed its integer code, a number named a heading
  # but no value, and an unnamed vector of two was dropped without a word.
  for (k in names(v)) {
    x <- v[[k]]
    nm <- names(x)
    ok <- is.character(x) && length(x) >= 1L && !anyNA(x) &&
      (length(x) == 1L ||
         (!is.null(nm) && !anyNA(nm) && all(nzchar(nm))))
    if (!ok) {
      .ard_stop(sprintf(paste0(
        "plan_labels(%s = ) is one text, or texts named by code: ",
        "c(F = \"Female\", M = \"Male\")."), k))
    }
  }
  .plan_layer(.plan, "labels", list(labels = v))
}

# One entry per key -- written out, or handed over whole.  A study that
# keeps its labels in a named vector should not have to take it apart
# to declare it, so a single unnamed argument that is itself named IS
# the map.
.plan_map <- function(v, verb) {
  if (length(v) == 1L && is.null(names(v)) &&
      length(v[[1L]]) && !is.null(names(v[[1L]]))) {
    v <- as.list(v[[1L]])
  }
  .plan_named(v, verb)
  v
}

# Every entry is keyed, because an unnamed one could never be matched.
.plan_named <- function(v, verb) {
  if (!length(v)) return(invisible(TRUE))
  nm <- names(v)
  if (is.null(nm) || any(is.na(nm)) || !all(nzchar(nm))) {
    .ard_stop(paste0(
      verb, "(): every entry is named by the column or variable it ",
      "applies to,\n  and an unnamed one could never be matched: ",
      verb, "(AGEGR1 = c(\"<65\", \"65-74\"))."))
  }
  invisible(TRUE)
}

# `...` is captured as-is: the values are templates, and a template may be a
# formula carrying its own environment, so nothing is evaluated or coerced.
.plan_keyed <- function(plan, kind, dots) {
  nms <- names(dots) %||% rep("", length(dots))
  if (any(!nzchar(nms))) {
    if (sum(!nzchar(nms)) > 1L) {
      .ard_stop(paste0("Give at most one unnamed value (the plan-wide ",
                       "default); name the rest."))
    }
    nms[!nzchar(nms)] <- "default"
  }
  names(dots) <- nms
  # Last wins ACROSS layers, which is the rule.  Twice in ONE call is not a
  # layering, it is a typo: `list(a = x, a = y)` silently keeps the first.
  if (anyDuplicated(nms)) {
    .ard_stop(paste0(
      "the same key is given twice in one call: ",
      paste(sQuote(unique(nms[duplicated(nms)])), collapse = ", "), ".\n",
      "  A later LAYER wins, so make it a second call if that is what you ",
      "meant."))
  }
  .plan_layer(plan, kind, dots)
}

# The widen_ard() settings that say how a cell is made -- a template per
# cell or a row per statistic, which column a `{x}` reads, what an unfilled
# cell prints, and whether the statistics no template used are reported --
# are the cells' own, so they are declared here and not on table_plan(),
# which takes the roles and nothing else.  Declared on the plan, they hold
# however the plan is run: plan_apply(), rtf_tables(doc, plan).
#' Say how each cell is made from the statistics
#'
#' `plan_cells()` gives the **cell templates**: the text a cell prints,
#' written with the statistics' names in braces (`"{mean} ({sd})"`,
#' `"{n} ({p:%})"`).  It is usually the first verb after [table_plan()],
#' since it decides what the rows of a block are; [plan_digits()] then
#' fills in the decimals the templates leave open.  It also takes the
#' settings of how cells are made --- a row per statistic instead of a
#' template, which number a token reads, what an empty cell prints --- as
#' [widen_ard()] takes them.
#'
#' @param .plan A [table_plan()].  The pipe passes it by position; the dot
#'   keeps a name in `...` such as `p` (cards' percentage) from being taken
#'   for it.
#' @param ... The templates, as `widen_ard(cells = )` takes them: one bare
#'   entry for every cell, or entries named by what they apply to.  Each
#'   entry is a template, a named vector of templates (one row each, the
#'   names the rows' labels), guards (`c(n == 0 ~ "0", "{n} ({p})")`) or
#'   [cell_rows()].  The names, from the most specific:
#'   \describe{
#'     \item{`<variable>`}{an analysis variable, `AGE = "{mean} ({sd})"`.}
#'     \item{`<stat group>`}{a group of [plan_stat_groups()], `orr_ci =
#'       cell_rows(...)`.}
#'     \item{`<context>`}{an ARD context, `tabulate = "{n}"`.}
#'     \item{`continuous`, `categorical`}{a kind of variable.}
#'     \item{`default`}{everything else (the unnamed entry).}
#'   }
#'   In a table of [plan_stat_groups()], a record of a split variable
#'   (`.variables`) takes its variable's entry, else its **group's**,
#'   before its context or kind; a record that went whole to `.others`
#'   takes its variable's, then its context's or kind's, its group's only
#'   after them.  The names of the arguments after `...` are reserved: a
#'   variable called `stats`, `value`, `na` or `notes` cannot be keyed
#'   here; name it otherwise in the ARD.
#'
#'   A later call replaces a key's entry as a whole, a named vector of
#'   templates too: its rows are not merged with the earlier call's.
#'
#'   An unnamed vector of several templates, `c("{n} ({p})", "{n}")`, is
#'   one row: the first template whose statistics the record has wins, as
#'   with guards.  A template with no token prints as written, so a
#'   constant cell is text (`"-"`, and `""` an empty cell).  A list
#'   holds the same things (`list(n = "{N}", Mean = "{mean}")` is the
#'   named vector).  Anything else --- `NULL`, `NA`, a number, `TRUE`, a
#'   factor, `character(0)`, a template that is `NA` --- stops at the verb,
#'   naming the key.
#' @param stats `"cells"` (default) fills a template per cell; `"rows"`
#'   makes each statistic a row of its own (no template).
#' @param value With `stats = "rows"`: the raw number (`"stat"`) or cards'
#'   formatted text (`"stat_fmt"`) in each row.  With templates an open
#'   `{x}` takes `stat_fmt` when the ARD has it and `stat` otherwise, and
#'   `{x:stat_fmt}` / `{x:.1f}` say so per token.
#' @param na What fills a cell no template could (a statistic the ARD does
#'   not have).  On a plan of a table that is already built (no
#'   statistics), `na` alone is taken: [as_rtftables()]'s `na`, what a
#'   missing value prints as.
#' @param notes `FALSE` stops the message listing the statistics no
#'   template used; `TRUE` (or `NULL`, the default) reports them.
#'
#' @return The plan, with one more layer.  The settings hold however the
#'   plan is run, by [plan_apply()] or by `rtf_tables(doc, plan)`.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb; [widen_ard()] for the template
#'   language.
#' @examples
#' # Invented summary statistics, one row a statistic (no cards needed)
#' st <- data.frame(
#'   ARM       = rep(c("Placebo", "Active"), each = 7),
#'   variable  = rep(c("AGE", "AGE", "AGE", "SEX", "SEX", "SEX", "SEX"), 2),
#'   .label    = rep(c(NA, NA, NA, "F", "F", "M", "M"), 2),
#'   .kind     = rep(c(rep("continuous", 3), rep("categorical", 4)), 2),
#'   stat_name = rep(c("mean", "sd", "median", "n", "p", "n", "p"), 2),
#'   stat      = c(61.2, 9.81, 60, 12, 0.6, 8, 0.4,
#'                 63.5, 10.2, NA, 20, 1, 0, 0))
#' p <- table_plan(st, cols = "ARM", rows = c(group = "variable"))
#'
#' # Minimal: one template per kind, the digits written in the template;
#' # the name of a continuous template is its row's label
#' p |>
#'   plan_cells(continuous  = c("Mean (SD)" = "{mean:.1f} ({sd:.2f})"),
#'              categorical = "{n} ({p:.1f%})", notes = FALSE) |>
#'   plan_apply("table")
#'
#' # A demographics block: AGE as two named rows, a zero count printed
#' # as "0" rather than "0 (0.0)", and a median the ARD lacks as "-"
#' p |>
#'   plan_cells(continuous  = c("Mean (SD)" = "{mean:.1f} ({sd:.2f})",
#'                              "Median"    = "{median:.1f}"),
#'              categorical = c(n == 0 ~ "0", "{n} ({p:.1f%})"),
#'              na = "-") |>
#'   plan_apply("table")
#' @export
plan_cells <- function(.plan, ..., stats = NULL, value = NULL, na = NULL,
                       notes = NULL) {
  if (!inherits(.plan, "table_plan")) {
    .ard_stop("Expected a table_plan; pipe from table_plan(ard).")
  }
  # the templates are a layer only when there are some: `plan_cells(notes =
  # FALSE)` alone says nothing about them
  dots <- list(...)
  nms <- names(dots) %||% rep("", length(dots))
  for (i in seq_along(dots)) {
    .plan_check_cell_rule(dots[[i]], "plan_cells", nms[i])
  }
  p <- if (length(dots)) .plan_keyed(.plan, "cells", dots) else .plan
  opts <- list(stats = stats, value = value, na = na, notes = notes)
  if (all(vapply(opts, is.null, logical(1L)))) return(p)
  if (!is.null(stats)) stats <- match.arg(stats, c("cells", "rows"))
  if (!is.null(value)) value <- match.arg(value, c("stat", "stat_fmt"))
  if (!is.null(notes) && !(is.logical(notes) && length(notes) == 1L && !is.na(notes))) {
    .ard_stop("plan_cells(notes = ) is TRUE (report the statistics no template used) or FALSE.")
  }
  .plan_layer(p, "cell_options",
              list(stats = stats, value = value, na = na, notes = notes))
}

# One cell rule, checked at the verb (#866): what plan_cells() takes for a
# key and plan_compare() for a column.  Before, NA, a number, TRUE or
# character(0) went through as.character() at plan_apply() and came out as
# an empty column or a constant nobody wrote.  The shapes are those of
# .ard_cell_entry(): a template vector (unnamed: a fallback chain; named:
# one row each), one guard, a list of templates and guards (unnamed: a
# chain; named: one row each, every value a chain), or cell_rows().  For
# plan_compare() a named list is a map by context / kind / default whose
# values are whole entries (.ard_lookup_cells()).  A number is not a
# constant cell: a constant is written as text, `"-"`.
.plan_check_cell_rule <- function(x, verb, key) {
  one <- function(e) {
    inherits(e, "formula") || (is.character(e) && length(e) == 1L && !is.na(e))
  }
  chain <- function(e) {
    if (inherits(e, "formula")) return(TRUE)
    if (is.character(e)) return(length(e) > 0L && !anyNA(e))
    if (is.list(e) && !is.object(e)) {
      return(length(e) > 0L && all(vapply(e, one, NA)))
    }
    FALSE
  }
  named <- function(e) any(nzchar(names(e) %||% ""))
  ok <- function(e, map) {
    if (inherits(e, "cell_rows")) return(all(vapply(unclass(e), chain, NA)))
    if (is.list(e) && !is.object(e) && named(e)) {
      return(all(vapply(e, if (map) function(z) ok(z, FALSE) else chain, NA)))
    }
    chain(e)
  }
  if (ok(x, identical(verb, "plan_compare"))) return(invisible(NULL))
  # what was given, said in the words of the help; `nested` is set when the
  # fault is a list or a vector standing as one element of a chain
  nested <- FALSE
  what <- function(e, map = FALSE) {
    if (is.null(e)) return("NULL")
    if (inherits(e, "formula")) return("a guard")
    if (is.factor(e)) return("a factor")
    if (is.object(e) && !inherits(e, "cell_rows")) {
      return(paste("an object of class", class(e)[1L]))
    }
    if (!length(e)) return(if (is.list(e)) "an empty list" else "a zero-length vector")
    if (is.atomic(e) && all(is.na(e))) return("NA")
    if (is.character(e)) return("a template that is NA")
    if (is.logical(e)) return("TRUE or FALSE")
    if (is.numeric(e)) return("a number")
    if (is.list(e)) {
      # the element ok() refused, by the same rule
      fine <- if (inherits(e, "cell_rows")) chain
              else if (!named(e)) one
              else if (map) function(z) ok(z, FALSE)
              else chain
      bad <- Filter(function(z) !fine(z), unclass(e))
      # nothing wrong inside: it is the list itself that may not be here
      # (a row of plan_cells() that is a cell_rows() or a named list)
      if (!length(bad)) {
        return(if (inherits(e, "cell_rows")) "a cell_rows()" else "a named list")
      }
      bad <- bad[[1L]]
      # a list or a vector of templates inside a chain (#1129): said as
      # such, by type and length alone, not by describing what is inside
      inner <- if (is.list(bad) && !is.object(bad)) {
        nested <<- TRUE
        if (length(bad)) "a list" else "an empty list"
      } else if (is.character(bad) && length(bad) > 1L && !anyNA(bad)) {
        nested <<- TRUE
        "a vector of templates"
      } else what(bad)
      return(sprintf("%s with %s in it",
                     if (inherits(e, "cell_rows")) "a cell_rows()" else "a list",
                     inner))
    }
    paste("an object of class", class(e)[1L])
  }
  arg <- if (nzchar(key)) sprintf("%s(%s = )", verb, key)
         else sprintf("%s(<the unnamed entry>)", verb)
  shapes <- if (identical(verb, "plan_compare")) {
    "a template, guards, a map by context or cell_rows()"
  } else {
    "a template, a named vector of templates, guards or cell_rows()"
  }
  given <- what(x, identical(verb, "plan_compare"))
  .ard_stop(sprintf("%s is %s, not %s.\n", arg, shapes, given),
            if (nested) paste0("  ", .ard_chain_hint, "\n"),
            "  A constant cell is written as text: \"-\".")
}

# `round` used to be a verb of its own, and it never earned one: the whole
# run takes ONE rounding family, so it is a setting of the digits rather
# than a layer beside them.
#' Set the digits of the numbers in the cells
#'
#' `plan_digits()` gives the decimals (or significant digits) the open
#' tokens of the [plan_cells()] templates take --- `{mean}`, `{p:%}`, as
#' opposed to `{mean:.2f}`, which already says.  It is the verb a study
#' writes twice: a house rule for every table, then one variable's own.  A
#' later layer wins key by key, and a statistic the narrower entry says
#' nothing about falls through to the wider one.  On a plan of a finished
#' table it formats the numbers themselves, with [fmt_numeric()].
#'
#' @param .plan A [table_plan()].
#' @param ... The digits, keyed as [plan_cells()]' templates are (an
#'   analysis variable, a stat group, a context, `continuous` /
#'   `categorical`, or one unnamed entry for every cell).  Each value is:
#'   \describe{
#'     \item{one number}{the decimals of every open token in that entry,
#'       `plan_digits(1)`, `plan_digits(AGE = 0)`.}
#'     \item{a vector named by statistic}{each statistic its own,
#'       `continuous = c(mean = 1, sd = 2, median = 1)`.}
#'     \item{`"4s"`}{4 **significant** digits instead of decimals, as the
#'       token grammar's `{mean:.4s}`; it may be mixed in a named vector,
#'       `c(mean = "4s", n = 0)`.}
#'   }
#'   A key may also be a **row key** (a column of the long frame, such as
#'   `PARAMCD`), its digits given **value by value**: one of the values above
#'   for each, `PARAMCD = c(ALT = 1, BILI = 3)` or `PARAMCD = list(ALT =
#'   c(mean = 1, sd = 2), BILI = 3)` --- a define's `SignificantDigits` one
#'   parameter at a time.  The rows carrying that value take them after the
#'   analysis variable's own and before the context's, the kind's and the
#'   default; a value the rows do not carry is ignored, so one map can serve
#'   every table.
#'   On a **finished table** (a source that is already the table, or
#'   `plan_cells(stats = "rows")`) a key that names a **column** formats
#'   that column, and `.rows` formats the value columns by the text of the
#'   label column: `plan_digits(.rows = c(N = 0, Mean = 1, SD = "3s"))`.
#'   A key that reaches neither a variable nor a column is an error.
#'
#'   A number of decimals is one whole number, 0 or more; a significant
#'   count is `"<n>s"` with `n` 1 or more (`"0s"` is an error).  A vector of
#'   more than one value is named (by statistic, or by value for a row key).
#'   Anything else --- `1.5`, `-1`, `Inf`, `NA`, `TRUE`, `"2"` on its own,
#'   `"x"`, `c(1, 2)` unnamed, a zero-length vector --- stops at the verb,
#'   naming the key.  (A whole number as text, `"0"`, is read as decimals
#'   inside a named vector, as `c(mean = "4s", n = 0)` makes it.)
#'
#'   A later call replaces a key's entry as a whole: `AGE = c(mean = 1, sd =
#'   2)` followed by `AGE = c(mean = 0)` leaves `mean` only for `AGE`, and
#'   its `sd` then takes the next wider key's digits.
#' @param rounding The tie-breaking family for the run, as
#'   `widen_ard(rounding = )` takes it.  Last wins.  A study sets the rule
#'   once with `options(rtfreporter.rounding = )`; give it here only for a
#'   table that departs from it.
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb.
#' @examples
#' st <- data.frame(
#'   ARM       = rep(c("Placebo", "Active"), each = 6),
#'   variable  = rep(c("AGE", "AGE", "WEIGHT", "WEIGHT", "SEX", "SEX"), 2),
#'   .label    = rep(c(NA, NA, NA, NA, "F", "M"), 2),
#'   .kind     = rep(c(rep("continuous", 4), rep("categorical", 2)), 2),
#'   stat_name = rep(c("mean", "sd", "mean", "sd", "n", "n"), 2),
#'   stat      = c(61.24, 9.812, 72.456, 12.345, 12, 8,
#'                 63.51, 10.218, 70.12, 11.874, 9, 11))
#' p <- table_plan(st, cols = "ARM", rows = c(group = "variable")) |>
#'   plan_cells(continuous = c("Mean (SD)" = "{mean} ({sd})"),
#'              categorical = "{n}")
#'
#' # Minimal: one decimal for every open token (the counts too)
#' p |> plan_digits(1) |> plan_apply("table")
#'
#' # The house rule (SD one more than the mean, counts whole), then
#' # WEIGHT, measured more finely, one more again
#' p |>
#'   plan_digits(continuous = c(mean = 1, sd = 2), categorical = c(n = 0)) |>
#'   plan_digits(WEIGHT = c(mean = 2, sd = 3)) |>
#'   plan_apply("table")
#'
#' # A lab table: the digits by parameter, as a define gives them
#' lb <- data.frame(
#'   ARM = rep(c("Placebo", "Active"), each = 4),
#'   PARAMCD = rep(rep(c("ALT", "BILI"), each = 2), 2),
#'   variable = "AVAL", .label = NA, .kind = "continuous",
#'   stat_name = rep(c("mean", "sd"), 4),
#'   stat = c(31.234, 4.102, 0.612, 0.1234, 33.111, 5.303, 0.707, 0.1515))
#' table_plan(lb, cols = "ARM", rows = c(param = "PARAMCD")) |>
#'   plan_cells(continuous = c("Mean (SD)" = "{mean} ({sd})")) |>
#'   plan_digits(PARAMCD = list(ALT = c(mean = 1, sd = 2), BILI = c(mean = 3, sd = 4))) |>
#'   plan_apply("table")
#' @export
plan_digits <- function(.plan, ..., rounding = NULL) {
  d <- list(...)
  .check_plan_digits(d)
  p <- if (length(d) || is.null(rounding)) .plan_keyed(.plan, "digits", d)
       else .plan
  if (is.null(rounding)) p
  else .plan_layer(p, "round", list(rounding = rounding))
}

# plan_digits()' values, checked at the verb (#852): each key's value is a
# digit, a vector of digits named by statistic, or -- for a row key -- a
# named list of those by value.  A digit is one whole number of decimals,
# 0 or more, or "<n>s" (n >= 1 significant digits).  A string that is a whole
# number ("0") is a decimals entry only inside a named vector, where c()
# turns c(mean = "4s", n = 0) into text; on its own it is refused.
.check_plan_digits <- function(d) {
  nms <- names(d) %||% rep("", length(d))
  bad <- function(k, what = NULL) {
    key <- if (nzchar(k)) sprintf("`%s`", k) else "the unnamed value"
    .ard_stop(sprintf(paste0(
      "plan_digits(): %s must be a whole number of decimals (0 or more) ",
      "or \"<n>s\" (n >= 1 significant digits), or a vector of them named ",
      "by statistic%s."), key,
      if (is.null(what)) "" else paste0("; got ", what)))
  }
  is_sig <- function(v) grepl("^[1-9][0-9]*s$", v)
  ok_atomic <- function(v) {
    if (length(v) == 0L || is.factor(v)) return(FALSE)
    named <- !is.null(names(v)) && all(nzchar(names(v)) & !is.na(names(v)))
    if (length(v) > 1L && !named) return(FALSE)
    if (is.numeric(v)) {
      return(all(!is.na(v) & is.finite(v) & v >= 0 & v == trunc(v)))
    }
    if (is.character(v)) {
      if (anyNA(v)) return(FALSE)
      if (!named) return(all(is_sig(v)))
      return(all(is_sig(v) | grepl("^[0-9]+$", v)))
    }
    FALSE
  }
  show <- function(v) {
    if (is.list(v)) return("a list")
    if (length(v) == 0L) return(sprintf("%s(0)", class(v)[1L]))
    f <- if (is.character(v)) paste0("\"", v, "\"") else format(v)
    s <- paste(utils::head(f, 3L), collapse = ", ")
    if (length(v) > 1L) s <- sprintf("c(%s%s)", s, if (length(v) > 3L) ", ..." else "")
    s
  }
  for (i in seq_along(d)) {
    v <- d[[i]]; k <- nms[i]
    if (is.null(v)) next
    if (is.list(v)) {
      ln <- names(v)
      if (length(v) == 0L || is.null(ln) || !all(nzchar(ln) & !is.na(ln)) ||
          !all(vapply(v, function(e) !is.list(e) && ok_atomic(e), logical(1L)))) {
        bad(k, "a list that is not of digits named by value or statistic")
      }
    } else if (!ok_atomic(v)) {
      bad(k, show(v))
    }
  }
  invisible(d)
}


# -- the display half --------------------------------------------------------
#
#  Everything above turns an ARD into a table data.frame.  These five turn
#  that into RTF pages, and they are declarations for the same reason: the
#  column header has to agree with the columns, and the denominators in it
#  have to agree with the percentages underneath.  Resolving them together
#  is the only way that agreement is structural rather than remembered.
#
#  Each verb carries the arguments of the function it stands for, unchanged,
#  and `plan_apply(stage = "pages")` calls them in the order a report is
#  built:
#
#      (dplyr)        a derived column or a filter is written before
#                     table_plan(), in the same sentence
#      plan_digits()  fmt_numeric()      on a finished table: a column by
#                     name, or `.rows` by the value of the label column
#      plan_stub()    stub_cols()        fold the row keys into one stub
#      plan_cell_style()  cell_styles    bold / colour / align, by condition
#      plan_paginate_group()  one page per value of a column, named
#                     after it -- what auto_section cuts a section on
#      plan_row_group()  how a repeated value looks down the body:
#                     a heading row, an indent, or printed once
#      plan_hide()    columns that do their work without being printed
#      plan_sort()    the printed order
#      plan_blanks()  where the blank rows go
#      plan_paginate_rows()  the row budget and what a break may cut
#      plan_paginate_cols()  the column blocks, and how the three
#                     page axes nest
#      plan_style()   the whole table: borders, row heights, padding
#      plan_col_header()  set_col_header(), and the populations its `{n}`
#                     tokens take (`values`)
#      plan_titles()  the block ABOVE the table, on each page
#      plan_footnotes()  the block BELOW it
#      plan_columns() widths by column name, decimal alignment
#      plan_cell_style()  style_header() / style_cols(), or cell_styles
#                     for a condition, as declared
#      plan_after()   the way out: a step no verb above declares


# WHERE the stub is folded changes the answer, so it is a setting rather
# than a detail.  as_rtftables() folds it inside its own resolution, after
# grouping and pagination have had their say, and that is what a report
# grouped by a carrier column needs.  Folding it FIRST, with stub_cols(),
# is what plan_cell_style() needs, because only then can a condition see the
# rows that will be printed.
#' Fold the row keys into one row-heading column
#'
#' `plan_stub()` makes the **stub**: the row keys (the block of each
#' analysis variable, the category under it) folded into one indented
#' column with a heading row per block, as [stub_cols()] does.  It belongs
#' to the display half of the pipe, after the cells and rows are declared
#' and before the header and pages.  By default the fold happens inside
#' [as_rtftables()], after grouping and pagination have read the keys.
#'
#' @param .plan A [table_plan()].
#' @param vars The row keys to fold, as `stub_cols(vars = )`.  Left out,
#'   they are worked out from the plan: the names of `table_plan(rows = )`
#'   and its label column, without a grouping carrier.  With one column (a
#'   table of one row heading), that column is the stub, renamed `name`,
#'   and nothing is folded.
#' @param name The name of the folded column, `stub_cols(label = )`, and
#'   so its header text unless `heading` or [plan_col_header()] says
#'   otherwise: `"Characteristic"`.  Not the same as `table_plan(label = )`,
#'   the column whose **values** are the row text.
#' @param heading The stub's header text when it is not its `name`: `""`
#'   leaves the cell blank, so a column named for the program
#'   (`"row_label"`, the one [plan_columns()] widths name) does not print
#'   that name.  `NULL` (default): the name.  A [plan_col_header()] line
#'   that names the stub's column still sets its cell.
#' @param indent The non-breaking spaces per nesting level,
#'   `stub_cols(indent = )` (default 4).  `plan_row_group(mode = "indent")`
#'   reads the indent this writes.
#' @param group_summary Which leaf values mark a row as its group's
#'   summary, folding its statistics onto the group's heading row, as
#'   `stub_cols(group_summary = )`: `"empty"`, `"parent"`, `"all"` or
#'   `"none"`.
#' @param before `FALSE` folds the stub inside [as_rtftables()],
#'   after grouping and pagination have had their say.  `TRUE` folds it
#'   first, with [stub_cols()], which is what a condition of
#'   `plan_cell_style()` needs: only then can it see the rows that will be
#'   printed.  The two do **not** always give the same table: folded
#'   first, the row keys are gone before a page split or a row group could
#'   read them, so `plan_paginate_group(col = )` naming one of them no
#'   longer finds it.  Left out (`NULL`): `FALSE`, or what an earlier
#'   `plan_stub()` said -- a later call that leaves it out keeps it.
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb; [stub_cols()].
#' @examples
#' st <- data.frame(
#'   ARM       = rep(c("Placebo", "Active"), each = 3),
#'   variable  = rep(c("AGE", "SEX", "SEX"), 2),
#'   .label    = rep(c(NA, "F", "M"), 2),
#'   .kind     = rep(c("continuous", "categorical", "categorical"), 2),
#'   stat_name = rep(c("mean", "n", "n"), 2),
#'   stat      = c(61.2, 12, 8, 63.5, 9, 11))
#' p <- table_plan(st, cols = "ARM", rows = c(group = "variable")) |>
#'   plan_cells(continuous = c(Mean = "{mean:.1f}"), categorical = "{n}") |>
#'   plan_labels(AGE = "Age (years)", SEX = "Sex")
#'
#' # Minimal: one stub column with a heading row per variable
#' plan_apply(p |> plan_stub(name = "Characteristic"), "pages")[[1]]
#'
#' # A narrower indent, folded first so that a condition can read the
#' # printed rows: the heading rows (no indent) in bold
#' pages <- p |>
#'   plan_stub(name = "Characteristic", indent = 2, before = TRUE) |>
#'   plan_cell_style(cols = "Characteristic",
#'                   bold = ~ !grepl("^ ", Characteristic)) |>
#'   plan_apply("pages")
#' pages[[1]]
#' @export
# `vars` is derivable and was being written twice: the row keys are the
# names of table_plan(rows = ), the label column is the name of its
# `label = `, and a grouping carrier is not part of the stub.  Left out,
# it is worked out from what has already been declared.
plan_stub <- function(.plan, vars = NULL, name = NULL, indent = NULL,
                      group_summary = NULL, before = NULL, heading = NULL) {
  if (!is.null(heading) && (!is.character(heading) || length(heading) != 1L ||
                            is.na(heading))) {
    .ard_stop("plan_stub(heading = ) is one text: \"\" for a blank stub heading.")
  }
  # NA and "yes" used to be read as FALSE
  # NULL is left out: FALSE, or an earlier call's value (.plan_stub_spec())
  if (!is.null(before) && !(is.logical(before) && length(before) == 1L && !is.na(before))) {
    .ard_stop("plan_stub(before = ) is TRUE (fold the stub first) or FALSE (fold it inside as_rtftables()).")
  }
  # `name` rather than `label`: table_plan(label = ) is the column whose
  # VALUES are the row text, and this is the NAME of the column the row
  # keys are folded into.
  .plan_layer(.plan, "stub",
              list(vars = vars, name = name, indent = indent,
                   group_summary = group_summary, before = before,
                   heading = heading))
}

# SAS's `call define(_col_, 'style', ...)` inside a `compute` block: a cell
# looks at its own row and decides how it is printed.  The condition is a
# one-sided formula over the FINISHED table -- the same columns
# as_rtftables() is about to see -- and its value is used directly, so a
# logical attribute takes a logical vector and a valued one takes the
# value (or NA for "leave the column default alone").
#
#     plan_cell_style(bold  = ~ is.na(term),
#                 color = list(Placebo = ~ ifelse(n > 50, "#CC0000", NA)))
#
# A bare formula covers the whole row; a NAMED list scopes it to columns,
# by name rather than by position -- which is the difference between this
# and `col_spec`, whose numbers move when the stub does.
#
# The same verb also says WHERE without a condition: `header = TRUE` is the
# column header (style_header()), `cols =` alone is whole columns
# (style_cols()), and `where =` is a condition on the rows, over `cols` or
# every column.  One verb for "which cells, and how they look", instead of
# one per place.
#' Style cells by column, in the header, or by a condition
#'
#' `plan_cell_style()` says how cells look --- bold, italic, underline,
#' colour, background, alignment, indent, border --- and which cells: the
#' column header (`header = TRUE`), whole columns (`cols`), or the rows a
#' condition chooses (`where`, or an attribute written as a formula).  It is
#' SAS's `call define()` in a `compute` block: a cell looks at its own row
#' and decides how it is printed.  Columns are named, so a reordered table
#' keeps its styles; the styles run on the pages in the order written.
#'
#' @param .plan A [table_plan()].
#' @param cols The columns styled, by name (`.values` for every value
#'   column); left out, every column.  With `cols` and no `where`, a
#'   `border` is the header cells' border; for a body column's border write
#'   `where = ~ TRUE` (or a condition).
#' @param header `TRUE` styles the column header instead of the body; it
#'   takes `bold`, `italic`, `underline`, `align` and `border`
#'   ([style_header()]), `color` and `background` (the columns' header text
#'   colour and fill, [style_cols()]'s `header_color` and
#'   `header_background`), and no `where` or `indent_twips`.
#' @param where A one-sided formula over the table's columns choosing the
#'   rows, `where = ~ is.na(label)`; the attributes given apply there and
#'   leave the other rows alone.  Left out, the whole of `cols` is styled
#'   ([style_cols()]).
#' @param bold,italic,align,color,background,underline How the cells look.
#'   Each is one of:
#'   \describe{
#'     \item{a value}{`bold = TRUE`, `align = "center"`, `color =
#'       "#CC0000"`: applied to the cells `cols` / `header` / `where`
#'       choose.}
#'     \item{a one-sided formula}{the value computed row by row over the
#'       table's columns, `NA` leaving the column default alone: `bold = ~
#'       is.na(label)`.  A call whose attributes are formulas takes neither
#'       `where` nor `header`.}
#'     \item{a named list of formulas}{one a column, by name: `color =
#'       list(Placebo = ~ ifelse(n > 50, "#CC0000", NA))`.}
#'   }
#'   A formula sees the printed rows only with `plan_stub(before = TRUE)`.
#' @param border An [rtf_border()]. Where it is drawn depends on how the
#'   cells are chosen:
#'   \describe{
#'     \item{`cols` and no `where`}{the border goes on the columns' **header
#'       cells** only ([style_cols()]'s `border`).  This call warns about
#'       that once a session.  For a border on a column's body cells, write
#'       `where = ~ TRUE`, or a condition.}
#'     \item{`where`}{the border goes on the body cells of the rows the
#'       condition holds for, over `cols` or every column.  It is merged
#'       side by side over the row's own rules, as
#'       [style_body()]`(border = )` does.}
#'     \item{a one-sided formula}{gives one border a row: a list of
#'       [rtf_border()] objects, or `NULL` for no border, as in `border = ~
#'       ifelse(is.na(label), list(rtf_border(bottom = TRUE)), list(NULL))`.
#'       A single [rtf_border()] applies to every row.}
#'     \item{`header = TRUE`}{the header cells.}
#'   }
#'   On a page's last row, the table's own last-row rule
#'   ([plan_style()]'s `border_last_row`) wins side by side over a body
#'   border given here, as it does over `border_group`.
#' @param indent_twips The left indent of the cells' text,
#'   [style_cols()]'s `indent_twips` (not on the header).
#' @param row With `header = TRUE`, the header rows styled, 1 being the top
#'   row ([style_header()]'s `row`): `row = 1` is a spanning row over the
#'   labels, the last row the column labels.  Left out, every header row.
#'   It takes `bold`, `italic`, `underline`, `align` and `border`; the
#'   header's `color` and `background` belong to the columns, on every
#'   label row, so they are given in a call without `row`.
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb; [plan_style()] for the whole
#'   table's look.
#' @examples
#' tbl <- data.frame(
#'   Parameter = c("Subjects", "Age, mean (SD)", "Female, n (%)"),
#'   Placebo   = c("86", "75.2 (8.59)", "53 (61.6)"),
#'   Active    = c("84", "75.7 (8.29)", "50 (59.5)"))
#'
#' # Minimal: the active arm's column in bold
#' pages <- table_plan(tbl) |>
#'   plan_cell_style(cols = "Active", bold = TRUE) |>
#'   plan_apply()
#' pages[[1]]$col_spec[[3]]$bold
#'
#' # The header in bold, the arms centred, the count row in italics and
#' # the active arm's female cell in red
#' pages <- table_plan(tbl) |>
#'   plan_col_header(rtf_col_header(c("Parameter", "Placebo", "Active"))) |>
#'   plan_cell_style(header = TRUE, bold = TRUE) |>
#'   plan_cell_style(header = TRUE, color = "#1F3864",
#'                   background = "#D9E2F3") |>
#'   plan_cell_style(cols = c("Placebo", "Active"), align = "center") |>
#'   plan_cell_style(where = ~ Parameter == "Subjects", italic = TRUE) |>
#'   plan_cell_style(color = list(
#'     Active = ~ ifelse(startsWith(Parameter, "Female"), "#CC0000", NA))) |>
#'   plan_apply()
#' pages[[1]]
#'
#' # A two-row header: only the spanning row (row 1) in italics
#' pages <- table_plan(tbl) |>
#'   plan_col_header(rtf_col_header(
#'     list(col_cell(1, ""), col_cell(c(2, 3), "Treatment")),
#'     c("Parameter", "Placebo", "Active"))) |>
#'   plan_cell_style(header = TRUE, row = 1, italic = TRUE) |>
#'   plan_apply()
#' pages[[1]]$col_header[[1]][[2]]$italic
#'
#' # A body border: a rule under the "Subjects" row
#' pages <- table_plan(tbl) |>
#'   plan_cell_style(where = ~ Parameter == "Subjects",
#'                   border = rtf_border(bottom = TRUE)) |>
#'   plan_apply()
#' pages[[1]]$cell_styles[[1]]$border[[2]]
#'
#' # A rule right of the Parameter column on every body row: where = ~ TRUE
#' # (with `cols` alone, the border would go on the header cell)
#' pages <- table_plan(tbl) |>
#'   plan_cell_style(cols = "Parameter", where = ~ TRUE,
#'                   border = rtf_border(right = TRUE)) |>
#'   plan_apply()
#' @export
plan_cell_style <- function(.plan, cols = NULL, header = FALSE, where = NULL,
                            bold = NULL, italic = NULL, align = NULL,
                            color = NULL, background = NULL, border = NULL,
                            underline = NULL, indent_twips = NULL,
                            row = NULL) {
  attrs <- list(bold = bold, italic = italic, align = align, color = color,
                background = background, border = border,
                underline = underline, indent_twips = indent_twips)
  attrs <- attrs[!vapply(attrs, is.null, logical(1L))]
  if (!length(attrs)) {
    .ard_stop(paste0(
      "plan_cell_style(): nothing to style -- give bold, italic, ",
      "underline, align, indent_twips, color, background or border."))
  }
  if (!is.null(where) && (!inherits(where, "formula") || length(where) != 2L)) {
    .ard_stop(paste0(
      "plan_cell_style(where = ) is a one-sided formula over the table's ",
      "columns,
  for example `where = ~ is.na(label)`."))
  }
  # An attribute given as a formula computes its value row by row; the
  # rest are values.  One call is one of the two, so the rows it applies
  # to are decided in one place.
  computed <- vapply(attrs, .plan_is_style_formula, logical(1L))
  if (any(computed)) {
    if (!all(computed) || !is.null(where) || isTRUE(header)) {
      .ard_stop(paste0(
        "plan_cell_style(): an attribute written as a formula computes its ",
        "own value row by row
  (`bold = ~ is.na(label)`), so it takes ",
        "neither `where` nor `header`, and the
  other attributes of the ",
        "call are formulas too.  Make it two calls."))
    }
    spec <- if (is.null(cols)) attrs else lapply(attrs, function(f)
      if (inherits(f, "formula")) stats::setNames(rep(list(f), length(cols)), cols)
      else f)
    return(.plan_keyed(.plan, "styles", spec))
  }
  if (!is.null(row) && !isTRUE(header)) {
    .ard_stop(paste0("plan_cell_style(row = ) picks a column-header row, ",
                     "so it is given with header = TRUE."))
  }
  if (isTRUE(header)) {
    if (!is.null(where)) {
      .ard_stop(paste0("plan_cell_style(header = TRUE) styles the column ",
                       "header, which has no rows for `where` to choose."))
    }
    if (!is.null(attrs$indent_twips)) {
      .ard_stop(paste0("plan_cell_style(header = TRUE) takes bold, italic, ",
                       "underline, align, border, color and background."))
    }
    # The header's text colour and fill belong to the columns
    # (style_cols(header_color = , header_background = )): every label row
    # of those columns takes them, so they are not given for one row.
    fill <- list(header_color = attrs$color,
                 header_background = attrs$background)
    fill <- fill[!vapply(fill, is.null, logical(1L))]
    if (length(fill) && !is.null(row)) {
      .ard_stop(paste0("plan_cell_style(header = TRUE, row = ) takes bold, ",
                       "italic, underline, align and border; color and ",
                       "background
  are the columns' header look, on ",
                       "every label row.  Make them a call without `row`."))
    }
    attrs$color <- NULL
    attrs$background <- NULL
    if (length(attrs)) {
      .plan <- .plan_layer(.plan, "restyle", list(
        fun = "style_header",
        args = c(if (!is.null(row)) list(row = row), list(cols = cols),
                 attrs)))
    }
    if (length(fill)) {
      .plan <- .plan_layer(.plan, "restyle", list(
        fun = "style_cols", args = c(list(cols = cols), fill)))
    }
    return(.plan)
  }
  if (is.null(where)) {
    # A border on whole columns is style_cols()'s: the columns' HEADER
    # cells.  The body takes a border through a condition, so say so once.
    if (!is.null(attrs$border)) {
      .warn_once("plan_cell_style_cols_border", paste0(
        "plan_cell_style(cols = , border = ) draws the border on the ",
        "columns' header cells only.
  For a border on the body cells, ",
        "write where = ~ TRUE (or a condition):
",
        "  plan_cell_style(cols = , where = ~ TRUE, border = )."))
    }
    return(.plan_layer(.plan, "restyle",
                       list(fun = "style_cols", args = c(list(cols = cols), attrs))))
  }
  # A condition: each attribute becomes the computed form -- its value
  # where the rows match, the column default (NA) elsewhere -- scoped to
  # `cols` when they are given.  A border is a list, so its form keeps it
  # one: the border where the rows match, NULL elsewhere.
  cond <- where[[2L]]
  spec <- lapply(names(attrs), function(a) {
    value <- attrs[[a]]
    body <- if (identical(a, "border")) {
      call("ifelse", cond, list(value), list(NULL))
    } else {
      call("ifelse", cond, value, NA)
    }
    f <- stats::as.formula(call("~", body), env = environment(where))
    if (is.null(cols)) f else stats::setNames(rep(list(f), length(cols)), cols)
  })
  names(spec) <- names(attrs)
  .plan_keyed(.plan, "styles", spec)
}

# A table border given with the whole-table shortcuts (outer / inside_h /
# inside_v), which rtftable() expands to zones once it knows the header.
.plan_border_whole <- function(tb) {
  inherits(tb, "rtf_table_border") &&
    (!is.null(tb$outer) || !is.null(tb$inside_h) || !is.null(tb$inside_v))
}

# The border_* zones plan_style() gives with a whole-table border: merged
# onto the pages' expanded border by style_zone(), as the direct call
# `as_rtftables(border = ) |> style_zone()` does.  Empty for any other
# plan, whose zones .plan_rtf_args() has already merged (or passed on).
.plan_border_zones <- function(plan) {
  stl <- .plan_merge(.plan_of(plan, "style"))
  rows <- setdiff(grep("^border_", names(stl), value = TRUE), "border_group")
  if (is.null(stl[["border"]]) || !length(rows) ||
      !.plan_border_whole(.normalize_table_border(stl[["border"]]))) {
    return(list())
  }
  z <- stl[rows]
  names(z) <- sub("^border_", "", rows)
  z
}

# The border of a computed style: a list, one element a row (or one for
# every row), each an rtf_border() or NULL / NA for "no border of its own";
# a single rtf_border() is every row's.  It goes to cell_styles[[r]]$border,
# a list of one rtf_border (or NULL) a column -- the path style_body(border
# = ) takes -- merged side by side onto what an earlier attribute put there.
.plan_cell_borders <- function(out, val, cols, n, m) {
  if (inherits(val, "rtf_border")) val <- list(val)
  if (!is.list(val) || !length(val) %in% c(1L, n)) {
    .ard_stop(paste0(
      "plan_cell_style(border): the formula gives an rtf_border() or a ",
      "list of them, one a row
  (NULL for none), for example ",
      "`border = ~ ifelse(is.na(label), list(rtf_border(bottom = TRUE)), ",
      "list(NULL))`."))
  }
  if (length(val) == 1L) val <- rep(val, n)
  for (r in seq_len(n)) {
    b <- val[[r]]
    if (is.null(b) || (is.atomic(b) && length(b) == 1L && is.na(b))) next
    if (!inherits(b, "rtf_border")) {
      .ard_stop(paste0(
        "plan_cell_style(border): row ", r, " gives ",
        class(b)[1L], ", not an rtf_border() (or NULL for none)."))
    }
    cur <- out[[r]]
    if (is.null(cur)) cur <- list()
    if (is.null(cur$border)) cur$border <- vector("list", m)
    for (j in cols) cur$border[[j]] <- .merge_rtf_border(cur$border[[j]], b)
    out[[r]] <- cur
  }
  out
}

# On each page's last row, the table's `last_row` zone (border_last_row, or
# that zone of the border) wins over a cell border the plan's styles put
# there: its sides are merged on top of the cell's, so the renderer, which
# lays a cell border over the zone, ends with the zone's sides.  The sides
# it leaves NULL keep the cell's.  Only the plan's cell borders reach this
# (cell_styles$border from plan_cell_style()); a page without them, or a
# table without a last-row zone, is left as it is.
.plan_last_row_wins <- function(pages) {
  one <- function(pg) {
    lr <- if (inherits(pg$border, "rtf_table_border")) pg$border$last_row
    cs <- pg$cell_styles
    n <- length(cs)
    if (is.null(lr) || !n || !is.list(cs[[n]]) || !is.list(cs[[n]]$border)) {
      return(pg)
    }
    cs[[n]]$border <- lapply(cs[[n]]$border, function(b)
      if (is.null(b)) NULL else .merge_rtf_border(b, lr))
    pg$cell_styles <- cs
    pg
  }
  if (inherits(pages, "rtftable")) return(one(pages))
  if (!is.list(pages)) return(pages)
  for (i in seq_along(pages)) {
    if (inherits(pages[[i]], "rtftable")) pages[[i]] <- one(pages[[i]])
  }
  pages
}

# A computed style: a one-sided formula, or a list of them named by column.
.plan_is_style_formula <- function(v) {
  inherits(v, "formula") ||
    (is.list(v) && length(v) &&
       all(vapply(v, inherits, logical(1L), "formula")))
}

# Build the `cell_styles` list rtftable() wants: one element per row, each
# NULL or a named list of per-column vectors.
# Folding the stub destroys the row keys, and a condition wants them: SAS's
# `compute` sees every variable in the report, including the ones it does
# not print.  `stub_cols()` leaves `rtf_stub_src` behind -- output row to
# source row, NA for a heading row -- so they can be put back, which also
# makes `is.na(<a row key>)` the test for "this is a heading row".
.plan_style_frame <- function(tbl, pre) {
  env <- as.list(tbl)
  if (is.null(pre) || identical(nrow(pre), nrow(tbl))) {
    for (nm in setdiff(names(pre), names(env))) env[[nm]] <- pre[[nm]]
    return(env)
  }
  src <- attr(tbl, "rtf_stub_src", exact = TRUE)
  if (is.null(src) || length(src) != nrow(tbl)) return(env)
  for (nm in setdiff(names(pre), names(env))) {
    env[[nm]] <- pre[[nm]][src]
  }
  env
}

.plan_cell_styles <- function(spec, tbl, pre = NULL) {
  n <- nrow(tbl); m <- ncol(tbl); nms <- names(tbl)
  frame <- .plan_style_frame(tbl, pre)
  out <- vector("list", n)
  for (att in names(spec)) {
    v <- spec[[att]]
    parts <- if (inherits(v, "formula")) list(v) else as.list(v)
    keys  <- if (inherits(v, "formula")) NA_character_ else
      (names(parts) %||% rep(NA_character_, length(parts)))
    for (i in seq_along(parts)) {
      f <- parts[[i]]
      if (!inherits(f, "formula") || length(f) != 2L) {
        .ard_stop(paste0(
          "plan_cell_style(", att, "): each entry is a one-sided formula ",
          "over the table's columns,\n  for example ",
          "`plan_cell_style(bold = ~ is.na(label))`."))
      }
      cols <- if (is.na(keys[i])) seq_len(m) else match(keys[i], nms)
      if (anyNA(cols)) {
        .ard_stop(paste0(
          "plan_cell_style(", att, "): no printed column ", sQuote(keys[i]),
          ".\n  Available: ", paste(nms, collapse = ", ")))
      }
      val <- eval(f[[2L]], frame, environment(f))
      if (identical(att, "border")) {
        out <- .plan_cell_borders(out, val, cols, n, m)
        next
      }
      if (length(val) == 1L) val <- rep(val, n)
      if (length(val) != n) {
        .ard_stop(paste0(
          "plan_cell_style(", att, "): the condition gave ", length(val),
          " values for ", n, " rows."))
      }
      for (r in seq_len(n)) {
        if (is.na(val[[r]])) next
        cur <- out[[r]]
        if (is.null(cur)) cur <- list()
        if (is.null(cur[[att]])) cur[[att]] <- rep(val[[r]][NA], m)
        cur[[att]][cols] <- val[[r]]
        out[[r]] <- cur
      }
    }
  }
  out
}

# as_rtftables() takes thirty-three arguments, and being able to pass all
# thirty-three through one verb is not a plan -- it is the same wall with
# a different door.  These six each own ONE concern, the way a ggplot
# layer does, and the resolver assembles the call from them.  The engine
# is still as_rtftables(); what changes is that nothing has to be read
# whole in order to write a little.
#
# The argument names are as_rtftables()'s own, so nothing new is learned.

# `keep = FALSE` because the same column being BOTH the page key and one
# nobody wants printed is not two decisions -- it is the ordinary shape of
# a table paged by a parameter, and it was the only place in six reports
# where a column had to be named twice.
# The GROUP axis of pagination: each value of one column becomes its
# own page, and the page is NAMED after it, which is the line
# rtf_tables(auto_section = TRUE) cuts a section on.  It is the
# outermost division there is and has nothing to do with rows -- which
# is why it is not plan_row_group(), whose subject is how repeated
# values look down the body.
#
# `col` may be left out and read off table_plan(rows = ), so which column
# to hide is not known here.  Record the answer and let
# .plan_rtf_args() do it once the roles are in hand.
#' Start a new page for each value of a column
#'
#' `plan_paginate_group()` is the **group** axis of pagination: every value
#' of one column becomes its own page, however long, and the page is named
#' after it --- the line `rtf_tables(auto_section = TRUE)` cuts a section
#' on, so this verb decides what a section is.  It is the only verb that
#' makes a page per value with no row budget; [plan_paginate_rows()] is the
#' row axis (with `page_by`, a page per value cut by rows too), and
#' `plan_paginate_cols()` the column axis.
#'
#' @param .plan A [table_plan()].
#' @param col The column whose value starts a new page (`as_rtftables()`'s
#'   `page_by`, or `split = "by_value"` with a [plan_stub()]).  Left out, it
#'   is the outermost row key.  It is a **page** key, the same on every row
#'   of a page, so it is never a row group: blank rows between groups,
#'   `collapse`, `row_title`, the stub and the column positions start at the
#'   first printed row key.
#' @param keep `FALSE` also hides the page key.  A column can be **needed
#'   and not wanted** --- the key a page break reads --- and the verb that
#'   needs it is the one place that knows, so it says so here instead of
#'   the name being written again in a [plan_hide()].  Left out (`NULL`):
#'   `TRUE`, or what an earlier `plan_paginate_group()` said -- a later call
#'   that leaves it out keeps it.
#' @param heading The page's name as a template, in place of the bare value:
#'   `"Treatment: {value} (N={n})"`.  `{value}` is the page's value as
#'   printed; `{n}` its population **as the ARD states it** --- the page
#'   variable's own tabulation, `cards::ard_tabulate(adsl, variables =
#'   TRT01A)` bound into the ARD (the `.key_own` rows [normalize_ard()]
#'   keeps), never an analysis's `N`.  What the ARD does not state is `NA`,
#'   with a warning.  `{PROGRAM}`, `{DATETIME}` and the page tokens are left
#'   for the renderer.
#' @param heading_at Where the page's name prints:
#'   \describe{
#'     \item{`"section"`}{in the section header, what `rtf_tables(auto_section
#'       = TRUE)` does.}
#'     \item{`"title"`}{as the last line of the titles above the table
#'       (`auto_title = TRUE`).}
#'     \item{`"none"`}{nowhere.}
#'     \item{`NULL`}{(default) not said: [rtf_tables()]'s own default,
#'       nowhere.}
#'   }
#'   It is the default of [rtf_tables()]'s `auto_section` / `auto_title`
#'   for these pages, so `rtf_tables(doc, plan)` needs neither; an
#'   `auto_section` / `auto_title` given to [rtf_tables()] wins.
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb; [plan_paginate_rows()] for a row
#'   budget.
#' @examples
#' # A finished table of two laboratory parameters
#' lab <- data.frame(
#'   PARAM   = rep(c("ALT (U/L)", "AST (U/L)"), each = 2),
#'   Visit   = rep(c("Baseline", "Week 4"), 2),
#'   Placebo = c("22.1", "23.0", "25.4", "24.8"),
#'   Active  = c("21.8", "30.2", "24.9", "29.1"))
#'
#' # Minimal: a page per parameter, each named after it
#' pages <- table_plan(lab) |> plan_paginate_group(col = "PARAM") |> plan_apply()
#' names(pages)
#'
#' # The parameter leaves the body and names the page instead, as the
#' # last title line
#' pages <- table_plan(lab) |>
#'   plan_paginate_group(col = "PARAM", keep = FALSE,
#'                       heading = "Parameter: {value}", heading_at = "title") |>
#'   plan_apply()
#' names(pages)
#' pages[[2]]
#' @export
plan_paginate_group <- function(.plan, col = NULL, keep = NULL, heading = NULL,
                                heading_at = NULL) {
  .plan_check_heading(heading, "plan_paginate_group")
  heading_at <- .plan_check_heading_at(heading_at, "plan_paginate_group")
  .plan_layer(.plan, "group",
              list(group_col = col, .keep = keep, .page = TRUE,
                   .heading = heading, .heading_at = heading_at))
}

# What a row GROUP is inside the body -- where one run of equal values
# ends and the next begins -- and whether the repeat is printed.  It
# does NOT make the row headings; folding the keys into one heading
# column, indenting them and adding a summary row is plan_stub().
# In six reports this and the page group were never used together.
#' Say how a run of rows sharing a value shows
#'
#' `plan_row_group()` says what a **row group** is inside the body ---
#' where one run of equal values ends and the next begins --- and whether
#' the repeated value is printed once and then left blank.  The group it
#' finds is what the blank rows between groups ([plan_blanks()]) and a
#' page split that keeps groups whole ([plan_paginate_rows()]) read.  It
#' does not make the row headings: folding the keys into one indented
#' column is [plan_stub()].
#'
#' @param .plan A [table_plan()].
#' @param mode How a group boundary is found, `as_rtftables(group_by = )`:
#'   \describe{
#'     \item{`"value"`}{each run of equal values.}
#'     \item{`"indent"`}{a row starts a group when its cell is not
#'       indented --- the indent `plan_stub(indent = )` writes.}
#'     \item{`"filled"`}{a row starts a group when its cell is not empty.}
#'     \item{`"auto"`}{worked out from the column.}
#'   }
#'   The rows are grouped by the outermost row key (`table_plan(rows = )`);
#'   folded into a stub, by the stub's headings.
#' @param collapse The columns whose repeated value is printed once and then
#'   blank, `as_rtftables(collapse_repeats = )`: by name (`collapse =
#'   c("grp1", "grp2")`, the row keys' names) or by position, counted on the
#'   **printed** columns (a hidden key left out).
#' @param group_col On a plan of a table that is already built:
#'   `as_rtftables(group_col = )`, the one column whose runs are the
#'   groups.  An ARD plan names it as its outermost row key
#'   (`table_plan(rows = )`) and refuses this; a page per value is
#'   [plan_paginate_group()].
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb.
#' @examples
#' # A finished table of adverse events, one row a preferred term
#' ae <- data.frame(
#'   SOC     = rep(c("Gastrointestinal", "Nervous system"), each = 2),
#'   PT      = c("Nausea", "Vomiting", "Dizziness", "Headache"),
#'   Placebo = c("3", "1", "2", "5"),
#'   Active  = c("6", "2", "4", "7"))
#'
#' # Minimal: each SOC printed once, on its first row
#' table_plan(ae) |> plan_row_group(collapse = "SOC") |> plan_apply()
#'
#' # The runs of SOC are the groups: a blank row between them (after
#' # row 2), and a page break that keeps each group whole
#' pages <- table_plan(ae) |>
#'   plan_row_group(mode = "value", collapse = "SOC", group_col = "SOC") |>
#'   plan_blanks(where = "between_groups") |>
#'   plan_apply()
#' pages[[1]]$blank_rows
#' pages <- table_plan(ae) |>
#'   plan_row_group(mode = "value", collapse = "SOC", group_col = "SOC") |>
#'   plan_paginate_rows(max_rows = 3, split = "group_safe") |>
#'   plan_apply()
#' length(pages)  # one SOC a page
#' @export
# The carrier is the outermost row key, which table_plan(rows = ) has
# already named; naming it again here was a second place for the two to
# disagree.
plan_row_group <- function(.plan, mode = NULL, collapse = NULL,
                           group_col = NULL) {
  # An ARD plan has said which column groups the rows once already, as
  # its outermost row key; a second name for it is how the two drift.
  if (!is.null(group_col) && .plan_ard_half(.plan)) {
    .ard_stop(paste0(
      "plan_row_group(group_col = ) names the grouping column of a table ",
      "that is already built.
  This plan's groups are its outermost row ",
      "key, table_plan(rows = ) -- name it there."))
  }
  if (!is.null(group_col) && (!is.character(group_col) ||
                              length(group_col) != 1L || is.na(group_col))) {
    .ard_stop("plan_row_group(group_col = ) is one column name.")
  }
  .plan_layer(.plan, "group",
              list(group_by = mode, collapse_repeats = collapse,
                   group_col = group_col, .rows = TRUE))
}

# A column can be needed and not wanted: a sort carrier, the key a page
# break reads.  Naming them here says which, instead of `drop_cols` being
# read as "columns I regret".
# A variable whose rows belong under ONE level of another -- the
# sub-categories of a race under its "Asian" row.  Two analyses on the same
# data (a hierarchical tabulation would drop every level that has no
# sub-level), placed by the layout: the rows move, they are not counted
# again.
#' Put one variable's rows under one level of another
#'
#' `plan_nest()` places the rows of one analysis variable under a single
#' row of another: the sub-categories of a race under its `"Asian"` row.
#' They are two analyses of the same data --- a hierarchical tabulation
#' would drop every level that has no sub-level --- and the layout puts
#' them together: the rows move, nothing is counted again.  The nested
#' rows follow that level's row, one indent step deeper, in the parent's
#' group.
#'
#' @param .plan A [table_plan()].
#' @param ... One entry per nested variable, named by it, whose value is
#'   the variable and level its rows go under, named by the variable:
#'   `plan_nest(RACESUB = c(RACE = "Asian"))`.  The value is one level
#'   (not `NA`) of one variable other than the nested one, and a variable is
#'   nested once; another value stops at `plan_nest()`, and a variable or
#'   level the table does not have stops when the plan is applied.
#'   \describe{
#'     \item{The level}{is matched as the table shows it (the ARD's level: a
#'       code list's label).}
#'     \item{The nested variable}{Its own heading is dropped; its order and
#'       text stay [plan_levels()]' and [plan_labels()]'.}
#'     \item{What is read}{The rows key that carries the variable
#'       (`table_plan(rows = c(group = "variable"))`) is what is read, and the
#'       indent is the stub's (`plan_stub(indent = )`, default 4).}
#'   }
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb.
#' @examples
#' # Invented counts: RACE, and the Asian subjects' origin as its own
#' # variable
#' race <- data.frame(
#'   ARM       = rep(c("Placebo", "Active"), each = 5),
#'   variable  = rep(c("RACE", "RACE", "RACE", "ASIANORG", "ASIANORG"), 2),
#'   .label    = rep(c("White", "Asian", "Black", "Chinese", "Japanese"), 2),
#'   .kind     = "categorical",
#'   stat_name = "n",
#'   stat      = c(10, 6, 4, 2, 4, 9, 7, 4, 3, 4))
#' p <- table_plan(race, cols = "ARM", rows = c(group = "variable")) |>
#'   plan_cells(categorical = "{n}")
#'
#' # Minimal: the origins follow the "Asian" row, in RACE's block
#' p |> plan_nest(ASIANORG = c(RACE = "Asian")) |> plan_apply("table")
#'
#' # As printed: one stub, the origins indented under "Asian", Japanese
#' # first
#' p |>
#'   plan_nest(ASIANORG = c(RACE = "Asian")) |>
#'   plan_levels(ASIANORG = c("Japanese", "Chinese")) |>
#'   plan_labels(RACE = "Race") |>
#'   plan_stub(name = "Characteristic") |>
#'   plan_apply("pages")
#' @export
plan_nest <- function(.plan, ...) {
  dots <- list(...)
  nm <- names(dots)
  if (!length(dots) || is.null(nm) || any(!nzchar(nm))) {
    .ard_stop("plan_nest(): name the nested variable, e.g. plan_nest(RACESUB = c(RACE = \"Asian\")).")
  }
  # a variable named twice went under neither (the second hid the first's
  # rows); a variable under its own level indented all of its rows
  if (anyDuplicated(nm)) {
    .ard_stop(sprintf("plan_nest(%s = ) is given twice: a variable goes under one level.",
                      nm[anyDuplicated(nm)]))
  }
  nest <- lapply(nm, function(v) {
    u <- dots[[v]]
    if (!is.character(u) || length(u) != 1L || is.na(u) || is.null(names(u)) ||
        is.na(names(u)) || !nzchar(names(u))) {
      .ard_stop(sprintf(paste0(
        "plan_nest(%s = ): one level of one variable, named by it: ",
        "c(RACE = \"Asian\")."), v))
    }
    if (identical(names(u), v)) {
      .ard_stop(sprintf(paste0(
        "plan_nest(%s = ): a variable goes under a level of another ",
        "variable, not its own."), v))
    }
    list(parent = names(u), level = unname(u))
  })
  .plan_layer(.plan, "nest", list(nest = stats::setNames(nest, nm)))
}

# A Total column read from cards' own overall rows -- the same analysis
# without its `by` (`ard_tabulate(adsl, variables = RACE)` beside
# `ard_tabulate(adsl, by = ARM, variables = RACE)`, ard_stack(.overall =
# TRUE)) -- which carry no group.  The ARD keeps no invented ARM value;
# the label is the table's.
#' Add a Total column (or row) from the overall statistics
#'
#' `plan_total()` adds a **Total column**: the statistics an ARD carries
#' with no value of the column key --- the same analysis run without its
#' `by`, such as cards' `ard_stack(.overall = TRUE)` --- placed as one more
#' column, last or first.  Nothing is computed: the cells are the ARD's
#' own overall rows, so an ARD whose column variable already has a
#' `"Total"` level needs no `plan_total()`.  It sits with the row and
#' column verbs, before the display ones; the header's `{n}` over it is
#' the study total the ARD states.
#'
#' @param .plan A [table_plan()].
#' @param label The heading of the Total column (or the label of the Total
#'   row), one text.  Left out (`NULL`): `"Total"`, or what an earlier
#'   `plan_total()` said -- a later call that leaves it out keeps it.
#' @param position Where it goes among the column key's values: `"last"`
#'   or `"first"`.  Left out (`NULL`): `"last"`, or what an earlier
#'   `plan_total()` said.
#' @param direction What is added (left out, `NULL`: `"cols"`, or what an
#'   earlier `plan_total()` said):
#'   \describe{
#'     \item{`"cols"`}{the Total **column**, from the records
#'       with no value of a column key.  With two or more column keys the
#'       key totalled over is the first one, from the innermost out, that
#'       has overall rows: records with no value of it and a value of every
#'       other key the body's cells carry.  `cols = c(TRTA, AESEV)` gives
#'       each arm a total column from its records with no `AESEV` (an AE at
#'       any grade), placed among that arm's grades; with no such records,
#'       the records with no `TRTA` and a grade fold `TRTA` instead, one
#'       Total column per grade, as `cols = c(TRTA, variable)` with value /
#'       change records without `TRTA` gives a Total group of the arms,
#'       value and change under it.  `over` names the keys instead.  A
#'       record that also leaves out another
#'       key every cell has -- the arms' N tabulated on its own, with no
#'       `PARAM` -- is no Total: it only feeds the header's `{n}`.}
#'     \item{`"rows"`}{the Total **row**, a shift table's margin: read
#'       from the column key tabulated by the row keys, without the body's
#'       variable (`ard_tabulate(x, variables = base_gr, by = PARAM)`
#'       beside the body's `variables = worst_gr, by = c(PARAM, base_gr)`),
#'       labelled `row_label` and placed by `position` in its block (the
#'       records with its row keys), also when the ARD gives the levels
#'       no order.}
#'     \item{`"both"`}{both, with the corner (a row key's own tabulation)
#'       as the Total row's Total column.  A margin with no value of the
#'       key totalled over (the arms) is the Total row under the Total
#'       group of the arms.}
#'   }
#'   Only the body's analyses are read: a test or a difference has no
#'   column key either, and is `plan_compare()`'s.
#' @param row_label The label of the Total row (`direction = "rows"` or
#'   `"both"`), one text.  Left out (`NULL`): `label`, or what an earlier
#'   `plan_total()` said.
#' @param over The column keys totalled over, by name; several at once: a
#'   shift table's `over = c("TRT01A", "ANRIND")` gives each arm its Total
#'   column (records with no `ANRIND`) and a Total group of the arms
#'   (records with no `TRT01A`), the records with neither its own Total
#'   column.  Left out (`NULL`): the key `direction` says, or what an
#'   earlier `plan_total()` said.
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb; [normalize_ard()] for the overall
#'   rows.
#' @examples
#' # Invented counts: an ARM of NA is the overall row (both arms together)
#' st <- data.frame(
#'   ARM       = rep(c("Placebo", "Active", NA), each = 2),
#'   variable  = "SEX",
#'   .label    = rep(c("F", "M"), 3),
#'   .kind     = "categorical",
#'   stat_name = "n",
#'   stat      = c(12, 8, 9, 11, 21, 19))
#' p <- table_plan(st, cols = "ARM", rows = c(group = "variable")) |>
#'   plan_cells(categorical = "{n}")
#'
#' # Minimal: a "Total" column after the arms
#' p |> plan_total() |> plan_apply("table")
#'
#' # The study's wording, and the total before the arms
#' p |>
#'   plan_total(label = "All subjects", position = "first") |>
#'   plan_apply("table")
#'
#' # Two column keys, arm by visit, and no overall rows for the visit:
#' # the arm is folded, a Total column for each visit
#' st2 <- data.frame(
#'   ARM       = rep(c("Placebo", "Active", NA), each = 2),
#'   AVISIT    = rep(c("Week 1", "Week 2"), 3),
#'   variable  = "AVAL",
#'   .label    = NA_character_,
#'   .kind     = "continuous",
#'   stat_name = "mean",
#'   stat      = c(1.5, 2.5, 1.8, 2.9, 1.6, 2.7))
#' table_plan(st2, cols = c("ARM", "AVISIT"), rows = c(group = "variable")) |>
#'   plan_cells(continuous = c(Mean = "{mean:.1f}")) |>
#'   plan_total() |>
#'   plan_apply("table")
#' @export
plan_total <- function(.plan, label = NULL, position = NULL, direction = NULL,
                       row_label = NULL, over = NULL) {
  if (!is.null(label) && (!is.character(label) || length(label) != 1L ||
                          is.na(label) || !nzchar(label))) {
    .ard_stop("plan_total(label = ) is one text, the column's heading: \"Total\".")
  }
  if (!is.null(row_label) && (!is.character(row_label) || length(row_label) != 1L ||
                              is.na(row_label) || !nzchar(row_label))) {
    .ard_stop("plan_total(row_label = ) is one text, the Total row's label: \"Total\".")
  }
  if (!is.null(over) && (!is.character(over) || !length(over) || anyNA(over) ||
                         !all(nzchar(over)) || anyDuplicated(over))) {
    .ard_stop("plan_total(over = ) names column keys, each once: c(\"TRT01A\", \"ANRIND\").")
  }
  # left out (NULL), each is an earlier call's value or its default,
  # applied where the layers are resolved (.plan_resolve())
  if (!is.null(position)) position <- match.arg(position, c("last", "first"))
  if (!is.null(direction)) direction <- match.arg(direction, c("cols", "rows", "both"))
  .plan_layer(.plan, "total", list(label = label, position = position,
                                   direction = direction, row_label = row_label,
                                   over = over))
}

# Rows dropped by a condition over the record -- `p >= 0.05` in any arm --
# in plan_cells()' guard language; a SOC goes with its last PT (#620).
#' Drop rows by a condition over their statistics
#'
#' `plan_filter()` keeps the rows whose statistics meet a condition ---
#' "preferred terms in 5% or more of the subjects in any arm" --- and
#' drops the rest, before the cells are made and the rows sorted.  The
#' conditions are R over a record's statistics and keys, the language of
#' [plan_cells()]' guards; nothing is computed, `p` is the ARD's.  The
#' columns stay.  In a SOC / PT table a SOC goes with its last PT.
#' A later `plan_filter()` replaces the earlier one as a whole: the last call
#' is the filter.
#'
#' @param .plan A [table_plan()].
#' @param ... The conditions, unnamed, all of them holding:
#'   `plan_filter(p >= 0.05)`, `plan_filter(n >= 3, ARM != "Placebo")`.
#'   A record whose statistics do not answer them does not count, and a row
#'   no column answers stays (the notes say how many).
#' @param any `TRUE` (default): a row stays when **any** column's record
#'   meets the conditions; `FALSE`: only when **every** column's does.
#' @param parents What a parent row (a SOC, its PT key empty) does:
#'   \describe{
#'     \item{`"keep"`}{(default) a parent row is kept when one of its
#'       children is, so no SOC is left without its PTs; except when `by`
#'       names the parent's own level: then its own count decides for the
#'       group.}
#'     \item{`"drop"`}{it is judged by its own counts, as any row.}
#'   }
#'   An overall row (`normalize_ard(overall = )`, "Any TEAE") always stays.
#' @param by A row key whose rows are judged together (with the keys
#'   outside it), by its name: the group stays when **any** of its rows
#'   passes (each row judged as with `any`), and goes when none does; a
#'   group led by its own row (`by = "SOC"`: the SOC row, its PT key
#'   empty) is judged by that row when the row answers.  A
#'   statistic a row lacks is read from the one row of the group that has
#'   it, in the same column, so a parameter's n / mean / sd as rows stay or
#'   go together.  `NULL` (default): each row on its own.
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb; `plan_empty()` for what a table
#'   left with no rows says.
#' @examples
#' # Invented adverse-event counts, 20 subjects an arm
#' ae <- data.frame(
#'   ARM       = rep(c("Placebo", "Active"), each = 4),
#'   variable  = "AEDECOD",
#'   .label    = rep(c("Headache", "Nausea", "Dizziness", "Rash"), 2),
#'   .kind     = "categorical",
#'   stat_name = "n",
#'   stat      = c(3, 1, 0, 2, 6, 4, 1, 0))
#' ae <- rbind(ae, transform(ae, stat_name = "p", stat = stat / 20))
#' p <- table_plan(ae, cols = "ARM", rows = c(group = "variable")) |>
#'   plan_cells(categorical = "{n} ({p:.0f%})", notes = FALSE)
#'
#' # Minimal: the terms in 10% or more of any arm
#' p |> plan_filter(p >= 0.1) |> plan_apply("table")
#'
#' # The terms seen in both arms: every column must have a case
#' p |> plan_filter(n >= 1, any = FALSE) |> plan_apply("table")
#' @export
plan_filter <- function(.plan, ..., any = TRUE, parents = c("keep", "drop"), by = NULL) {
  conds <- as.list(substitute(list(...)))[-1L]
  if (!length(conds) || any(nzchar(names(conds) %||% rep("", length(conds))))) {
    .ard_stop(paste0("plan_filter() takes conditions, unnamed: ",
                     "`plan_filter(p >= 0.05)`."))
  }
  parents <- match.arg(parents)
  if (!is.logical(any) || length(any) != 1L || is.na(any)) {
    .ard_stop("plan_filter(any = ) is TRUE (any column) or FALSE (every column).")
  }
  if (!is.null(by) && (!is.character(by) || length(by) != 1L || is.na(by))) {
    .ard_stop("plan_filter(by = ) is one row key's name, or NULL.")
  }
  .plan_layer(.plan, "filter", list(filter = list(conds = conds, env = parent.frame(),
                                                 any = any, parents = parents, by = by)))
}

# Columns read from comparison records -- a test's p-value, a difference
# with its CI -- that carry the column key without a value: placed on the
# summary's row, never computed (#625).
#' Add columns read from comparison records
#'
#' `plan_compare()` adds **comparison columns** --- a test's p-value, a
#' difference and its CI --- read from the ARD's comparison records: the
#' column key with **no value**, in an analysis the body does not have
#' (cardx's `ard_stats_t_test()`, `ard_stats_chisq_test()`,
#' `ard_stats_fisher_test()`, ...).  Each goes on its **variable's block**:
#' the row of its level when it has one, else the block's first row as the
#' table is sorted.  Nothing is computed; the numbers are the ARD's.
#' A later `plan_compare()` replaces the earlier one as a whole: the last call
#' says every comparison column.
#'
#' @section Which row a comparison stands on:
#' On the row of its variable and of the row keys it has.  With `variable`
#' among the **column keys** (value and change side by side) a row is no one
#' variable's: a comparison then stands on the row of its row keys (the
#' parameter, the visit), and only in a cell no other comparison has.
#' \itemize{
#'   \item \strong{Several lines a row block} (n, Mean, Median): a plain template goes
#'     on the first line; `cell_rows()` names the lines, `cell_rows(Mean = , Median = )`
#'     puts each text on its own.
#'   \item \strong{Several blocks a page, or a block over two pages}: the comparison is
#'     placed before the table is cut into pages, and moves with its row.
#'   \item A comparison that lacks one of the row keys, names a line the table does not
#'     have, or finds its cell taken is not in the table: a warning names it and why.
#' }
#'
#' @section Package versions:
#' The difference of event rates between two arms of a hierarchical ARD
#' (the `"estimate"` records a table shows here, or sorts on with
#' `plan_sort("-estimate@soc")`) comes from
#' `cards::diff_ard_hierarchical()`, which cards has from 0.9.0.  The
#' minimum cards in DESCRIPTION, 0.7.0, does not have it; with that cards,
#' make those records yourself or install cards 0.9.0 or later.
#'
#' @param .plan A [table_plan()].  The dot keeps `p = `, the commonest
#'   column here, from being taken for it.
#' @param ... The columns, each named (the column's name, any name) and
#'   each what [plan_cells()] takes for one cell:
#'   \describe{
#'     \item{a template}{`p = "{p.value:.3f}"`, reading only the statistics
#'       it names.}
#'     \item{guards}{`p = c(p.value < 0.001 ~ "<0.001", "{p.value:.3f}")`.}
#'     \item{a map by context / kind / `default`}{a named vector:
#'       `p = c(stats_t_test = "{p.value:.3f}")` reads the t-test and leaves
#'       a Wilcoxon of the same variable (noted, as every record no column
#'       takes).  Two tests one column reads both of are an error, never
#'       one picked.}
#'     \item{[cell_rows()]}{lines: each goes on the variable's row of that
#'       label, so a p-value on one row only is `cell_rows("Mean (SD)" =
#'       "{p.value:.3f}")`.}
#'   }
#'   An unnamed vector of several templates is one cell, the first that
#'   the record's statistics fill winning (`c("a", "b")` is always `"a"`,
#'   which has no token).  A template with no token prints as written on
#'   the comparison's row, `p = "-"`.  `NULL`, `NA`, a number, `TRUE`, a factor,
#'   `character(0)` or a template that is `NA` stops at the call, naming
#'   the column: `"plan_compare(p = ) is a template, guards, a map by
#'   context or cell_rows(), not NA."`
#'
#'   A test whose record names no variable (`ard_stats_aov()`'s term) has
#'   no row; use `ard_stats_oneway_test()`.  The columns have no
#'   population: the header's `{col}` / `{n}` and its short rows leave them
#'   alone, so the header names them (`rtf_col_header(c(..., "p-value"))`).
#' @param by The column that splits the comparison records into columns,
#'   one a level (`by = "COMPARISON"`: each active arm against placebo, the
#'   ARD made by `ard_strata(.strata = COMPARISON)` over two-arm subsets).
#'   With several columns in `...` they are named `<level>____<column>`.
#'   `NULL`: one comparison a variable.
#' @param position Where the columns go: after the column key's (`"last"`,
#'   the default) or before them (`"first"`).
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb.
#' @examples
#' # Invented statistics: AGE by arm, and a t-test of the two arms (the
#' # record with no ARM)
#' st <- data.frame(
#'   ARM       = c(rep(c("Placebo", "Active"), each = 3), NA, NA, NA, NA),
#'   variable  = "AGE",
#'   context   = c(rep("summary", 6), rep("stats_t_test", 4)),
#'   .label    = NA,
#'   .kind     = "continuous",
#'   stat_name = c("N", "mean", "sd", "N", "mean", "sd",
#'                 "p.value", "estimate", "conf.low", "conf.high"),
#'   stat      = c(20, 61.2, 9.81, 20, 63.5, 10.2,
#'                 0.0312, -2.3, -4.4, -0.2))
#' p <- table_plan(st, cols = "ARM", rows = c(group = "variable")) |>
#'   plan_cells(continuous = c(n = "{N}",
#'                             "Mean (SD)" = "{mean:.1f} ({sd:.2f})"))
#'
#' # Minimal: the p-value, on the block's first row
#' p |> plan_compare(p = "{p.value:.3f}") |> plan_apply("table")
#'
#' # The difference with its CI and the p-value, both on the Mean row,
#' # a small p-value printed as "<0.001"
#' p |>
#'   plan_compare(
#'     diff = cell_rows("Mean (SD)" =
#'       "{estimate:.1f} ({conf.low:.1f}, {conf.high:.1f})"),
#'     p    = cell_rows("Mean (SD)" = c(p.value < 0.001 ~ "<0.001",
#'                                      "{p.value:.3f}"))) |>
#'   plan_apply("table")
#' @export
# `.plan`, not `plan`: an argument before `...` is matched by a prefix, and
# `p = ` -- the commonest column here -- would be taken for the plan.
plan_compare <- function(.plan, ..., by = NULL, position = c("last", "first")) {
  position <- match.arg(position)
  spec <- .ard_compare_spec(list(cols = list(...), by = by, position = position))
  .plan_layer(.plan, "compare", list(compare = spec))
}

# One record's statistics in named groups -- its N in one column, its rate
# and interval in the next -- which `cols` / `rows` name as `.stat_group`
# (#619): the mutate() a table needed before table_plan() is a layer.
#' Split one record's statistics into named groups
#'
#' `plan_stat_groups()` puts the statistics of one record into named
#' groups --- its N in one, its rate and interval in another --- and gives
#' each row of the ARD its group in the key `.stat_group`, which
#' `table_plan(cols = )` or `rows = ` names like any other key.  So one
#' analysis lays out as **n rows x m columns** without a `mutate()` of
#' `variable` before [table_plan()]: the groups go across (`cols =
#' c("ARM", ".stat_group")`) or down (`rows = c(..., stat = ".stat_group")`),
#' and [plan_cells()] keys a template by a group's name.
#'
#' @param .plan A [table_plan()].
#' @param ... The groups, each named, the value the statistics in it:
#'   `n = "N", orr_ci = c("n", "estimate", "conf.low", "conf.high")`.  A
#'   statistic in no group is not read (and noted).  Down the rows the
#'   groups come in the data's order; [plan_levels()] (`.stat_group = `)
#'   orders them.  With [cell_rows()] or named templates for the rows inside
#'   a cell, a group with fewer rows leaves the rest empty, aligned row by
#'   row.  A later call replaces the groups whole.
#' @param .variables The variables whose records are split into the groups;
#'   `NULL` (default): all.
#' @param .others The group the other variables' records go to **whole**,
#'   every statistic with them --- so a block of SEX's n (%) is not pulled
#'   into a response rate's groups by its `n`.  `NULL` (default): none.
#'   `.others` needs `.variables`.
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb; [plan_cells()] for how a template
#'   is chosen for a group.
#' @examples
#' # Invented response rates: one record per arm, with its N, the number of
#' # responders, the rate and its 95% CI
#' orr <- data.frame(
#'   ARM       = rep(c("Placebo", "Active"), each = 5),
#'   variable  = "RESP",
#'   .label    = "Responders",
#'   .kind     = "categorical",
#'   stat_name = rep(c("N", "n", "estimate", "conf.low", "conf.high"), 2),
#'   stat      = c(40, 8, 0.20, 0.09, 0.36, 41, 17, 0.415, 0.263, 0.579))
#'
#' # Minimal: each arm's N in one column and n (%) in the next
#' table_plan(orr, cols = c("ARM", ".stat_group"), rows = c(group = "variable")) |>
#'   plan_stat_groups(N = "N", rate = c("n", "estimate")) |>
#'   plan_cells(N = "{N}", rate = "{n} ({estimate:.1f%})", notes = FALSE) |>
#'   plan_apply("table")
#'
#' # The same record down the rows: the rate first, then its CI
#' table_plan(orr, cols = "ARM",
#'            rows = c(group = "variable", stat = ".stat_group")) |>
#'   plan_stat_groups(ci = c("conf.low", "conf.high"),
#'                    rate = c("n", "estimate")) |>
#'   plan_levels(.stat_group = c(rate = "n (%)", ci = "95% CI")) |>
#'   plan_cells(rate = "{n} ({estimate:.1f%})",
#'              ci   = "({conf.low:.1f%}, {conf.high:.1f%})",
#'              notes = FALSE) |>
#'   plan_apply("table")
#' @export
plan_stat_groups <- function(.plan, ..., .variables = NULL, .others = NULL) {
  g <- c(list(...), list(.variables = .variables, .others = .others))
  g <- g[!vapply(g, is.null, logical(1L))]
  .ard_stat_groups(g)
  .ard_stat_groups_opts(g)
  .plan_layer(.plan, "stat_groups", list(stat_groups = g))
}

#' Keep columns out of the printed table
#'
#' `plan_hide()` names the columns that do their work without being
#' printed: a sort carrier, the key a page break reads, an identifier a
#' style condition tests.  The column stays in the table until the pages
#' are made, so the other verbs can still read it; it is
#' `as_rtftables(drop_cols = )`.  A column that a verb already needs ---
#' a page key, a sort key --- is hidden more simply by that verb's own
#' `keep = FALSE`.
#'
#' @param .plan A [table_plan()].
#' @param ... The names of the columns not printed, as strings or character
#'   vectors.  A position among the printed columns (`row_title`,
#'   `collapse`, unnamed `widths`) leaves a hidden column out.
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb.
#' @examples
#' # A finished table with the visit's number beside its name
#' vs <- data.frame(
#'   VISITNUM = c(3, 1, 2),
#'   Visit    = c("Week 8", "Baseline", "Week 4"),
#'   Placebo  = c("128.4", "131.2", "129.9"),
#'   Active   = c("121.7", "130.8", "125.3"))
#'
#' # Minimal: the number is not printed
#' table_plan(vs) |> plan_hide("VISITNUM") |> plan_apply()
#'
#' # The number still orders the visits, then stays out of sight
#' table_plan(vs) |>
#'   plan_sort("VISITNUM") |>
#'   plan_hide("VISITNUM") |>
#'   plan_titles("Systolic blood pressure (mmHg), mean") |>
#'   plan_apply()
#' @export
plan_hide <- function(.plan, ...) {
  cols <- unlist(list(...), use.names = FALSE)
  .plan_layer(.plan, "hide", list(drop_cols = cols))
}

# ONE sort, because there is only one question: what order are the
# rows in.  Which machinery answers it is not the author's problem --
# a plan with an ARD half sorts before the cells are filled, where the
# statistics are still there to sort ON (`-n`, `.overall`, `.depth`),
# and a plan over a finished table sorts the table.  Two verbs for
# that would be the same duplication the roles just lost.
#' Put the rows in order
#'
#' `plan_sort()` says the order of the rows: by the values of columns, or
#' by frequency.  On a plan with an ARD half it sorts before the cells are
#' filled, while the statistics are still there to sort on (`-n`, the
#' most frequent first); on a plan of a finished table or a listing it
#' sorts the table.  It is one verb whichever of the two does the work.
#'
#' @param .plan A [table_plan()].
#' @param ... The sort keys in priority order, each a string; a leading
#'   `-` sorts descending, ties go to the keys that follow.  They are
#'   [widen_ard()]'s `sort`, where each form is described in full:
#'   \describe{
#'     \item{a column}{a row key or the label column by its output name
#'       (`"label"`); on a finished table or a listing, any column
#'       (`"USUBJID"`).}
#'     \item{a statistic}{`"-n"`: that statistic totalled across the
#'       columns, the most frequent first.}
#'     \item{`"<stat>[<col>]"`}{the statistic in **one** column:
#'       `"-n[Active]"`, `"-n[Total]"`.}
#'     \item{`"<stat>@<key>"`}{the statistic of the group's own row,
#'       carried to every row of the group: `"-n@soc"` orders the SOCs by
#'       their own count and keeps each SOC's PTs with it.}
#'     \item{`"max(<stat>)"`, `"min(<stat>)"`}{the largest (smallest)
#'       value across the columns instead of the total: `"-max(n)"`.}
#'     \item{`"levels(<key>)"`}{the values [plan_levels()] names for that
#'       key first, in its order.}
#'     \item{`".overall"`, `".depth"`}{the overall rows first; a level's
#'       own row before the rows nested under it.}
#'   }
#'   One logical is `widen_ard(sort = )` as it is: `TRUE` brings a key's
#'   separate blocks together, `FALSE` moves only what an order declares.
#' @param stat The statistic totalled into `.sort_stat` for a frequency
#'   order (`widen_ard(sort_stat = )`), one name, e.g. `stat = "n"`.
#' @param keep `TRUE` or `FALSE`; `FALSE` also hides the sort keys that are columns: a sort
#'   carrier needed and not wanted.  Names that are not columns (a
#'   statistic, `".depth"`) are ignored rather than refused.  Left out
#'   (`NULL`): `TRUE`, or what an earlier `plan_sort()` said -- a later call
#'   that leaves it out keeps it.
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb.
#' @examples
#' ae <- data.frame(
#'   ARM       = rep(c("Placebo", "Active"), each = 4),
#'   variable  = "AEDECOD",
#'   .label    = rep(c("Headache", "Nausea", "Dizziness", "Rash"), 2),
#'   .kind     = "categorical",
#'   stat_name = "n",
#'   stat      = c(3, 1, 0, 2, 6, 4, 1, 0))
#' p <- table_plan(ae, cols = "ARM", rows = c(group = "variable")) |>
#'   plan_cells(categorical = "{n}")
#'
#' # Minimal: the most frequent term first, over both arms
#' p |> plan_sort("-n") |> plan_apply("table")
#'
#' # Ordered by the active arm's count, ties alphabetical
#' p |> plan_sort("-n[Active]", "label") |> plan_apply("table")
#'
#' # On a listing it sorts the records
#' recs <- data.frame(USUBJID = c("01-002", "01-001", "01-001"),
#'                    AETERM  = c("Fatigue", "Nausea", "Headache"))
#' pages <- table_plan(recs) |>
#'   plan_sort("USUBJID", "AETERM") |>
#'   plan_listing(listing_col("USUBJID", label = "Subject"),
#'                listing_col("AETERM", label = "Adverse event")) |>
#'   plan_apply()
#' pages[[1]]
#' @export
plan_sort <- function(.plan, ..., stat = NULL, keep = NULL) {
  v <- list(...)
  keys <- if (length(v) == 1L && is.logical(v[[1L]])) v[[1L]]
          else unlist(v, use.names = FALSE)
  # (NA and "yes" used to be read as TRUE, two statistics as the first)
  # NULL is left out: TRUE, or an earlier call's value (.plan_resolve())
  if (!is.null(keep) && (!is.logical(keep) || length(keep) != 1L || is.na(keep))) {
    .ard_stop("plan_sort(keep = ) is TRUE (the sort keys stay) or FALSE (hide them).")
  }
  if (!is.null(stat) && (!is.character(stat) || length(stat) != 1L ||
                         is.na(stat) || !nzchar(stat))) {
    .ard_stop("plan_sort(stat = ) is one statistic's name, e.g. \"n\", or NULL.")
  }
  .plan_layer(.plan, "sort",
              list(sort = keys, sort_stat = stat, .keep = keep))
}

# Is there anything to spread?  A finished table and a listing have no
# statistics, so the ARD-side arguments have nowhere to go.
.plan_ard_half <- function(plan) {
  !identical(plan$kind, "wide") && !length(.plan_of(plan, "listing"))
}

#' Say what a table with no events shows
#'
#' `plan_empty()` gives an empty table a row that says so --- `"No subjects
#' met the criteria."` --- and, if asked, a footnote.  A table is empty
#' when it has no body row (every row filtered out by [plan_filter()], or
#' none in the data) or when its overall row is 0 in every column; a table
#' that is not empty is as it was.  So one plan serves a study whether or
#' not the events happened.  A 0-row ARD (no record at all) is such a table:
#' its columns are the values [plan_levels()] gives the column key (the label
#' column alone without), and the row says it is empty.
#'
#' @param .plan A [table_plan()].
#' @param text The row's text, one string, in the row label column (the
#'   first column when there is none); `NULL` for no row.  Left out: the
#'   default sentence, or what an earlier `plan_empty()` said -- a later
#'   call that leaves it out keeps it.
#' @param when When the table is empty (left out, `NULL`: `"auto"`, or
#'   what an earlier `plan_empty()` said):
#'   \describe{
#'     \item{`"auto"`}{either of the two below.}
#'     \item{`"no_rows"`}{no body row, after [plan_filter()].}
#'     \item{`"overall_zero"`}{its overall row (`normalize_ard(overall = )`)
#'       is 0 in every column.}
#'     \item{`"all_zero"`}{no body row, or every count is 0 in every
#'       column: the `n` of the categorical rows and the `N` of the
#'       continuous ones (a summary table, which has no overall row).  A
#'       table with no such count is not empty.  Not part of `"auto"`.}
#'     \item{`TRUE` or `FALSE`}{the caller's own judgment, made from
#'       what the table does not show (such as the number of subjects with
#'       a record, which the caller keeps out of the table): `TRUE` the
#'       table or listing is empty, whatever its rows; `FALSE` it is never
#'       empty, even with no body row (no sentence, no footnote).  One
#'       value; `NA` or several stop.}
#'   }
#' @param position Where the row goes: `"last"` (after the rows: the
#'   overall row's 0 stays), `"first"` or `"replace"` (the row alone).
#'   A sentence that stands alone (`"replace"`, or no other row: a listing
#'   of no record) is the table with no column header: a rule under the
#'   titles and the sentence, one cell across the table's columns, so every
#'   empty table looks the same; titles, footnotes, page header and footer
#'   stay.  Beside other rows it is in the label column, under the header.
#'   Left out (`NULL`): `"last"`, or what an earlier `plan_empty()` said.
#' @param footnote A line added to the table's footnotes when it is empty,
#'   after any [plan_footnotes()]; `NULL` (default) none.
#' @param border_top A rule on top of the sentence's row, on an empty table
#'   only (a table that is not empty is unchanged).  Left out (`NULL`): a rule when the sentence stands alone
#'   (`position = "replace"`, or no other row: a listing of no record), or
#'   what an earlier `plan_empty()` said; `TRUE` always; `FALSE` never.
#' @param align The sentence's alignment in its one cell across the table
#'   when it stands alone: `"left"`, `"center"` or `"right"`.  Left out
#'   (`NULL`): `"center"`, or what an earlier `plan_empty()` said.  Beside
#'   other rows the sentence is in the label column, aligned as it is.
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb; [plan_is_empty()] to ask whether a
#'   resolved plan came out empty.
#' @examples
#' # Invented counts: no subject had a serious adverse event
#' sae <- data.frame(ARM = c("Placebo", "Active"),
#'                   .label = "Any serious adverse event", .overall = TRUE,
#'                   .kind = "categorical", stat_name = "n", stat = 0)
#'
#' # Minimal: the 0 row, then the sentence
#' table_plan(sae, cols = "ARM") |>
#'   plan_cells(categorical = "{n}") |>
#'   plan_empty() |>
#'   plan_apply("table")
#'
#' # A table of the events seen in 5 or more subjects of an arm, where
#' # none was: the study's sentence and a footnote saying why
#' ae <- data.frame(
#'   ARM       = rep(c("Placebo", "Active"), 3),
#'   .label    = rep(c("Any adverse event", "Headache", "Rash"), each = 2),
#'   .overall  = rep(c(TRUE, FALSE, FALSE), each = 2),
#'   .kind     = "categorical", stat_name = "n",
#'   stat      = c(3, 4, 2, 3, 1, 1))
#' pages <- table_plan(ae, cols = "ARM") |>
#'   plan_cells(categorical = "{n}", notes = FALSE) |>
#'   plan_filter(n >= 5) |>
#'   plan_stub(name = "Adverse event") |>
#'   plan_empty("No event reached 5 subjects in an arm.",
#'              footnote = "Events in 5 or more subjects of an arm are shown.") |>
#'   plan_apply()
#' pages[[1]]
#' @export
plan_empty <- function(.plan, text = "No subjects met the criteria.",
                       when = NULL, position = NULL, footnote = NULL,
                       border_top = NULL, align = NULL) {
  # left out, each is an earlier call's value or its default, applied
  # where the layers are resolved (.plan_resolve()).  `text` keeps its
  # default in the signature, because NULL there means "no row".
  # (TRUE or FALSE: the caller has judged, from what the table does not
  # show -- a count of the records -- whether the table is empty)
  if (is.logical(when)) {
    if (length(when) != 1L || is.na(when)) {
      .ard_stop(paste0("plan_empty(when = ) is \"auto\", \"no_rows\", \"overall_zero\", ",
                       "\"all_zero\", or one TRUE or FALSE (the caller's judgment), not NA ",
                       "or several values."))
    }
  } else if (!is.null(when)) {
    when <- match.arg(when, c("auto", "no_rows", "overall_zero", "all_zero"))
  }
  if (!is.null(position)) position <- match.arg(position, c("last", "first", "replace"))
  given <- !missing(text)
  if (!is.null(text) && (!is.character(text) || length(text) != 1L || is.na(text))) {
    .ard_stop("plan_empty(text = ) is one string, or NULL for no row.")
  }
  if (!is.null(footnote) && (!is.character(footnote) || !length(footnote))) {
    .ard_stop("plan_empty(footnote = ) is the footnote's text, or NULL.")
  }
  if (!is.null(border_top) && (!is.logical(border_top) || length(border_top) != 1L ||
                               is.na(border_top))) {
    .ard_stop("plan_empty(border_top = ) is TRUE, FALSE, or NULL for when the sentence stands alone.")
  }
  if (!is.null(align)) {
    if (!is.character(align) || length(align) != 1L || !align %in% c("left", "center", "right")) {
      .ard_stop("plan_empty(align = ) is \"left\", \"center\" or \"right\", or NULL (centred).")
    }
  }
  .plan_layer(.plan, "empty", list(text = if (given) text, when = when,
                                   position = position, footnote = footnote,
                                   border_top = border_top, align = align,
                                   .no_text = if (given) is.null(text)))
}

#' Did a plan's table come out empty?
#'
#' `plan_is_empty()` reports rtfreporter's own judgment of whether a table
#' or listing came out empty under [plan_empty()]: the same one that decides
#' whether the sentence row and the footnote are added.  So a caller that
#' only needs to know "was there anything to report?" does not have to
#' re-derive it from the data (a row count differs from it: the overall
#' row of a table of no events is a row).
#'
#' The judgment is made when the plan is resolved, by [plan_apply()]
#' at the stage `"table"` or `"pages"`, and kept on the plan
#' object it was made on.  Ask that same object, after the call: a plan
#' changed by another verb afterwards is a new plan and has
#' not been resolved.
#'
#' @param .plan A [table_plan()].
#' @return `TRUE` when the plan has been resolved and its table is empty
#'   as `plan_empty(when = )` says (a table with no body row, or whose
#'   overall row is 0 in every column; a listing with no record); `FALSE`
#'   when it has been resolved and is not empty.  `NA` when the plan has no
#'   [plan_empty()], or has not been resolved yet (or only to a stage
#'   before the table, `"input"` or `"args"`).
#' @seealso [plan_empty()], [plan_apply()]
#' @examples
#' # Invented counts: no subject had a serious adverse event
#' sae <- data.frame(ARM = c("Placebo", "Active"),
#'                   .label = "Any serious adverse event", .overall = TRUE,
#'                   .kind = "categorical", stat_name = "n", stat = 0)
#' p <- table_plan(sae, cols = "ARM") |>
#'   plan_cells(categorical = "{n}") |>
#'   plan_empty()
#'
#' plan_is_empty(p)            # NA: not resolved yet
#' plan_apply(p)
#' plan_is_empty(p)            # TRUE: the overall row is 0 in every column
#' @export
plan_is_empty <- function(.plan) {
  if (!inherits(.plan, "table_plan")) {
    .ard_stop("plan_is_empty(): expected a table_plan.")
  }
  if (!length(.plan_of(.plan, "empty"))) return(NA)
  v <- .plan$cache$empty
  if (is.null(v)) NA else isTRUE(v)
}

#' Say where the blank rows go
#'
#' `plan_blanks()` places the blank separator rows: between the row groups,
#' after each record of a listing, at the top or bottom of every page, or
#' at positions given.  They are added after the page split, so by default
#' they do not count toward a row budget ([plan_paginate_rows()]); `counted
#' = TRUE` makes the budget mean the rows the page prints.  The rows are
#' kept as positions on each page (`pages[[1]]$blank_rows`) and appear when
#' the page is rendered.
#'
#' @param .plan A [table_plan()].
#' @param where Where blank rows go in the body, `as_rtftables(blank_rows
#'   = )`:
#'   \describe{
#'     \item{`"between_groups"`}{at every change of group, as
#'       [plan_row_group()] finds it.}
#'     \item{`"records"`}{after each record of a listing
#'       (`listing_spec(blank_row = TRUE)`).}
#'     \item{`"none"`}{none: a listing's records follow each other with no
#'       blank row between them (`blank_row = FALSE`).}
#'     \item{positions}{an integer vector, a blank row after each given row;
#'       `0` before the first, `-1` after the last.  The positions count
#'       rows of the whole body, not of each page: a blank goes after that
#'       body row on the page it lands on, once, and one after a row that
#'       ends a page stays at that page's foot (not carried to the next).
#'       A fraction or a
#'       position past the body's last row stops at [plan_apply()], naming
#'       the positions, as `as_rtftables(blank_rows = )` does.}
#'     \item{a rule}{a [blank_rows_by_change()] or [blank_rows_by_rule()]
#'       object, or a `list()` combining any of these.}
#'   }
#' @param first,last `TRUE` adds one blank row at the top (`first`) or the
#'   bottom (`last`) of every page, `as_rtftables()`'s `blank_row_first` /
#'   `blank_row_end`.  On a listing `first = FALSE` takes away the one the
#'   multiline type puts at the top of each page.
#' @param counted `TRUE` counts the blank rows toward `max_rows`,
#'   `as_rtftables(count_blank_rows = )`; `FALSE` (default) does not, so a
#'   printed page can be taller than `max_rows`.
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb.
#' @examples
#' st <- data.frame(
#'   ARM       = rep(c("Placebo", "Active"), each = 3),
#'   variable  = rep(c("AGE", "SEX", "SEX"), 2),
#'   .label    = rep(c(NA, "F", "M"), 2),
#'   .kind     = rep(c("continuous", "categorical", "categorical"), 2),
#'   stat_name = rep(c("mean", "n", "n"), 2),
#'   stat      = c(61.2, 12, 8, 63.5, 9, 11))
#' p <- table_plan(st, cols = "ARM", rows = c(group = "variable")) |>
#'   plan_cells(continuous = c(Mean = "{mean:.1f}"), categorical = "{n}") |>
#'   plan_labels(AGE = "Age (years)", SEX = "Sex") |>
#'   plan_stub(name = "Characteristic")
#'
#' # Minimal: a blank row between the two blocks (after printed row 2)
#' pages <- p |> plan_blanks(where = "between_groups") |> plan_apply()
#' pages[[1]]$blank_rows
#'
#' # The same, with one more at the top and the bottom of the page
#' pages <- p |>
#'   plan_blanks(where = "between_groups", first = TRUE, last = TRUE) |>
#'   plan_apply()
#' pages[[1]]$blank_rows
#'
#' # A listing puts one after each record; a compact one puts none
#' recs <- data.frame(USUBJID = c("01-001", "01-001", "01-002"),
#'                    AETERM  = c("Headache", "Nausea", "Fatigue"))
#' table_plan(recs) |>
#'   plan_listing(listing_col("USUBJID", label = "Subject"),
#'                listing_col("AETERM", label = "Adverse event")) |>
#'   plan_blanks(where = "none") |>
#'   plan_apply()
#' @export
plan_blanks <- function(.plan, where = NULL, first = NULL, last = NULL,
                        counted = NULL) {
  .plan_layer(.plan, "blanks",
              list(blank_rows = where, blank_row_first = first,
                   blank_row_end = last, count_blank_rows = counted))
}

#' Cut the pages by a row budget
#'
#' `plan_paginate_rows()` is the **row** axis of pagination: how many body
#' rows a page holds and what a page break may cut --- a group kept whole,
#' or cut with a continuation label.  With `page_by` the body is first
#' partitioned by the value of a column (a period, a cohort), each value a
#' page named after it, and the row budget applies within one partition.
#' A page per value with no row budget is [plan_paginate_group()]; the
#' column axis is [plan_paginate_cols()].
#'
#' @param .plan A [table_plan()].
#' @param max_rows The most body rows a page holds, for the
#'   `"group_safe"` and `"group_force"` splits (which need it).  Given with
#'   the split left out, the split is `"group_safe"` (a listing's is left
#'   to [as_rtftables()], which does the same on its record column); with
#'   a split that has no row budget (`"none"`, `"rows"`, a page per value)
#'   it stops.  Blank rows count only with `plan_blanks(counted = TRUE)`.
#' @param split How a page break is placed, `as_rtftables(split = )`:
#'   \describe{
#'     \item{`"none"`}{one page; the default when `max_rows` is not given
#'       (with `max_rows` alone the default is `"group_safe"`).  Written
#'       out with `max_rows` it stops: the budget would have nothing to cut.}
#'     \item{`"group_safe"`}{whole groups to a page: a group that does not
#'       fit starts the next page; one longer than a page is cut, with a
#'       continuation label.}
#'     \item{`"group_force"`}{a cut every `max_rows` rows wherever it falls,
#'       a group straddling it continued on the next page; only
#'       `min_group_rows` pulls a cut back.}
#'     \item{`"rows"`}{a cut before each row of `break_before`.}
#'     \item{a function}{a split of your own, as [as_rtftables()] takes it.}
#'   }
#' @param break_before With `split = "rows"`: the row positions to cut
#'   before, `as_rtftables(split_rows = )`.
#' @param min_group_rows Widow / orphan control, `as_rtftables(min_group_rows = )`
#'   (default `2`; `0` turns it off).  A group that starts on a page with fewer
#'   than this many rows **after its first row** (its heading, in a
#'   value-grouped column the row that opens the group) moves whole to the
#'   next page; a cut inside a group is pulled back so at least this many of
#'   its rows go on to the next page.
#' @param cont_label The text added to a group's heading on the page it is
#'   continued on, `as_rtftables(cont_label = )`; in an indented table of three
#'   or more levels also to the headings inside the group that go on.
#' @param page_by The column(s) whose value partitions the body **first**,
#'   each value a page named after it, `as_rtftables(page_by = )`; the
#'   settings above then apply within one partition.  The BY column is
#'   printed unless hidden ([plan_hide()]); it is a page key, never a row
#'   group.
#' @param heading,heading_at With `page_by`: the BY page's name as a
#'   template and where it prints, as [plan_paginate_group()]'s.  With one
#'   `page_by` column `{value}` is its value; with several the heading
#'   carries a token for each column by its name, `"Analyte: {ANALYTE}"`,
#'   and no `{value}`.
#' @param na_label With `page_by`: the text a **blank** BY value (`""` or
#'   `NA`) prints as in the page's heading (`{value}`, a `{<column>}`) and in
#'   its name.  The default `NULL` is the empty text, so a template
#'   `"Severity: {value}"` prints `"Severity: "`.  Like `cont_label`, a text
#'   of the page, and like `na`, the text of a missing value.
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb; [as_rtftables()] for the splits
#'   in full.
#' @examples
#' # Invented records of twelve subjects
#' subj <- data.frame(Subject = sprintf("01-%03d", 1:12),
#'                    Age = c(61, 58, 70, 66, 54, 49, 73, 62, 68, 57, 60, 71))
#'
#' # Minimal: five rows a page
#' pages <- table_plan(subj) |>
#'   plan_paginate_rows(max_rows = 5, split = "group_force") |>
#'   plan_apply()
#' vapply(pages, function(pg) nrow(pg$data), integer(1))
#'
#' # A laboratory value over two periods: a page per period, each named
#' # after it, cut every two rows; the period itself is not printed
#' lab <- data.frame(
#'   Period  = rep(c("Period 1", "Period 2"), each = 4),
#'   Subject = rep(sprintf("01-%03d", 1:4), 2),
#'   ALT     = c(22, 25, 31, 19, 24, 27, 29, 20))
#' pages <- table_plan(lab) |>
#'   plan_paginate_rows(max_rows = 2, split = "group_force",
#'                      page_by = "Period", heading = "{value}",
#'                      heading_at = "title") |>
#'   plan_hide("Period") |>
#'   plan_apply()
#' length(pages)
#' pages[[2]]
#' @export
# The ROW axis.  A page per value of a column, with no row budget, is the
# group axis, plan_paginate_group().  `page_by` is the one thing here that
# is not a row cut: the BY column(s) that partition the body FIRST, each
# value a page named after it, the row settings above then applying
# within one partition (a period, a cohort) -- as_rtftables(page_by = ),
# where it is also documented with the row pagination it scopes.  It is
# here, not on plan_paginate_group(), because it is what lets a row budget
# and a value split live together: a value split alone makes one page per
# value however long it is.
plan_paginate_rows <- function(.plan, max_rows = NULL, split = NULL,
                               break_before = NULL, min_group_rows = NULL,
                               cont_label = NULL, page_by = NULL,
                               heading = NULL, heading_at = NULL,
                               na_label = NULL) {
  .plan_check_heading(heading, "plan_paginate_rows")
  if (!is.null(na_label) && (!is.character(na_label) || length(na_label) != 1L ||
                             is.na(na_label))) {
    .ard_stop('plan_paginate_rows(na_label = ) is one text: "Not coded".')
  }
  if (!is.null(na_label) && !length(page_by)) {
    .ard_stop(paste0("plan_paginate_rows(na_label = ) names the BY page of a ",
                     "blank value: give `page_by`."))
  }
  if (!is.null(heading) && (length(page_by) != 1L)) {
    # several page_by columns: the heading names each by its own token
    # ("Analyte: {ANALYTE}\nGroup: {RENALGR}"), never `{value}`
    toks <- .text_tokens(heading)
    if (!length(page_by) || !all(page_by %in% toks) || "value" %in% toks) {
      .ard_stop(paste0(
        "plan_paginate_rows(heading = ) names the BY pages: with one `page_by` ",
        "column, `{value}`\n  is its value; with several, the heading carries ",
        "a token for each column:\n",
        "    heading = \"Analyte: {ANALYTE}\\nRenal Function Group: {RENALGR}\""))
    }
  }
  heading_at <- .plan_check_heading_at(heading_at, "plan_paginate_rows")
  if (!is.null(heading_at) && !length(page_by)) {
    .ard_stop(paste0("plan_paginate_rows(heading_at = ) says where the BY pages' ",
                     "names print: give `page_by`."))
  }
  .plan_layer(.plan, "pages",
              list(max_rows = max_rows, split = split,
                   split_rows = break_before,
                   min_group_rows = min_group_rows,
                   cont_label = cont_label, page_by = page_by,
                   .heading = heading, .heading_at = heading_at,
                   .na_label = na_label))
}

# The WHOLE-table settings, listed.  Everything a table has per column or
# per cell is another verb's (plan_columns(), plan_cell_style(),
# plan_col_header(), plan_blanks()), so what is left is short enough to
# name -- and a name that is written here is checked here.  The rules of
# one kind of row are `border_header` ... `border_last_row`, the names
# rtf_table_style() gives them.
#' Set the look of the whole table
#'
#' `plan_style()` gives the settings that belong to the **whole table**:
#' its rules, font, row heights, padding and width, and the default look
#' of the header and the body.  The arguments keep the names [rtftable()],
#' [as_rtftables()] and [rtf_table_style()] give them.  What a table has
#' per column or per cell is another verb's --- [plan_columns()],
#' [plan_cell_style()], [plan_col_header()], [plan_blanks()] --- so this
#' list is the whole of it.
#'
#' @param .plan A [table_plan()].
#' @param border The table's rules, [rtftable()]'s `border`: `"tfl"` (the
#'   clinical preset), `"none"`, or an [rtf_border()] object.  Given with
#'   the `border_*` zones below (in this call or another), the preset is
#'   the start and each zone is merged onto its zone side by side, as
#'   [style_zone()] merges: `border = "tfl", border_last_row =
#'   rtf_border(bottom = TRUE)` is the clinical rules with a rule under the
#'   last row.  A side a zone leaves `NULL` keeps the preset's.  A
#'   whole-table [rtf_border()] is expanded by [rtftable()] first and the
#'   zones merged onto that, the pages `style_zone()` gives.  Given with
#'   the look fields (`header_bold`, `align`, ...), the preset's rules stay
#'   the table's, and so they do with `border_group`, which adds a rule
#'   under each group; with no `border` and no zone of the table's rows,
#'   the default `"tfl"` keeps its rules the same way.
#' @param border_header,border_spanning,border_body,border_first_row,border_last_row
#'   The rules of one kind of row (the column header, a spanning header
#'   row, the body, its first and its last row), each an [rtf_border()], by
#'   the names [rtf_table_style()] gives them.
#' @param border_group An [rtf_border()] drawn under the **last row of
#'   each row group**, the groups [plan_row_group()]'s `mode` finds.  A
#'   plan with no `plan_row_group()` has no groups, so nothing is drawn.
#'   `NULL` (the default) draws nothing, and the table has no
#'   such rule.  It is one
#'   of the `border_*` zones, and goes with `border` as they do.
#'   The rule goes to the group's last body row, not to a blank row
#'   between groups, and a group cut by a page break has it under its
#'   real last row only, not at the break.  The last row of a page takes
#'   `border_last_row` when that is given: it wins, and the group rule is
#'   not written on that row, so there is no double line.  The table's
#'   final row ends the last group: with no `border_last_row` it takes
#'   the group rule like any other group's.  A table with no groups, or
#'   one, changes nothing.
#' @param align_count_pct `as_rtftables(align_count_pct = )`: `TRUE`
#'   realigns `"n (xx.x)"` cells to one width before the pages are cut, or
#'   the name of another built-in cell format (`"count_paren"`, ...).
#' @param font,font_size_half_points The table's font family (`"Arial"`;
#'   a named vector gives one a script slot) and size in half-points.
#'   `NULL` takes the document's.
#' @param row_height_twips,row_height_exact,header_row_height_twips,blank_row_height_twips
#'   The heights of the body rows, the header rows and the blank rows, in
#'   twips (1/1440 inch); `row_height_exact = TRUE` makes a height exact
#'   (clipped) rather than a minimum.
#' @param cell_padding_left_twips,cell_padding_right_twips The cells' left
#'   and right padding, in twips.
#' @param cell_padding_top_twips,cell_padding_bottom_twips The cells' top
#'   and bottom padding, in twips ([rtftable()]'s).
#' @param cell_valign The cells' vertical alignment: `"bottom"` (default),
#'   `"top"` or `"center"`.
#' @param table_align Where the table sits across the page: `"left"`
#'   (default), `"center"` or `"right"`.
#' @param table_width_twips,table_width_pct,table_width_pct_of_writable
#'   The table's width: in twips, as a percentage (0--100) or a fraction
#'   (0--1) of the writable page width.  Give one; if `table_width_twips` is
#'   given with a percentage, the twips win, and given both percentages,
#'   `table_width_pct` wins (as in [rtftable()]).
#' @param markup,blank_row_normalize [rtftable()]'s `markup` (the cell-text
#'   markup applied when the page is rendered, such as `"script"`) and
#'   `blank_row_normalize` (how blank rows are normalised then).
#' @param header_align,header_bold,header_italic The whole header's default
#'   look, [rtf_table_style()]'s fields.
#' @param align,bold,italic,underline The body's default look,
#'   [rtf_table_style()]'s fields.  One column or one cell is
#'   [plan_cell_style()].  The flags (`header_bold`, `header_italic`, `bold`,
#'   `italic`, `underline`) mean what they mean there: only `TRUE` turns the
#'   look on, and any other value, `NA` included, is the same as `FALSE`
#'   (not an error, as `row_height_exact = NA` is).  `align` and
#'   `header_align` must be `"left"`, `"center"` or `"right"`.
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb; [rtftable()] and
#'   [rtf_table_style()] for the settings in full.
#' @examples
#' tbl <- data.frame(
#'   Parameter = c("Subjects", "Age, mean (SD)", "Female, n (%)"),
#'   Placebo   = c("86", "75.2 (8.59)", "53 (61.6)"),
#'   Active    = c("84", "75.7 (8.29)", "50 (59.5)"))
#'
#' # Minimal: the clinical rules (a rule over and under the header, none
#' # under the last row)
#' pages <- table_plan(tbl) |> plan_style(border = "tfl") |> plan_apply()
#' class(pages[[1]]$border)
#'
#' # A house style: Arial 9 pt, taller rows, the table centred at 80% of
#' # the page width, its counts and percentages lined up
#' pages <- table_plan(tbl) |>
#'   plan_style(border = "tfl", font = "Arial", font_size_half_points = 18,
#'              row_height_twips = 300, table_align = "center",
#'              table_width_pct = 80, align_count_pct = TRUE) |>
#'   plan_apply()
#' pages[[1]][c("font", "font_size_half_points", "row_height_twips",
#'              "table_align", "table_width_pct_of_writable")]
#' @export
plan_style <- function(.plan, border = NULL, align_count_pct = NULL,
                       font = NULL, font_size_half_points = NULL,
                       row_height_twips = NULL, row_height_exact = NULL,
                       header_row_height_twips = NULL,
                       blank_row_height_twips = NULL,
                       cell_padding_left_twips = NULL,
                       cell_padding_right_twips = NULL,
                       cell_padding_top_twips = NULL,
                       cell_padding_bottom_twips = NULL, cell_valign = NULL,
                       table_align = NULL, markup = NULL,
                       blank_row_normalize = NULL,
                       border_header = NULL, border_spanning = NULL,
                       border_body = NULL, border_first_row = NULL,
                       border_last_row = NULL, border_group = NULL,
                       header_align = NULL, header_bold = NULL,
                       header_italic = NULL, align = NULL, bold = NULL,
                       italic = NULL, underline = NULL,
                       table_width_twips = NULL,
                       table_width_pct = NULL,
                       table_width_pct_of_writable = NULL) {
  zones <- list(border_header = border_header,
                border_spanning = border_spanning, border_body = border_body,
                border_first_row = border_first_row,
                border_last_row = border_last_row,
                border_group = border_group)
  zones <- zones[!vapply(zones, is.null, logical(1L))]
  # the table's default look, which rtf_table_style() carries by these
  # names; .plan_rtf_args() folds them into it with the border zones
  look <- list(.style_header_align = header_align,
               .style_header_bold = header_bold,
               .style_header_italic = header_italic, .style_align = align,
               .style_bold = bold, .style_italic = italic,
               .style_underline = underline)
  look <- look[!vapply(look, is.null, logical(1L))]
  # `border` with `border_*` (in one call or across calls) is a preset
  # with a zone or two changed: .plan_rtf_args() expands the preset and
  # merges each zone onto it side by side, as style_zone() does.
  .plan_layer(.plan, "style", c(
    list(border = border, align_count_pct = align_count_pct, font = font,
         font_size_half_points = font_size_half_points,
         row_height_twips = row_height_twips,
         row_height_exact = row_height_exact,
         header_row_height_twips = header_row_height_twips,
         blank_row_height_twips = blank_row_height_twips,
         cell_padding_left_twips = cell_padding_left_twips,
         cell_padding_right_twips = cell_padding_right_twips,
         cell_padding_top_twips = cell_padding_top_twips,
         cell_padding_bottom_twips = cell_padding_bottom_twips,
         cell_valign = cell_valign, table_align = table_align,
         markup = markup, blank_row_normalize = blank_row_normalize,
         table_width_twips = table_width_twips,
         table_width_pct = table_width_pct,
         table_width_pct_of_writable = table_width_pct_of_writable),
    zones, look))
}

# plan_col_header(lines = ): the header written a row at a time, a cell
# a name = its text, as one would read it --
#   list(c(row_label = "", .values = "{col}"),
#        c(row_label = "Characteristic", .values = "(N={n})"))
# -- turned into the cells of the data-frame form (the `col_header` sheet),
# so everything after it is the same.  `span`: "each" (a cell a column),
# "one" (one cell over the columns named) or a key's name (a cell per value
# of that key: a spanner); one for every cell, or a list as `lines` is, of
# a span a cell (named as the line's cells are).
.plan_header_lines <- function(lines, span = "each") {
  if (!is.list(lines) || !length(lines)) {
    .ard_stop("plan_col_header(lines = ) is a list, one element a header row: ",
              "list(c(row_label = \"\", .values = \"{col}\"), ...).")
  }
  if (is.list(span) && length(span) != length(lines)) {
    .ard_stop(sprintf(paste0(
      "plan_col_header(span = ) as a list has one element a header row; ",
      "`lines` has %d, `span` %d."), length(lines), length(span)))
  }
  rows <- list()
  for (i in seq_along(lines)) {
    ln <- lines[[i]]
    nm <- names(ln)
    if (!is.character(ln) || is.null(nm) || anyNA(nm) || !all(nzchar(nm))) {
      .ard_stop(sprintf(paste0(
        "plan_col_header(lines = ): row %d is a named character vector, a ",
        "cell a name (the columns it sits on: a name, .values, 3:5, ",
        "KEY = value) = its text."), i))
    }
    sp <- if (is.list(span)) span[[i]] else span
    for (j in seq_along(ln)) {
      s1 <- if (!is.null(names(sp)) && nm[j] %in% names(sp)) sp[[nm[j]]] else
        if (is.null(names(sp))) sp[[1L]] else "each"
      if (!is.character(s1) || length(s1) != 1L || is.na(s1)) {
        .ard_stop("plan_col_header(span = ) is \"each\", \"one\" or a key's name.")
      }
      rows[[length(rows) + 1L]] <- data.frame(
        line = i, cols = nm[j], text = if (is.na(ln[[j]])) "" else ln[[j]],
        span = if (identical(s1, "one")) NA_character_ else s1,
        stringsAsFactors = FALSE)
    }
  }
  do.call(rbind, rows)
}

# The header is a VALUE, not a set of fields: `rtf_col_header()` builds a
# whole object and there is nothing useful to merge field-wise.  A function
# is accepted too, and is called with the resolved `n`, which is
# how "(N=86)" reaches the header without being written down twice.
#' Declare the column header, and the numbers it prints
#'
#' `plan_col_header()` gives the column header, built with the same
#' [rtf_col_header()] as everywhere else (or a row at a time with `lines`),
#' and says what its `{tokens}` print: `{col}` the column, `{n}` the
#' column's population, read from the ARD or given.  A row shorter than
#' the table has its last cell repeated over the value columns, whose
#' names are not known until the table exists, so one header serves a
#' study with two arms or five.  It is a display verb: it runs on the
#' pages, as [set_col_header()].
#'
#' @param .plan A [table_plan()].
#' @param header The header, one of:
#'   \describe{
#'     \item{an [rtf_col_header()]}{the ordinary case.  Its cells may
#'       carry `{col}` (the column; with several `cols` keys the **leaf**,
#'       and `{col1}`, `{col2}`, ... the levels in order) and `{n}`.  A row
#'       already the right length, and a cell with no token, are
#'       untouched.}
#'     \item{a data frame of cells}{one row a cell, with the `col_header`
#'       sheet's columns (`line`, `cols`, `span`, `text`, borders ...),
#'       placed on each page's columns when it is made; how
#'       `tflspec::tfl_table_code()` writes a workbook's header.}
#'     \item{a function}{of the resolved `n` (and, with two arguments, the
#'       finished table), when the header has to be computed.}
#'   }
#'   The tokens a cell may use besides `{col}` and `{n}`: `{n:sum}`, the
#'   number totalled over the columns the cell covers (a spanner over one
#'   arm shows that arm's N, one over all of them the study total; a cell
#'   over several arms that says `{n}` stops and names this token), and
#'   `{n:<column>}`, the number of one named column
#'   (`"A={n:Placebo}"`).  `{n1}`, `{n2}`, ... name a depth of the keys: over
#'   an arm's Value and Change columns `{n1}` is the arm's number (`{n}`, the
#'   column's own, stops there).
#'   `print()` of the plan lists every token it offers, with its values;
#'   see also [plan_header_tokens()].
#' @param values What the `{tokens}` take.  A named list, **each name a
#'   token**; one value that is not a list is taken as `n`:
#'   \describe{
#'     \item{`list(n = TRUE)`}{(or `TRUE`) the population of each column,
#'       read from the ARD at every depth of the `cols` keys.  Only a
#'       number the ARD states as a population size is read, the first of:
#'       a total stated by group (`..ard_total_n..` keyed by the column,
#'       `cards::ard_strata(.by = TRT01A, .f = ~ cards::ard_total_n(.x))`);
#'       a cards sentinel's `N` (`ard_stack_hierarchical(over_variables =
#'       TRUE)`, the stack's denominator); the column variable's own
#'       tabulation (the `.key_own` rows [normalize_ard()] keeps from
#'       `ard_stack(.by = )`); an analysis `N` that is a denominator by
#'       construction or that two variables agree on.  So a header N that
#'       differs from the percentages' denominator is a total by group.
#'       What cannot be read prints `NA`, with one warning that says why.}
#'     \item{`list(n = "page")`, `list(n = "table")`}{for pages split by a
#'       group value ([plan_paginate_group()], or [plan_paginate_rows()] with
#'       one `page_by` key, every page cut from a value included): each
#'       page's own population
#'       (the ARD rows carrying the page key), or the analysis set's (the
#'       rows without it).  `list(n = "page", N = "table")` gives both, as
#'       `{n}` and `{N}`.  `n = TRUE` reads the page's, then the table's,
#'       and warns when both are stated and differ.}
#'     \item{numbers}{given by hand: a vector named by column key at any
#'       depth, `n = c(Placebo = 20, Active = 20)`, or one unnamed number
#'       for every cell.  After a workbook (`tflspec::tfl_table_plan()`) a
#'       later `plan_col_header(values = )` supplies the numbers and keeps
#'       the workbook's header.}
#'     \item{a function}{of the data, returning one of the above, for a
#'       number neither can find.}
#'     \item{more names}{further tokens: `list(n = TRUE, total = 254)`
#'       makes `{total}` print 254 in a spanner over each column's
#'       `{n}`.}
#'   }
#'   A **data frame** of per-page values is [set_col_header()]'s own
#'   `values`: one row per page key, a column per `{token}`.  The study
#'   total is never put in every column: it answers a one-column table and
#'   a cell over all the columns.  Keep the header consistent with the
#'   body: the percentages are over the denominator cards used.
#'
#'   A later `plan_col_header(values = )` replaces the earlier `values` as
#'   a whole: a token or column the later call leaves out is not kept.
#' @param header_sep [as_rtftables()]'s `header_sep`: the separator a plain
#'   table's column names are split on into spanning header rows.
#' @param col_header_align [rtftable()]'s `col_header_align`.
#' @param lines The header **a row at a time**, instead of `header`: a
#'   list, one element a header row (the top first), each a named character
#'   vector.  A cell's name is the columns it sits on (a column name,
#'   `.values` for every value column, a position or range such as `3:5`,
#'   or `KEY = value`), its value the text, with the same tokens:
#'   `list(c(label = "", .values = "{col}"), c(label = "Characteristic",
#'   .values = "(N={n})"))`.
#' @param span With `lines`: how a cell over several columns is made, one
#'   value for every cell or a list as `lines` is (each element the spans
#'   of that row's cells, named as its cells are):
#'   \describe{
#'     \item{`"each"`}{(default) a cell a column.}
#'     \item{`"one"`}{one cell over them all: a spanner.}
#'     \item{a key's name}{a cell per value of that key.}
#'   }
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb; [rtf_col_header()],
#'   [plan_header_tokens()], [plan_n_candidates()].
#' @examples
#' st <- data.frame(
#'   ARM       = rep(c("Placebo", "Active"), each = 2),
#'   variable  = "SEX",
#'   .label    = rep(c("F", "M"), 2),
#'   .kind     = "categorical",
#'   stat_name = "n",
#'   stat      = c(12, 8, 9, 11))
#' p <- table_plan(st, cols = "ARM", rows = c(group = "variable")) |>
#'   plan_cells(categorical = "{n}") |>
#'   plan_stub(name = "Characteristic")
#'
#' # Minimal: the stub's heading, then each arm's name (the row is short:
#' # "{col}" repeats over the value columns)
#' pages <- p |>
#'   plan_col_header(rtf_col_header(c("Characteristic", "{col}"))) |>
#'   plan_apply()
#' pages[[1]]
#'
#' # Each arm with its N (given here; an ARD from cards states them), and
#' # a spanner over both that totals them
#' pages <- p |>
#'   plan_col_header(
#'     values = list(n = c(Placebo = 20, Active = 20)),
#'     lines  = list(c(Characteristic = "", .values = "Treatment (N={n:sum})"),
#'                   c(Characteristic = "", .values = "{col}"),
#'                   c(Characteristic = "Characteristic", .values = "(N={n})")),
#'     span   = list("one", "each", "each")) |>
#'   plan_apply()
#' pages[[1]]
#' @export
# `n` lives here because the header is the only thing that uses it, and
# because it already knows which columns there are: `TRUE` means "the
# denominator each percentage used", read with the SAME `cols` and
# `levels` table_plan() was given, so nothing is written twice.  A
# function of the ARD covers a denominator pull_ard() cannot find; a
# named list covers a header that needs more than one.
# There is ONE way to write a header: rtf_col_header(), the same
# constructor as everywhere else.  What the plan adds is that its
# cells may carry `{col}` (the column) and `{n}` (that column's
# denominator), and that a row SHORTER than the table has its last
# cell repeated over the spread columns -- which is the only thing a
# function was ever needed for, since the columns are not known until
# the table exists.  A row that is already the right length, and a
# cell with no token in it, are untouched; a short row is an error
# today, so nothing that works now changes meaning.
# `values` is what the header's `{tokens}` take, in one argument:
# the populations the plan reads from the data (`list(n = TRUE)`,
# `list(n = "page", N = "table")`, numbers, a function), or a data frame
# of per-page values handed to set_col_header() as it is.
plan_col_header <- function(.plan, header = NULL, values = NULL,
                            header_sep = NULL, col_header_align = NULL,
                            lines = NULL, span = "each") {
  if (!is.null(lines)) {
    if (!is.null(header)) {
      .ard_stop("plan_col_header(): give the header once, as `header` or as `lines`.")
    }
    header <- .plan_header_lines(lines, span)
  }
  if (is.data.frame(header)) {
    # the `col_header` sheet's cells (one row a cell: `row`, `cols`, `text`,
    # `span` ...), resolved against each page's columns when it is made
    cells <- lapply(seq_len(nrow(header)), function(i)
      .plan_header_cell(header[i, , drop = FALSE]))
    txt <- vapply(cells, function(r) r[["text"]] %||% "", "")
    header <- structure(list(cells = cells), class = "plan_header_cells")
    # a `{n` in a text is what asks for a population at all
    if (is.null(values) && any(grepl("{n", txt, fixed = TRUE))) {
      values <- list(n = TRUE)
    }
  }
  if (!is.null(values) && !is.data.frame(values) && !is.list(values) &&
      !isTRUE(values)) {
    values <- list(n = values)
  }
  if (isTRUE(values)) values <- list(n = TRUE)
  # not `header_sep`: `hdr$header` would match it by partial name
  .plan_layer(.plan, "header", list(header = header, values = values,
                                   names_sep = header_sep,
                                   text_align = col_header_align))
}

# Widths by column NAME (a reordered table keeps them) and the columns
# whose numbers line up at the decimal point: the `columns` sheet.
#' Declare the columns: widths, decimal alignment and row titles
#'
#' `plan_columns()` declares the columns **of this table** by name:
#' their relative widths, the ones whose numbers line up at the decimal
#' point, the row-heading columns, and the separator several `cols` keys
#' are joined with.  Named by column, the settings follow a column when the
#' table is reordered or a study has more arms, and they are what a
#' workbook's `columns` sheet holds.  It is not [rtf_columns()], which
#' addresses the columns of finished pages by their printed names.
#'
#' @param .plan A [table_plan()].
#' @param widths The relative column widths, `rtftable(col_rel_width = )`.
#'   **Named by column** (`c(row_label = 5, .values = 2)`, `.values` for
#'   every value column) a reordered table keeps them; unnamed, they are one
#'   a column in order, as `col_rel_width` itself.  A name that is not a
#'   column of the table is skipped, with a warning that names it and the
#'   columns the table has (one set of widths can serve a one-arm and a
#'   two-arm table).  Each width is
#'   a positive finite number: `0`, a negative, `NA`, `Inf` or a string
#'   stops at `plan_columns()`.  A later `plan_columns(widths = )` replaces
#'   the earlier one as a whole: `c(AGE = 1200, SEX = 900)` followed by
#'   `c(AGE = 1500)` leaves the width of `AGE` only.  Say every width in
#'   one call.
#' @param decimal The columns whose numbers line up at the decimal point
#'   (`.values` for every value column), [set_decimal_split()]'s `cols`, by
#'   name.  A value that is not column names (`NA`, `""`, a number) stops at
#'   `plan_columns()`; a name that is not a column of the table stops when
#'   the plan is applied (a hidden column's name is
#'   allowed and changes nothing).
#' @param row_title The row-heading columns, `rtftable(row_title = )`, by
#'   name as `widths` are: a row key's name as `table_plan(rows = )` gives
#'   it, `.values` for every value column.  A position counts the
#'   **printed** columns: a key hidden with [plan_hide()] or taken out by
#'   `page_by` is left out.  Like `widths`, a later call replaces it as a
#'   whole.
#' @param auto_width `TRUE` sizes each column to its widest content,
#'   `as_rtftables(auto_width = )`.
#' @param sep The separator several `cols` keys are joined with in the
#'   value columns' names, `"____"` by default (`"Placebo____F"`).  The
#'   spanning header is built by splitting on it, so a key value that
#'   contains it is refused.
#' @param cell_format,column_widths_twips [as_rtftables()]'s `cell_format`
#'   (a formatter, or a list of them one a column) and [rtftable()]'s
#'   `column_widths_twips` (absolute widths), as they are.  A plan gives
#'   `column_widths_twips` or `widths`, not both.
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb; [plan_style()] for the table's
#'   width.
#' @examples
#' st <- data.frame(
#'   ARM       = rep(c("Placebo", "Active"), each = 3),
#'   variable  = rep(c("AGE", "WEIGHT", "SEX"), 2),
#'   .label    = rep(c(NA, NA, "F"), 2),
#'   .kind     = rep(c("continuous", "continuous", "categorical"), 2),
#'   stat_name = rep(c("mean", "mean", "n"), 2),
#'   stat      = c(61.2, 72.43, 12, 63.5, 101.8, 9))
#' demog <- function(st) {
#'   table_plan(st, cols = "ARM", rows = c(group = "variable")) |>
#'     plan_cells(continuous = c(Mean = "{mean:.1f}"), categorical = "{n}") |>
#'     plan_labels(AGE = "Age (years)", WEIGHT = "Weight (kg)", SEX = "Sex") |>
#'     plan_stub(name = "Characteristic")
#' }
#'
#' # Minimal: the heading column three parts wide, each arm two
#' pages <- demog(st) |>
#'   plan_columns(widths = c(Characteristic = 3, .values = 2)) |>
#'   plan_apply()
#' pages[[1]]$col_rel_width
#'
#' # The arms' numbers lined up at the decimal point too.  A third arm
#' # needs no change: the names reach it
#' st3 <- rbind(st, data.frame(
#'   ARM = "High dose", variable = c("AGE", "WEIGHT", "SEX"),
#'   .label = c(NA, NA, "F"),
#'   .kind = c("continuous", "continuous", "categorical"),
#'   stat_name = c("mean", "mean", "n"), stat = c(62.0, 88.6, 10)))
#' pages <- demog(st3) |>
#'   plan_columns(widths = c(Characteristic = 3, .values = 2),
#'                decimal = ".values") |>
#'   plan_apply()
#' pages[[1]]$col_rel_width
#' pages[[1]]$decimal_split$cols
#' pages[[1]]
#' @export
plan_columns <- function(.plan, widths = NULL, decimal = NULL,
                         row_title = NULL, auto_width = NULL, sep = NULL,
                         cell_format = NULL, column_widths_twips = NULL) {
  if (!is.null(sep) && (!is.character(sep) || length(sep) != 1L ||
                        is.na(sep) || !nzchar(sep))) {
    .ard_stop("plan_columns(sep = ) is one non-empty string, \"____\" by default.")
  }
  # (#864) a width of 0, a negative, NA, Inf or a string would reach the
  # pages and fail only when the file is written
  if (!is.null(widths) && (!is.numeric(widths) || is.factor(widths) ||
                           any(!is.finite(widths)) || any(widths <= 0))) {
    .ard_stop(paste0(
      "plan_columns(widths = ) is positive finite numbers, one a column in ",
      "order or named by column."))
  }
  if (!is.null(decimal) && (!is.character(decimal) || anyNA(decimal) ||
                            !all(nzchar(decimal)))) {
    .ard_stop(paste0(
      "plan_columns(decimal = ) is column names, \".values\" for every value ",
      "column."))
  }
  if (length(widths) && !is.null(column_widths_twips)) .plan_widths_both()
  .plan_layer(.plan, "columns",
              list(widths = widths, decimal = decimal, row_title = row_title,
                   auto_width = auto_width, sep = sep,
                   cell_format = cell_format,
                   column_widths_twips = column_widths_twips))
}

# The separator several `cols` keys are joined with in the value columns'
# names: "Placebo____F".  A column name is what it makes, so it is
# declared with the columns.
.plan_sep <- function(plan) {
  .plan_merge(.plan_of(plan, "columns"))$sep %||% "____"
}

# The styling verbs of rtfreporter, as declarations: each call is one
# style_header() / style_cols() / style_zone() on the finished pages, with
# that function's own arguments, run in the order written.  `cols` may
# name columns (and `.values` every value column), so it follows them.
.plan_restyle <- function(plan, fun, args) {
  args <- args[!vapply(args, is.null, logical(1L))]
  .plan_layer(plan, "restyle", list(fun = fun, args = args))
}


# Titles and footnotes are NOT the section header and footer: those are
# RTF's own page furniture, one per section.  These are blocks in the
# BODY of each page -- the title above the table, the footnote a blank
# line below it, both rendered as tables the width of the content.
# rtfreporter already carries them page by page through the `rtf_titles`
# and `rtf_footnotes` attributes, which rtf_tables() reads, so the plan
# attaches them there and needs nothing new downstream.
#
# `...` is the rows of ONE block, used on every page.  `pages =` is a
# list of blocks, one per page, for a table whose pages differ.  Nothing
# is guessed from the shape: a three-row title and a three-page table
# would be ambiguous, and guessing there is how the wrong title ships.
.plan_block <- function(plan, kind, dots, pages, border = NULL) {
  if (length(dots) && !is.null(pages)) {
    .ard_stop(paste0(
      "plan_", kind, "(): give the rows of one block, or `pages = ` ",
      "with one block per page.\n  Not both."))
  }
  if (!is.null(border) && !inherits(border, "rtf_border")) {
    .ard_stop(sprintf("plan_%s(border = ) must be NULL or an rtf_border() object.",
                      kind))
  }
  .plan_layer(plan, kind,
              list(block = if (length(dots)) dots else NULL,
                   pages = pages, border = border))
}

# A listing has no ARD anywhere near it: the source is SDTM or ADaM, an
# ordinary data frame of subject records, and nothing is summarised.  Its
# presence is what says the plan is building one -- a plain data frame
# cannot say so by its columns, and guessing would be the wrong kind of
# clever.  `...` takes listing_col()s; the rest are listing_spec()'s own
# arguments, unchanged.
#' Lay a frame of records out as a listing
#'
#' `plan_listing()` makes the plan a **listing**: a data frame of subject
#' records (SDTM or ADaM, nothing summarised) printed through
#' [listing_spec()], with columns that can stack several variables in one
#' cell and wrap long text.  A record wrapped over several rows is not cut
#' by a page break: it moves whole to the next page, unless it alone is
#' longer than a page; then it is cut at the page's end and the rest goes on
#' at the top of the next page, with no continuation row before it (a record
#' has no heading).  Its arguments are [listing_spec()]'s own, unchanged;
#' the blank rows are [plan_blanks()]'s, as for a table.
#'
#' A listing cannot be combined with [plan_append()]: its columns are the
#' records' own, while appended parts are a `label` and value columns, so
#' `plan_append()` stops on a plan that carries `plan_listing()`, as the
#' first plan or as a part.  To show a listing with a summary, make them
#' separate contents of the document: [rtf_tables()] for the listing, then
#' [rtf_tables()] for the summary with `page_break = FALSE` (see the article
#' "Several contents on one page").
#'
#' @param .plan A [table_plan()] of a data frame of records.
#' @param ... The printed columns, in order: [listing_col()]s, or bare
#'   column names.
#' @param type The listing template, [listing_spec()]'s `type`; the one
#'   that ships is `"multiline"` (the default): a `"/"` separator, gutter
#'   columns, a blank row after each record and one at the top of each
#'   page, text wrapped at the separator.
#' @param sep,align,layout The defaults for the columns that set none of
#'   their own: the separator between the variables of one cell, the
#'   alignment, and `"stack"` (a line a part) or `"flow"` (filled to the
#'   column's width).  `NULL` takes the template's.
#' @param spacer,spacer_rel_width Whether a narrow gutter column goes
#'   between the printed columns, and its relative width.  `NULL` takes the
#'   template's.
#' @param wrap The rule that breaks a cell into lines, a function as
#'   [listing_spec()] describes; `NULL` the type's own ([listing_wrap()]).
#' @param record The hidden record column that keeps a record on one page:
#'   `TRUE` (the default, `NULL`) under its standard name, `FALSE` none, or
#'   a string naming it.
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb; [listing_spec()] and
#'   [listing_col()] for the listing in full.
#' @examples
#' # Invented adverse-event records
#' recs <- data.frame(
#'   USUBJID = c("01-001", "01-001", "01-002"),
#'   AETERM  = c("Headache", "Nausea", "Fatigue"),
#'   AESEV   = c("MILD", "MODERATE", "MILD"),
#'   ASTDY   = c(3, 10, 5))
#'
#' # Minimal: two columns; the multiline type puts a blank row after each
#' # record
#' pages <- table_plan(recs) |>
#'   plan_listing(listing_col("USUBJID", label = "Subject"),
#'                listing_col("AETERM", label = "Adverse event")) |>
#'   plan_apply()
#' pages[[1]]
#'
#' # The event and its severity stacked in one cell (a line each, within
#' # ten characters), the study day beside it; no gutter columns and no
#' # blank rows, for a compact listing
#' pages <- table_plan(recs) |>
#'   plan_listing(listing_col("USUBJID", label = "Subject"),
#'                listing_col(c("AETERM", "AESEV"), width = 10,
#'                            label = "Adverse event/\nSeverity"),
#'                listing_col("ASTDY", label = "Study day"),
#'                spacer = FALSE) |>
#'   plan_blanks(where = "none", first = FALSE) |>
#'   plan_apply()
#' pages[[1]]
#' @export
# Blank rows are plan_blanks()'s (`where = "records"` ends each record's
# block with one, `first = TRUE` starts each page with one), so this verb
# keeps what only a listing has -- the columns' default alignment and the
# hidden record column too (listing_spec()'s `align`, `record`).
plan_listing <- function(.plan, ..., type = NULL, sep = NULL,
                         spacer = NULL, spacer_rel_width = NULL,
                         layout = NULL, wrap = NULL, align = NULL,
                         record = NULL) {
  .plan_layer(.plan, "listing",
              list(cols = list(...), type = type, sep = sep,
                   spacer = spacer, spacer_rel_width = spacer_rel_width,
                   layout = layout, wrap = wrap, align = align,
                   record = record))
}

#' Put a block of titles above the table
#'
#' `plan_titles()` gives the title lines printed above the table on each
#' page, in the body of the page and the width of the content --- not the
#' section header, which is the page's own furniture.  One block serves
#' every page; `pages` gives each page its own.  The plan attaches them as
#' the pages' `rtf_titles` attribute, which [rtf_tables()] prints as
#' [rtf_titles()] does.
#'
#' @param .plan A [table_plan()].
#' @param ... The rows of one block, used on every page: strings, one a
#'   line, or a character vector of them.
#' @param pages A list with one block per page, when the pages do not share
#'   one.  Give `...` or `pages`, never both: a three-row title on a
#'   three-page table cannot be told apart from three one-row titles.
#' @param border `NULL` (default) for none, or an [rtf_border()] for the
#'   title block as a whole on every page of this table, read as
#'   [rtf_titles()]`(border = )` is: `top` above the first row, `bottom`
#'   below the last row, `inside_h` between rows, `left` / `right` on every
#'   row.  It is this table's own, so it wins over the document's
#'   [rtf_titles()]`(border = )` and [rtf_style()]`(titles = list(border =
#'   ))`.  It is drawn with `rtf_style(title_format = "table")`; the text
#'   form ignores it, with a warning.
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb; [plan_footnotes()] for the block
#'   below; [plan_paginate_group()] (`heading_at = "title"`) for a title line
#'   named after each page's value.
#' @examples
#' tbl <- data.frame(
#'   Parameter = c("Subjects", "Age, mean (SD)"),
#'   Placebo   = c("86", "75.2 (8.59)"),
#'   Active    = c("84", "75.7 (8.29)"))
#'
#' # Minimal: two title lines on the one page
#' pages <- table_plan(tbl) |>
#'   plan_titles("Table 14.1.1", "Demographics") |>
#'   plan_apply()
#' attr(pages[[1]], "rtf_titles")
#'
#' # A page per laboratory parameter, each with its own table number
#' lab <- data.frame(
#'   PARAM   = rep(c("ALT (U/L)", "AST (U/L)"), each = 2),
#'   Visit   = rep(c("Baseline", "Week 4"), 2),
#'   Placebo = c("22.1", "23.0", "25.4", "24.8"),
#'   Active  = c("21.8", "30.2", "24.9", "29.1"))
#' pages <- table_plan(lab) |>
#'   plan_paginate_group(col = "PARAM", keep = FALSE) |>
#'   plan_titles(pages = list(c("Table 14.3.1", "Alanine aminotransferase"),
#'                            c("Table 14.3.2", "Aspartate aminotransferase"))) |>
#'   plan_apply()
#' lapply(pages, attr, "rtf_titles")
#' @export
plan_titles <- function(.plan, ..., pages = NULL, border = NULL) {
  .plan_block(.plan, "titles", list(...), pages, border)
}

#' Put a block of footnotes below the table
#'
#' `plan_footnotes()` gives the footnote lines printed a blank line below
#' the table on each page, in the body of the page --- not the section
#' footer.  One block serves every page; `pages` gives each page its own.
#' The plan attaches them as the pages' `rtf_footnotes` attribute, which
#' [rtf_tables()] prints as [rtf_footnotes()] does.
#'
#' @param .plan A [table_plan()].
#' @param ... The rows of one block, used on every page: strings, one a
#'   line, or a character vector of them.
#' @param pages A list with one block per page, when the pages do not share
#'   one.  Give `...` or `pages`, never both.
#' @param border `NULL` (default) for none, or an [rtf_border()] for the
#'   footnote block as a whole on every page of this table, read as
#'   [rtf_footnotes()]`(border = )` is (`rtf_border(top = TRUE)` is the
#'   separator rule above the block).  It is this table's own, so it wins
#'   over the document's [rtf_footnotes()]`(border = )` and
#'   [rtf_style()]`(footnotes = list(border = ))`.  It is drawn in the
#'   table form (`rtf_style(footnote_format = "table")`, the default); the
#'   text form ignores it, with a warning.
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb; [plan_titles()] for the block
#'   above; [plan_empty()] for a footnote added only when a table is empty.
#' @examples
#' tbl <- data.frame(
#'   Parameter = c("Subjects", "Female, n (%)"),
#'   Placebo   = c("86", "53 (61.6)"),
#'   Active    = c("84", "50 (59.5)"))
#'
#' # Minimal: one footnote line
#' pages <- table_plan(tbl) |>
#'   plan_footnotes("Percentages are of the subjects in each arm.") |>
#'   plan_apply()
#' attr(pages[[1]], "rtf_footnotes")
#'
#' # Two pages cut by a row budget share one block of two lines: each
#' # page carries the same block
#' long <- data.frame(Subject = sprintf("01-%03d", 1:6),
#'                    Age = c(61, 58, 70, 66, 54, 49))
#' pages <- table_plan(long) |>
#'   plan_paginate_rows(max_rows = 3, split = "group_force") |>
#'   plan_footnotes(c("Age is at screening.", "Source: invented data.")) |>
#'   plan_apply()
#' lapply(pages, attr, "rtf_footnotes")
#' @export
plan_footnotes <- function(.plan, ..., pages = NULL, border = NULL) {
  .plan_block(.plan, "footnotes", list(...), pages, border)
}

# Steps that run on the finished pages: the way out for what no verb
# declares.  They are functions, so the plan cannot read them (a workbook
# cannot carry one); what they were once used for most --
# set_decimal_split(), paginate_cols() -- has a declaration now
# (plan_columns(decimal = ), plan_paginate_cols()).
#' Run your own functions on the finished pages
#'
#' `plan_after()` adds steps of your own: functions run, in the order
#' written, on the finished pages, after the header, the decimal alignment
#' and the cell styles are on them.  Each takes the pages and returns
#' them, so any function of rtfreporter that works on pages can be a step.
#' It is the way out for what no verb declares, and the plan cannot read
#' it: see the section below for the declarations to prefer.
#'
#' @param .plan A [table_plan()].
#' @param ... The steps, each a function of the pages (a list of
#'   [rtftable()]s) that returns them, `function(pages)
#'   style_header(pages, bold = TRUE)`.  Anything else is an error.
#'
#' @section plan_after() is the way out, not the way in:
#'
#' `plan_after()` runs functions of your own on the finished pages.  It
#' is for what the plan cannot **declare** --- a step with no verb --- and
#' it is the only verb whose content the plan cannot read: a workbook
#' (`tflspec::tfl_as_table_spec()`) cannot carry it, and the columns it names are
#' positions on the pages, which a reordered table does not keep.  The usual
#' reasons to reach for it each have a declaration, which names columns and
#' goes into a workbook:
#'
#' * `set_decimal_split(x, cols = 3:31)` is declared as `plan_columns(decimal = ".values")`
#' * `paginate_cols(x, ...)` is declared as `plan_paginate_cols(every = , at = , keep = )`
#' * `rtftable(col_rel_width = )` by position is declared as `plan_columns(widths = c(Analyte = 3, .values = 2))`
#' * `set_col_header()` / `rtf_col_header()` is declared as `plan_col_header()`
#' * `as_rtftables(align_count_pct = TRUE)` is declared as `plan_style(align_count_pct = TRUE)`
#' * `fmt_numeric()` is declared as `plan_digits(<column> = 2)`, `plan_digits(.rows = c(Mean = 1))`
#' * `as_rtftables(x, max_rows = )` is declared as `plan_paginate_rows()`
#' * `style_header(x, ...)` is declared as `plan_cell_style(header = TRUE, ...)`
#' * `style_cols(x, ...)` is declared as `plan_cell_style(cols = , ...)`
#' * bold / colour / alignment of body cells, by condition is declared as `plan_cell_style(where = ~ ..., ...)`
#' * `style_zone(x, ...)` is declared as `plan_style(border_header = , border_body = , ...)`
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb.
#' @examples
#' tbl <- data.frame(
#'   Parameter = c("Subjects", "Age, mean (SD)"),
#'   Placebo   = c("86", "75.2 (8.59)"),
#'   Active    = c("84", "75.7 (8.29)"))
#'
#' # Minimal: a step that returns the pages as they are
#' pages <- table_plan(tbl) |>
#'   plan_after(function(pages) pages) |>
#'   plan_apply()
#' length(pages)
#'
#' # Two steps, run in order on the finished pages: one stamps a draft
#' # title on every page, the next adds a line under it
#' stamp <- function(pages) {
#'   for (i in seq_along(pages)) attr(pages[[i]], "rtf_titles") <- "DRAFT"
#'   pages
#' }
#' add_line <- function(pages) {
#'   for (i in seq_along(pages)) {
#'     attr(pages[[i]], "rtf_titles") <-
#'       c(attr(pages[[i]], "rtf_titles"), "Not for distribution")
#'   }
#'   pages
#' }
#' pages <- table_plan(tbl) |>
#'   plan_after(stamp, add_line) |>
#'   plan_apply()
#' attr(pages[[1]], "rtf_titles")
#' @export
plan_after <- function(.plan, ...) {
  fs <- list(...)
  bad <- !vapply(fs, is.function, logical(1L))
  if (any(bad)) {
    .ard_stop(paste0(
      "plan_after() takes functions of the pages, one per step -- for ",
      "example\n    plan_after(\\(x) style_header(x, bold = TRUE))\n",
      "  Decimal alignment and column pages are declarations: ",
      "plan_columns(decimal = ), plan_paginate_cols()."))
  }
  .plan_layer(.plan, "after", list(steps = fs))
}


# -- the resolver ------------------------------------------------------------

#' Run a plan, or look inside it
#'
#' Resolves an [table_plan()]'s layers and runs the conversion.  `stage` stops
#' it early, so the same one pass answers "what does this do" and "what did it
#' do" --- there is no second code path that could disagree with the first.
#'
#' @param .plan An [table_plan()].
#' @param stage How far to go.  You rarely need this function at all ---
#'   [rtf_tables()] takes a plan directly --- and naming a stage is for
#'   looking inside.
#'   \describe{
#'     \item{`"auto"`}{(default) As far as the plan declares: a plan that
#'       says nothing about the display stops at the table `data.frame`; one
#'       that carries a display verb goes on to the RTF pages.}
#'     \item{`"input"`}{The frame going in, with the ARD column names the
#'       roles renamed.}
#'     \item{`"args"`}{The resolved argument lists without running
#'       anything --- the call the plan amounts to, as `$widen`
#'       ([widen_ard()]'s) and `$rtf` ([as_rtftables()]'s).  Both are
#'       resolved from layers and either can be the one that surprises: a
#'       page budget declared twice is last-wins, and the call you are
#'       editing may not be the one that decides, so
#'       `plan_apply(p, "args")$rtf$max_rows` is the way to ask.}
#'     \item{`"table"`}{The table `data.frame`, the same object
#'       [widen_ard()] returns.}
#'     \item{`"pages"`}{Goes all the way: [fmt_numeric()], [stub_cols()],
#'       [as_rtftables()], [set_col_header()] and whatever `plan_after()`
#'       declared, giving the RTF pages.}
#'   }
#'
#' @return Depends on `stage`:
#'   \itemize{
#'     \item `"auto"` (default): a data frame when the plan declares no
#'       display verb; otherwise, as for `"pages"`, a list of `rtftable`
#'       pages.  A listing plan ([plan_listing()]) and a plan whose only
#'       declaration is a display verb on a finished table also give the
#'       list of pages.
#'     \item `"input"` and `"table"`: a data frame.
#'     \item `"args"`: the resolved argument list, with elements `$widen`
#'       and `$rtf`.
#'     \item `"pages"`: what [as_rtftables()] and the steps after it
#'       return, a list of `rtftable` pages.
#'   }
#'
#' @examples
#' if (requireNamespace("cards", quietly = TRUE)) {
#'   p <- cards::ard_stack(
#'          cards::ADSL, .by = ARM,
#'          cards::ard_summary(variables = AGE)) |>
#'     normalize_ard() |>
#'     table_plan(cols = "ARM", rows = c(group = "variable")) |>
#'     plan_cells(continuous = c("Mean (SD)" = "{mean} ({sd})")) |>
#'     plan_digits(2) |>
#'     plan_digits(AGE = 0)
#'
#'   str(plan_apply(p, "args")$cells)   # AGE won
#'   plan_apply(p)
#' }
#' @seealso [table_plan()], [plan_verbs]
#' @export
plan_apply <- function(.plan, stage = c("auto", "input", "args",
                                       "table", "pages")) {
  if (!inherits(.plan, "table_plan")) {
    .ard_stop("Expected a table_plan; start from table_plan(ard).")
  }
  stage <- match.arg(stage)
  if (identical(stage, "auto")) stage <- .plan_reach(.plan)

  # Appended plans (plan_append()): each to its table, stacked, then the
  # whole table's settings on the stack (R/plan_append.R)
  if (length(.plan_of(.plan, "part"))) return(.plan_apply_parts(.plan, stage))

  # A LISTING never goes near an ARD.  Its source is SDTM or ADaM -- an
  # ordinary frame of subject records -- and plan_listing() is what says
  # so, because the columns cannot.  Nothing is normalised or spread; the
  # rows are the rows.
  if (length(.plan_of(.plan, "listing"))) {
    d <- .plan$data
    .plan_remember(.plan, "table", d)
    if (stage %in% c("table", "input")) return(d)
    # a listing of no records: plan_empty()'s sentence as one row, as on a
    # table (#1100)
    emp <- .plan_resolve(.plan, "empty")
    if (length(emp)) d <- .plan_empty_listing(.plan, d, emp)
    return(.plan_to_pages(.plan, d))
  }
  # A table somebody already built -- with widen_ard(), with dplyr, with
  # anything -- is a legitimate source for the display half on its own.
  # Asking for the ARD half is what says otherwise: the roles and
  # plan_cells() need statistics, and a finished table has none.
  if (identical(.plan$kind, "wide")) {
    # `plan_cells(na = )` alone is what an empty cell prints, which a
    # finished table has too
    ard_half <- vapply(.plan$layers, function(l)
      l$kind %in% c("cells", "levels", "labels", "stat_groups", "compare", "filter") ||
        (identical(l$kind, "cell_options") &&
           length(setdiff(names(Filter(Negate(is.null), l$fields)), "na"))),
      TRUE)
    ard_half <- any(ard_half) || length(.plan$roles)
    if (!length(.plan$layers)) {
      .ard_stop(paste0(
        "This source has no statistics to read -- no `stat_name` / `stat`, ",
        "and none of\n  the columns normalize_ard() adds -- and the ",
        "plan declares nothing.\n",
        "  A table to lay out : keep the display verbs (plan_stub, ",
        "plan_paginate_rows, ...).\n",
        "  A listing of records: add plan_listing(listing_col(...), ...).\n",
        "  An ARD to convert  : name the roles on table_plan(), add ",
        "plan_cells().\n",
        "  Columns seen       : ", paste(utils::head(names(.plan$data), 8L),
                                         collapse = ", ")))
    }
    if (!ard_half) {
      d <- .plan$data
      # every digits key names a column of this table (or is `.rows`)
      .plan_check_digit_cols(.plan, d, setdiff(
        names(.plan_merge(.plan_of(.plan, "digits"))), ".rows"))
      .plan_remember(.plan, "table", d)
      if (stage %in% c("table", "input")) return(d)
      if (identical(stage, "args")) {
        return(list(widen = list(), rtf = .plan_rtf_args(.plan, d)))
      }
      return(.plan_to_pages(.plan, d))
    }
    .ard_stop(paste0(
      "This source has no statistics to read -- no `stat_name` / `stat`, ",
      "and none of\n  the columns normalize_ard() adds -- but ",
      "table_plan(cols = ) / plan_cells() need them.\n",
      "  If it is already the table, drop those and keep the display ",
      "verbs.\n",
      "  If it is a listing of records, add plan_listing(...).\n",
      "  Columns seen : ", paste(utils::head(names(.plan$data), 8L),
                                 collapse = ", ")))
  }

  # A long frame of no rows -- a cards ARD or one built by hand -- has no
  # cell to make; said here, before the spread trips over it in R's words.
  # With plan_empty() that is no error: the table is its column headers
  # and the empty text (see .plan_widen()).
  if (is.data.frame(.plan$data) && !nrow(.plan$data) &&
      !length(.plan_of(.plan, "empty"))) {
    .ard_stop(paste0(
      "The long frame has no rows. No cell was produced, so there is ",
      "nothing to widen.\n  Check the filter or the data that made it."))
  }

  # 1. the long-frame seam.  Nothing is flattened here: normalize_ard()
  #    ran before the plan, which is why the roles could be checked
  #    against real column names when they were declared.
  x <- .plan_prepare(.plan, .plan$data)
  .plan_check_key_sep(.plan, x)
  .plan_remember(.plan, "long", x)
  if (identical(stage, "input")) return(x)

  # 2. the spread arguments.  The roles were said once, on table_plan();
  #    `levels` and `labels` are layers and merge one KEY at a time, so a
  #    later one adds a variable without restating the rest.
  s_args <- .plan_spread_args(.plan)

  # 3. the cells map, last wins over the keys the caller used
  cells <- .plan_merge(.plan_of(.plan, "cells"))
  dig   <- .plan_merge(.plan_of(.plan, "digits"))
  rnd   <- .plan_merge(.plan_of(.plan, "round"))

  # 4. Expand to one entry per variable.  This is the step that NEEDS the ARD,
  #    and the reason the plan holds it: `plan_digits(AGE = 0)` cannot be
  #    turned into a template until we know which entry AGE would have got.
  if (length(cells)) {
    #  a) one entry per analysis variable, where a variable-specific layer
    #     can win.  A frame with no `variable` column -- somebody's own long
    #     summary -- has nothing to expand, and (b) still applies.
    # a key variable's own tabulation is no cell (widen_ard() leaves it
    # out), so it asks for no template either
    body <- if (".key_own" %in% names(x)) !(x$.key_own %in% TRUE) else
      rep(TRUE, nrow(x))
    vars <- if ("variable" %in% names(x)) .ard_first_seen(x$variable[body])
            else character(0)
    vars <- vars[!is.na(vars)]
    # A variable plan_stat_groups() splits is looked up by its record's
    # group: its entry is pinned per group (.ard_group_key()), since pinning
    # it to the variable by its context or kind (a study's `categorical`)
    # would shadow the group's template.  A record that went whole to
    # `.others` reads its group after its context and kind (FR-PL239).
    split <- character(0)
    xgrp <- rep(NA_character_, nrow(x))
    others <- NA_character_
    if (length(s_args$stat_groups)) {
      sg_op <- .ard_stat_groups_opts(s_args$stat_groups)
      split <- sg_op$variables %||% vars
      others <- sg_op$others %||% NA_character_
      if ("stat_name" %in% names(x)) {
        xgrp <- unname(.ard_stat_groups(s_args$stat_groups)[as.character(x$stat_name)])
      }
    }
    # digits keyed by a row key's value (plan_digits(PARAMCD = c(ALT = 1)))
    rk <- .plan_row_key_digits(dig, x, vars)
    filled <- list()
    for (v in vars) {
      is_split <- v %in% split
      sel <- body & x$variable == v
      # One entry per SUMMARY -- a variable under one context.  A variable
      # both summarised and tabulated is two summaries, and pinning the
      # first one's template to the variable name would hand the mean
      # recipe to the counts.
      ctxs <- .ard_first_seen(x$context[sel])
      if (!length(ctxs)) ctxs <- NA_character_
      got <- list()
      for (ctx in ctxs) {
        # (a frame with no `context` column is one summary a variable)
        s2  <- sel & (if (is.null(x$context)) TRUE else if (is.na(ctx)) is.na(x$context) else
                        (!is.na(x$context) & x$context == ctx))
        knd <- .ard_first_seen(x$.kind[s2])[1L]
        grps <- if (is_split) .ard_first_seen(xgrp[s2]) else others
        for (g in grps[!is_split | !is.na(grps)]) {
          s3 <- if (is_split) s2 & xgrp %in% g else s2
          entry <- .plan_lookup_raw(cells, v, ctx, knd, g, whole = !is_split)
          if (is.null(entry)) next
          f <- .plan_fill_keyed(entry, dig, rk, x[s3, , drop = FALSE], v, ctx, knd,
                                group = g, whole = !is_split)
          if (f$check) .plan_check_open(f$filled, v)
          if (is_split) filled[[.ard_group_key(v, ctx, g)]] <- f$entry
          else got[[.ard_summary_key(v, ctx)]] <- f$entry
        }
      }
      if (!length(got)) next
      # the usual case -- one summary, or several sharing one recipe --
      # stays keyed by the variable, exactly as before
      if (length(unique(got)) == 1L) filled[[v]] <- got[[1L]]
      else for (k in names(got)) filled[[k]] <- got[[k]]
    }
    #  b) every key the caller actually wrote, filled with the digits THAT
    #     key resolves to.  Without this a plan-wide `plan_digits()` reached
    #     nothing at all when there were no variables to expand.
    for (k in names(cells)) {
      if (k %in% names(filled)) next
      f <- .plan_fill_keyed(cells[[k]], dig, rk, x[body, , drop = FALSE], k,
                            NA_character_, NA_character_, variable = k %in% vars)
      cells[[k]] <- f$entry
      # Only worth complaining about a key that can still be REACHED.  With
      # variables present every lookup goes through (a), so a `categorical`
      # entry that every variable has overridden is dead and its unanswered
      # tokens are nobody's problem.
      if (!length(vars) && f$check) .plan_check_open(f$filled, k)
    }
    for (k in names(filled)) cells[[k]] <- filled[[k]]
    s_args$cells <- cells

    #  c) a digits key that reached nothing is a typo, and silence is how a
    #     typo survives review.  "AST = 3" on a frame whose analysis
    #     variable column is called PARAM does nothing, and says so.
    #     The digits are keyed as the templates are, whatever key the
    #     template has (FR-PL242), so a context, a kind or a stat group the
    #     records carry is reached too.
    kinds <- unique(c(if (!is.null(x$context)) x$context[body],
                      if (!is.null(x$.kind)) x$.kind[body]))
    kinds <- unlist(lapply(kinds[!is.na(kinds)], .ard_context_aliases))
    grps <- unique(c(xgrp[body & x$variable %in% split], others))
    reached <- c("default", ".rows", names(cells), vars, rk, kinds,
                 grps[!is.na(grps)])
    .plan$cache$digit_cols <- setdiff(names(dig), reached)
  } else if (identical(.plan_merge(.plan_of(.plan, "cell_options"))$stats, "rows")) {
    # Statistics as rows with no templates: the table is the finished
    # numbers, so a key names a column of it (formatted by
    # .plan_digits_display(), checked below) as on a finished table.
    .plan$cache$digit_cols <- setdiff(names(dig), c("default", ".rows"))
  }

  # 5. one rounding family for the run; a per-variable one would have to reach
  #    into `widen_ard()`, which a spike does not do.  Named keys are read so
  #    the shape is there, and a disagreement is reported rather than guessed.
  # One rounding family for the run, last wins like every other layer.
  if (length(rnd)) s_args$rounding <- rnd$rounding

  if (identical(stage, "args")) {
    # Both halves, because both are resolved from layers and either can
    # be the one that surprises you.  A page budget declared twice is the
    # obvious case: last wins, and the call you are editing may not be
    # the one that decides.
    return(list(widen = s_args, rtf = .plan_rtf_args(.plan)))
  }
  emp <- .plan_resolve(.plan, "empty")
  # a records plan: one record a cell, checked by widen_ard() (#835)
  if (!is.null(.plan$records) && is.data.frame(x)) attr(x, ".ard_records") <- TRUE
  tbl <- .plan_stage(.plan_widen(x, s_args, empty = length(emp) > 0L),
                     .plan, c("cells", "cell_options", "digits", "round",
                             "levels", "labels"))
  # a variable's rows under one level of another (plan_nest())
  nest <- .plan_merge(.plan_of(.plan, "nest"), deep = "nest")$nest
  if (length(nest)) tbl <- .plan_nest_rows(.plan, tbl, nest, s_args)
  # a table of no events: its sentence (plan_empty())
  if (length(emp)) tbl <- .plan_empty_rows(.plan, tbl, x, emp, s_args)
  .plan_check_digit_cols(.plan, tbl, .plan$cache$digit_cols, vars = length(cells) > 0L,
                         src = x)
  # the table-side seam: a column the table can only know once it exists
  .plan_remember(.plan, "table", tbl)
  if (identical(stage, "table")) return(tbl)

  .plan_to_pages(.plan, tbl)
}


# The table of a long frame with no row: widen_ard() on one placeholder row
# a level of the column key plan_levels() names, cut to no row; widen_ard()
# adds plan_compare()'s columns, as on any ARD with no comparison record.
# Without levels (the headers are in no data) the table has its label
# column only, and plan_compare()'s columns after it.
.plan_widen_none <- function(x, s_args) {
  ck <- intersect(as.character(unlist(s_args$cols)), names(x))
  lv <- s_args$levels[ck]
  lv <- lv[!vapply(lv, is.null, NA)]
  if (!length(lv)) {
    # the row keys, as the table with records has them (a page key that
    # plan_paginate_group() reads), then the label
    ids <- .plan_row_key_names(s_args$rows)
    tbl <- as.data.frame(stats::setNames(rep(list(character()), length(ids) + 1L),
                                         c(ids, "label")),
                         stringsAsFactors = FALSE, check.names = FALSE)
    if (is.null(s_args$compare)) return(tbl)
    spec <- .ard_compare_spec(s_args$compare)
    return(.ard_compare_bind(tbl, .ard_compare_empty(
      spec, s_args$levels, s_args$sep %||% "____", NA_character_, 0L, names(tbl)),
      spec, ncol(tbl)))
  }
  # every combination of the keys' levels (the keys may have a different
  # number each: a Total is one more level of one key)
  grid <- expand.grid(lapply(lv, function(v) unname(as.character(v))),
                      KEEP.OUT.ATTRS = FALSE, stringsAsFactors = FALSE)
  n <- nrow(grid)
  d <- x[rep(NA_integer_, n), , drop = FALSE]
  rownames(d) <- NULL
  for (k in names(lv)) d[[k]] <- grid[[k]]
  d$.label <- ""
  d$variable <- ""
  d$stat_name <- "n"
  d$stat <- rep(0, n)
  d$stat_fmt <- "0"
  d$.kind <- "categorical"
  d$.overall <- FALSE
  d$.key_own <- FALSE
  d$context <- "categorical"
  a <- s_args
  a$filter <- NULL
  do.call(widen_ard, c(list(x = d), a))[0L, , drop = FALSE]
}

# The columns `rows` makes, as widen_ard() names them: a row key without a
# name is the column it reads.
.plan_row_key_names <- function(rows) {
  if (is.null(rows)) return(character(0))
  v <- as.character(unlist(rows, use.names = FALSE))
  nm <- names(rows)
  if (is.null(nm)) v else ifelse(nzchar(nm), nm, v)
}

# The values of the `by` column of plan_compare(), from plan_levels() when the
# data holds no comparison record to read them from.
.plan_compare_by_values <- function(levels, by) {
  v <- levels[[by]]
  if (is.null(v)) character(0) else as.character(v)
}

# widen_ard() as the plan calls it.  A plan with plan_empty() whose filter
# took every row (an ARD with no overall row the filter keeps): no cell is
# left to widen, and widen_ard() stops -- the table is then its columns with
# no row, made without the filter, for plan_empty() to say it is empty
# (#750).  Any other error stands.
.plan_widen <- function(x, s_args, empty = FALSE) {
  # A long frame of no rows (a hierarchical table with no record): the
  # columns are the values plan_levels() gives the column key, one dummy
  # row each to name them, and the table has no row -- plan_empty() says so.
  if (empty && !nrow(x)) return(.plan_widen_none(x, s_args))
  if (!empty || is.null(s_args$filter)) return(do.call(widen_ard, c(list(x = x), s_args)))
  tryCatch(do.call(widen_ard, c(list(x = x), s_args)), rtfreporter_all_rows_filtered = function(err) {
    a <- s_args
    a$filter <- NULL
    whole <- tryCatch(do.call(widen_ard, c(list(x = x), a)), error = function(e) NULL)
    if (is.null(whole)) stop(err)
    whole[0L, , drop = FALSE]
  })
}

# plan_empty(): is the table empty -- no row but its overall row (`no_rows`), or its overall
# row's n 0 in every column (`overall_zero`, the ARD's
# ..ard_hierarchical_overall.. rows) -- and, when it is, its sentence as one
# row (the label column; the keys NA, the values blank): after the rows,
# before them, or instead of them.  Remembered for the footnote.
.plan_empty_rows <- function(plan, tbl, data, e, s_args) {
  is_ov <- if (".overall" %in% names(data)) data$.overall %in% TRUE else
    as.character(data$variable) %in% "..ard_hierarchical_overall.."
  ov <- is_ov & as.character(data$stat_name) %in% "n"
  zero <- any(ov) && all(suppressWarnings(as.numeric(unlist(data$stat[ov]))) %in% 0)
  lcol <- intersect(c(names(s_args[["label"]] %||% character()), "label", ".label"), names(tbl))[1L]
  if (is.na(lcol)) lcol <- names(tbl)[1L]
  # no row but the overall row (plan_filter() keeps it)
  ov_labels <- unique(as.character(data$.label[is_ov]))
  none <- !any(!as.character(tbl[[lcol]]) %in% ov_labels)
  empty <- if (is.logical(e$when)) e$when else
    switch(e$when %||% "auto", no_rows = none, overall_zero = zero,
           all_zero = none || .plan_all_zero(data), none || zero)
  plan$cache$empty <- isTRUE(empty)
  # the sentence alone: plan_empty(border_top = NULL)'s rule
  plan$cache$empty_alone <- identical(e$position, "replace") || !nrow(tbl)
  if (!isTRUE(empty) || isTRUE(e$.no_text) || is.null(e$text)) return(tbl)
  row <- as.data.frame(lapply(tbl, function(v) {
    if (is.character(v)) "" else v[NA_integer_]
  }), stringsAsFactors = FALSE, check.names = FALSE)
  keys <- intersect(names(plan$roles$rows %||% character()), names(tbl))
  for (k in keys) row[[k]] <- NA
  row[[lcol]] <- e$text
  switch(e$position %||% "last",
         first = rbind(row, tbl),
         replace = row,
         rbind(tbl, row))
}

# plan_empty(when = "all_zero"): every count of the long frame is 0 -- the
# `n` of a categorical row, the `N` of a continuous one (without `.kind`,
# every `n`), in every column.  A frame with no count is not empty.
.plan_all_zero <- function(data) {
  sn <- as.character(data$stat_name)
  cnt <- if (".kind" %in% names(data)) {
    k <- as.character(data$.kind)
    (k %in% "categorical" & sn %in% "n") | (k %in% "continuous" & sn %in% "N")
  } else sn %in% "n"
  any(cnt) && all(suppressWarnings(as.numeric(unlist(data$stat[cnt]))) %in% 0)
}

# plan_empty() on the pages of an empty table: the sentence's row (each
# page's row holding the text).  Standing alone (position "replace", or no
# other row) it is one cell to the table's right edge (span_row, as a stub
# label row), so a narrow label column does not wrap it; beside other rows
# it stays in the label column.  border_top: a rule on top of it -- on a
# page's first row the first_row zone's top, which a leading blank row
# takes (it then meets the header's rule, or stands under the titles); on
# another row its own cells' top (style_body()), or, spanned, the span's
# (span_border).  NULL: the rule when it stands alone.  The header's rules
# and the other zones stay.
.plan_empty_rule <- function(plan, out) {
  if (!isTRUE(plan$cache$empty)) return(out)
  e <- .plan_resolve(plan, "empty")
  if (!length(e) || isTRUE(e$.no_text) || is.null(e$text)) return(out)
  alone <- isTRUE(plan$cache$empty_alone)
  bt <- isTRUE(e$border_top %||% alone)
  one <- function(pg) {
    frames <- .style_body_frames(pg)
    d <- do.call(rbind, lapply(frames, function(f) {
      f <- as.data.frame(f, stringsAsFactors = FALSE)
      names(f) <- seq_along(f)
      f
    }))
    if (is.null(d) || !nrow(d)) return(pg)
    hit <- which(Reduce(`|`, lapply(d, function(v) as.character(v) %in% e$text)))
    if (!length(hit)) return(pg)
    r <- hit[1L]
    if (alone) {
      cs <- pg$cell_styles %||% vector("list", nrow(d))
      cs[[r]] <- c(cs[[r]] %||% list(), list(span_row = TRUE))
      # (SR1276) its one cell centred across the table by default
      cs[[r]]$align <- e$align %||% "center"
      # below another row (a label or page_by row): the rule the span draws
      if (bt && r > 1L) cs[[r]]$span_border <- rtf_border(top = TRUE)
      pg$cell_styles <- cs
      if (r > 1L) return(pg)
    } else if (r > 1L) {
      if (bt) pg <- style_body(pg, rows = r, border = rtf_border(top = TRUE))
      return(pg)
    }
    if (bt) {
      line <- rtf_border(top = TRUE)$top
      tb <- pg$border
      if (!inherits(tb, "rtf_table_border")) tb <- .rtf_table_border()
      tb$first_row <- .merge_rtf_border(tb$first_row, rtf_border(top = line))
      tb$frame$top <- tb$first_row$top
      pg$border <- tb
    }
    pg
  }
  if (inherits(out, "rtftable")) return(one(out))
  if (!is.list(out)) return(out)
  for (i in seq_along(out)) {
    if (inherits(out[[i]], "rtftable")) out[[i]] <- one(out[[i]])
  }
  out
}

# The sentence alone (SR1267, SR1269): no column header on the pages that
# hold it -- a rule under the titles and the sentence, the same in every
# report.  Run once the header is set (plan_col_header() and the rest).
.plan_empty_no_header <- function(plan, out) {
  if (!isTRUE(plan$cache$empty) || !isTRUE(plan$cache$empty_alone)) return(out)
  e <- .plan_resolve(plan, "empty")
  if (!length(e) || isTRUE(e$.no_text) || is.null(e$text)) return(out)
  one <- function(pg) {
    has <- any(vapply(.style_body_frames(pg), function(f) {
      any(vapply(f, function(v) any(as.character(v) %in% e$text), NA))
    }, NA))
    if (!has) return(pg)
    pg$col_header <- list()
    if (!is.null(pg$col_header_list)) {
      pg$col_header_list <- lapply(pg$col_header_list, function(h) list())
    }
    pg
  }
  if (inherits(out, "rtftable")) return(one(out))
  if (!is.list(out)) return(out)
  for (i in seq_along(out)) {
    if (inherits(out[[i]], "rtftable")) out[[i]] <- one(out[[i]])
  }
  out
}

# plan_empty() on a listing: a listing with no record (and `when` not
# "overall_zero", which is an ARD's) gets its sentence as one row, in its
# first column; the other cells blank.  Remembered for the footnote.
.plan_empty_listing <- function(plan, d, e) {
  empty <- if (is.logical(e$when)) e$when else
    nrow(d) == 0L && !identical(e$when, "overall_zero")
  plan$cache$empty <- isTRUE(empty)
  plan$cache$empty_alone <- TRUE
  if (!empty || isTRUE(e$.no_text) || is.null(e$text)) return(d)
  row <- as.data.frame(lapply(d, function(v) {
    if (is.character(v)) "" else v[NA_integer_]
  }), stringsAsFactors = FALSE, check.names = FALSE)
  cols <- .plan_merge(.plan_of(plan, "listing"))$cols
  first <- vapply(cols, function(cl) as.character(cl$name)[1L], "")
  first <- c(first[first %in% names(d)], names(d))[1L]
  row[[first]] <- e$text
  row
}

# The rows of each nested variable moved under their level: found by the
# rows key that carries the variable (its value is the variable's label,
# as plan_labels() gave it, or its name), indented one stub step deeper.
.plan_nest_rows <- function(plan, tbl, nest, s_args) {
  rows <- plan$roles$rows
  key <- names(rows)[as.character(rows) == "variable"]
  key <- if (length(key) && nzchar(key[1L])) key[1L] else
    if ("variable" %in% names(tbl)) "variable" else character()
  if (!length(key) || !key %in% names(tbl)) {
    .ard_stop(paste0(
      "plan_nest() moves a variable's rows, and the rows carry no variable: ",
      "name it on table_plan(rows = ), e.g. rows = c(group = \"variable\")."))
  }
  # a variable's heading as plan_labels() gave it: under `variable`
  # (plan_labels(variable = c(RACE = "Race"))), its own key
  # (plan_labels(RACE = "Race")), or its own name among its levels'
  # (plan_labels(SEX = c(SEX = "Sex", F = "Female"))); else its name
  shown <- function(v) {
    lab <- s_args$labels$variable
    if (!is.null(lab) && v %in% names(lab)) return(lab[[v]])
    own <- s_args$labels[[v]]
    if (is.character(own) && length(own) == 1L && is.null(names(own))) return(own)
    if (is.character(own) && v %in% names(own)) return(own[[v]])
    v
  }
  lcol <- intersect(c(names(s_args[["label"]] %||% character()), "label", ".label"), names(tbl))[1L]
  if (is.na(lcol)) {
    .ard_stop("plan_nest(): the table has no row label column to match the level in.")
  }
  stub <- .plan_resolve(plan, "stub")
  pad <- strrep(.stub_nbsp(), stub$indent %||% 4L)
  for (child in names(nest)) {
    par <- nest[[child]]$parent
    lv <- nest[[child]]$level
    g <- as.character(tbl[[key]])
    kids <- which(g == shown(child))
    if (!length(kids)) {
      .ard_stop(sprintf("plan_nest(%s = ): the table has no rows of %s.  Its %s: %s.",
                        child, child, key, paste(unique(g), collapse = ", ")))
    }
    in_par <- g == shown(par)
    at <- which(in_par & as.character(tbl[[lcol]]) == lv)
    if (length(at) != 1L) {
      .ard_stop(sprintf(paste0(
        "plan_nest(%s = c(%s = \"%s\")): %s has no row \"%s\".  Its rows: %s."),
        child, par, lv, par, lv, paste(unique(tbl[[lcol]][in_par]), collapse = ", ")))
    }
    # (a factor column takes the new values: its levels in the new order)
    was <- vapply(tbl[c(key, lcol)], is.factor, NA)
    for (k in c(key, lcol)) tbl[[k]] <- as.character(tbl[[k]])
    tbl[[key]][kids] <- tbl[[key]][at]
    tbl[[lcol]][kids] <- paste0(pad, tbl[[lcol]][kids])
    rest <- setdiff(seq_len(nrow(tbl)), kids)
    tbl <- tbl[c(rest[rest <= at], kids, rest[rest > at]), , drop = FALSE]
    for (k in c(key, lcol)[was]) tbl[[k]] <- factor(tbl[[k]], levels = unique(tbl[[k]]))
    rownames(tbl) <- NULL
  }
  tbl
}

# A frame that did not come from cards has its own names for the three
# columns widen_ard() reads by name -- which statistic a row is, what
# it is worth, and which analysis variable it belongs to.  Saying so is
# a rename, in the `c(new = old)` vocabulary `rows` and `cols` already
# use, done once here rather than asked for again in every verb.
#
# The label column is the other thing such a frame does differently:
# tfrmt has the same problem, because a continuous row is labelled by
# its statistic and a categorical one by its level, and they are not
# the same column.  `label = c("CAT", "PARAM")` COALESCES -- first
# non-missing wins -- which is what normalize_ard() does for a cards
# ARD when it builds `.label`.
.plan_prepare <- function(plan, d) {
  if (!is.data.frame(d)) return(d)
  for (k in c("variable", "stat_name", "stat")) {
    src <- plan$roles[[k]]
    if (is.null(src) || identical(as.character(src), k)) next
    src <- as.character(src)[1L]
    if (!src %in% names(d)) {
      .ard_stop(sprintf(
        "table_plan(%s = %s): no such column.\n  Columns: %s",
        k, sQuote(src), paste(utils::head(names(d), 12L),
                              collapse = ", ")))
    }
    d[[k]] <- d[[src]]
  }
  lb <- .plan_label_spec(plan)
  if (!is.null(lb)) {
    v <- rep(NA_character_, nrow(d))
    for (cc in lb$from) {
      w <- as.character(d[[cc]])
      miss <- is.na(v)
      v[miss] <- w[miss]
    }
    d[[lb$name]] <- v
  }
  d <- .plan_total_rows(plan, d)
  .plan_drop_empty(plan, d)
}

# plan_total(): its label and position, or NULL
.plan_total_spec <- function(plan) {
  t <- .plan_resolve(plan, "total")
  if (length(t)) t
}

# The overall rows -- a statistic with no value of the column key, not the
# key's own tabulation nor the study total -- become the Total column.
.plan_total_rows <- function(plan, d) {
  tt <- .plan_total_spec(plan)
  if (is.null(tt) || !is.data.frame(d)) return(d)
  # no row to total, with plan_empty(): the Total column is a level of
  # plan_levels() (#1179), the table is its headers and the empty text
  if (!nrow(d) && length(.plan_resolve(plan, "empty"))) return(d)
  # plan_stat_groups()'s `.stat_group` is made later, in widen_ard(): no
  # key a Total is read for, each group gets its Total column (#1212)
  cols <- setdiff(as.character(unlist(plan$roles$cols, use.names = FALSE)),
                  ".stat_group")
  if (!length(cols)) {
    .ard_stop("plan_total(): a Total column is read for a column key; this table has no cols.")
  }
  dir <- tt$direction %||% "cols"
  # One rule (#1103, #1109): a Total is read from the records that carry
  # every key the body's cells carry but the one it totals over.  The
  # column key totalled over is the innermost that has such records: with
  # cols = c(TRTA, AESEV), each arm's records with no AESEV make that arm's
  # total column; with cols = c(TRTA, variable) and AVAL / CHG records
  # without TRTA, the arms are totalled and value / change kept under the
  # Total.  `over` names the keys instead, several at once (#1172): a shift
  # table's each arm's Total and the arms' Total group, the records without
  # either the Total group's Total column.  A record leaving out another
  # key too -- the arms' N (BIGN), no PARAM -- is no Total; it only feeds
  # the header's N.
  keys <- .plan_total_keys(plan, d, cols)
  i <- .plan_total_fold(d, cols, keys, tt$over)
  if (dir %in% c("rows", "both")) {
    d <- .plan_total_margins(plan, d, tt, cols, setdiff(keys, cols[i]))
  }
  if (identical(dir, "rows")) return(d)
  if (!cols[length(cols)] %in% names(d)) return(d)
  at <- .plan_total_at_set(d, cols, i, keys)
  if (!any(at)) {
    .ard_stop(sprintf(paste0(
      "plan_total(): the ARD has no overall rows, rows without %s.\n",
      "  Ask cards for them: the same analysis without `by` bound under it, ",
      "or ard_stack(.overall = TRUE)."), paste(cols[i], collapse = ", ")))
  }
  for (key in cols[i]) {
    k <- d[[key]]
    if (tt$label %in% as.character(k)) {
      .ard_stop(sprintf(paste0(
        "plan_total(label = \"%s\"): %s already has a value \"%s\" ",
        "(a Total made in the data?).  Keep one of the two."),
        tt$label, key, tt$label))
    }
    x <- as.character(k)
    x[at & is.na(k)] <- tt$label
    d[[key]] <- if (is.factor(k)) {
      factor(x, levels = .plan_total_levels(levels(k), tt))
    } else x
  }
  d
}

# The keys a Total keeps: the table's column keys and the columns its row
# keys read (a name, or a template's {column}) that every cell of the body
# carries.  A key some cells leave empty (a PT under a SOC row) is no key a
# Total must carry.
.plan_total_keys <- function(plan, d, cols) {
  if (!is.data.frame(d)) return(cols)
  rk <- .plan_total_row_cols(plan)
  keys <- intersect(unique(c(cols, setdiff(rk, c(".label", "variable_level")))),
                    names(d))
  cell <- .plan_total_body(d) & .plan_total_has(d, intersect(cols, names(d)))
  if (!any(cell)) return(intersect(cols, names(d)))
  keys[vapply(keys, function(k) all(!is.na(d[[k]][cell])), TRUE)]
}

# The columns the row keys read: a name, or a template's {column}
.plan_total_row_cols <- function(plan) {
  unlist(lapply(plan$roles$rows %||% list(), function(r) {
    if (inherits(r, "formula")) {
      tx <- paste(deparse(r[[length(r)]]), collapse = "")
      m <- regmatches(tx, gregexpr("\\{[A-Za-z.][A-Za-z0-9._]*", tx))[[1L]]
      sub("^\\{", "", m)
    } else as.character(r)
  }), use.names = FALSE)
}

# TRUE where a record has a value of every one of `keys`
.plan_total_has <- function(d, keys) {
  Reduce(`&`, lapply(keys, function(o) if (o %in% names(d)) !is.na(d[[o]]) else
    rep(FALSE, nrow(d))), rep(TRUE, nrow(d)))
}

# The body's records: no key's own tabulation, no study total
.plan_total_body <- function(d) {
  own <- if (".key_own" %in% names(d)) d$.key_own %in% TRUE else rep(FALSE, nrow(d))
  v <- if ("variable" %in% names(d)) as.character(d$variable) else rep(NA_character_, nrow(d))
  !own & !(v %in% "..ard_total_n..")
}

# plan_total(): the index of the column key totalled over -- the innermost
# that has overall rows (.plan_total_at()), the innermost when none has --
# or the indices of the keys plan_total(over = ) names.
.plan_total_fold <- function(d, cols, keys = cols, over = NULL) {
  if (length(over)) {
    bad <- setdiff(over, cols)
    if (length(bad)) {
      .ard_stop(sprintf("plan_total(over = ): %s is no column key of this table (cols: %s).",
                        paste(dQuote(bad, FALSE), collapse = ", "),
                        paste(cols, collapse = ", ")))
    }
    return(sort(match(over, cols)))
  }
  n <- length(cols)
  if (n < 2L || !is.data.frame(d)) return(n)
  for (i in rev(seq_len(n))) {
    if (cols[i] %in% names(d) && any(.plan_total_at(d, cols, i, keys))) return(i)
  }
  n
}

# The overall rows for the column key cols[i]: a body statistic with no
# value of it and a value of every other key the cells carry, of an
# analysis the body has
.plan_total_at <- function(d, cols, i, keys = cols) {
  k <- d[[cols[i]]]
  # only the body's analyses: a test or a difference (plan_compare()) has
  # no column key either, and is no Total
  ctx <- if ("context" %in% names(d)) as.character(d$context) else
    rep(NA_character_, nrow(d))
  body_ctx <- unique(ctx[!is.na(k)])
  is.na(k) & .plan_total_has(d, setdiff(keys, cols[i])) & .plan_total_body(d) &
    ctx %in% body_ctx
}

# The overall rows for the column keys cols[i] together: a body statistic
# with no value of one or more of them (and a value of the others), a value
# of every other key the cells carry, of an analysis the body has.  One key:
# .plan_total_at()'s.
.plan_total_at_set <- function(d, cols, i, keys = cols) {
  folded <- intersect(cols[i], names(d))
  miss <- Reduce(`|`, lapply(folded, function(k) is.na(d[[k]])), rep(FALSE, nrow(d)))
  ctx <- if ("context" %in% names(d)) as.character(d$context) else
    rep(NA_character_, nrow(d))
  body_ctx <- unique(ctx[.plan_total_has(d, folded)])
  miss & .plan_total_has(d, setdiff(keys, cols[i])) & .plan_total_body(d) &
    ctx %in% body_ctx
}

# plan_total(direction = "rows" / "both"): the margins of a shift table --
# a tabulation of a key of the table (base_gr by PARAM and tox_dir;
# tox_dir by PARAM), the body's analysis variable (worst_gr) left out --
# become the body's Total
# row, last (or first) in each block.  normalize_ard() marks them as the
# key's own tabulation; their shape says what they are: a key-own record
# whose variable is a key of this table, carrying the keys `carry` (every
# key of the cells but the column key totalled over).  A record with no
# value of the column key as well (tox_dir by PARAM) is then the Total
# row's Total column, folded as any overall record.  The arms' N (TRTA
# alone, no PARAM) carries too few keys: it is no margin.
.plan_total_margins <- function(plan, d, tt, cols, carry = character()) {
  own <- if (".key_own" %in% names(d)) d$.key_own %in% TRUE else rep(FALSE, nrow(d))
  v <- if ("variable" %in% names(d)) as.character(d$variable) else rep(NA_character_, nrow(d))
  # the table's keys: its column keys and the columns its row keys read
  rk <- .plan_total_row_cols(plan)
  keys <- setdiff(unique(c(cols, rk)), c("variable", ".label", "variable_level"))
  m <- own & v %in% keys & .plan_total_has(d, setdiff(carry, "variable"))
  if (!any(m)) {
    .ard_stop(sprintf(paste0(
      "plan_total(direction = \"%s\"): the ARD has no margins -- a key's tabulation ",
      "without the body's variable.\n",
      "  Ask cards for them: ard_tabulate(data, variables = %s, by = <the row keys>), ",
      "and the row keys' own for the corner."), tt$direction, cols[length(cols)]))
  }
  # the body's analysis variable: the one the cells are of
  body <- unique(v[!own & !is.na(v) & !(v %in% "..ard_total_n..")])
  if (length(body) != 1L) {
    .ard_stop(sprintf(paste0(
      "plan_total(direction = \"%s\"): a Total row is the margin of one analysis ",
      "variable; this table has %d (%s)."), tt$direction, length(body),
      paste(sQuote(body), collapse = ", ")))
  }
  d$variable[m] <- body
  if (".label" %in% names(d)) d$.label[m] <- tt$row_label %||% tt$label
  if ("variable_level" %in% names(d)) {
    d$variable_level[m] <- if (is.list(d$variable_level)) list(NULL) else NA
  }
  if (".kind" %in% names(d)) d$.kind[m] <- d$.kind[!own & v %in% body][1L]
  if (".label_order" %in% names(d)) {
    # the body's levels in the order they come when the ARD gives none
    # (no factor), so the Total row has an order to go first or last in
    b <- !m & d$variable %in% body
    if (all(is.na(d$.label_order[b])) && ".label" %in% names(d)) {
      d$.label_order[b] <- match(d$.label[b], .ard_first_seen(d$.label[b]))
    }
    lo <- d$.label_order[!m]
    lo <- lo[!is.na(lo)]
    d$.label_order[m] <- if (identical(tt$position, "first")) {
      (if (length(lo)) min(lo) else 0) - 1
    } else (if (length(lo)) max(lo) else 0) + 1
  }
  d$.key_own[m] <- FALSE
  # each margin goes into the block it is the Total of (the records with
  # its row keys), so a plain -- not a factor -- row key, whose blocks stay
  # where they are, has its Total row in the block, not after the table
  rb <- setdiff(carry, c(cols, "variable"))
  if (length(rb)) {
    blk <- do.call(paste, c(lapply(rb, function(k) as.character(d[[k]])), sep = "\r"))
    pos <- as.numeric(seq_len(nrow(d)))
    # after the block's first record: the rows are made in the order their
    # records are first seen, and the label's order sorts them within it
    at <- tapply(pos[!m], blk[!m], min)
    hit <- m & blk %in% names(at)
    pos[hit] <- at[blk[hit]] + 0.5
    d <- d[order(pos, seq_len(nrow(d))), , drop = FALSE]
  }
  d
}

# the column key's order with the Total column in its place
.plan_total_levels <- function(lv, tt) {
  lv <- setdiff(lv, tt$label)
  if (identical(tt$position, "first")) c(tt$label, lv) else c(lv, tt$label)
}

# plan_levels(.drop_empty = ): a level of these variables that no record
# has -- its `n` is 0 in every column, as a code list applied before the
# ARD leaves it -- is not shown.  A level with no `n` (a summary) stays.
.plan_drop_empty <- function(plan, d) {
  vars <- unique(unlist(lapply(.plan_of(plan, "levels"), `[[`, "drop_empty")))
  if (!length(vars) || !all(c("variable", "stat_name", "stat") %in% names(d))) {
    return(d)
  }
  # a long frame built without cards has no variable_level: its levels
  # are the label column's values (`.label`, or table_plan(label = COL))
  lvl <- if ("variable_level" %in% names(d)) "variable_level" else {
    lb <- plan$roles[["label"]] %||% ".label"
    lb <- if (is.character(lb) && length(lb) == 1L && !is.na(lb)) unname(lb) else ".label"
    if (lb %in% names(d)) lb else NULL
  }
  if (is.null(lvl)) return(d)
  ctx <- if ("context" %in% names(d)) as.character(d$context) else ""
  key <- paste(d$variable, ctx, as.character(d[[lvl]]), sep = "\r")
  n <- d$variable %in% vars & d$stat_name %in% "n" & !is.na(d[[lvl]])
  if (!any(n)) return(d)
  st <- d$stat[n]
  st <- if (is.list(st)) vapply(st, function(x) suppressWarnings(as.numeric(x[1L])), 0) else suppressWarnings(as.numeric(st))
  empty <- tapply(is.na(st) | st == 0, key[n], all)
  drop <- names(empty)[empty]
  if (!length(drop)) return(d)
  d[!key %in% drop, , drop = FALSE]
}

# `label` naming SEVERAL columns is a coalesce; one column is a column.
# Written `c(CAT, STAT)` the name goes on the whole thing, so the
# named form is a one-element LIST -- which is also how a guarded
# template arrives, and that carries formulas rather than columns.
.plan_label_spec <- function(plan) {
  lb <- plan$roles[["label"]]
  if (is.null(lb)) return(NULL)
  nm <- names(lb)
  if (is.list(lb)) {
    if (length(lb) != 1L || !is.character(lb[[1L]]) ||
        length(lb[[1L]]) < 2L) {
      return(NULL)
    }
    out <- if (is.null(nm) || !nzchar(nm[1L])) "label" else nm[1L]
    return(list(name = out, from = unname(lb[[1L]])))
  }
  if (!is.character(lb) || length(lb) < 2L) return(NULL)
  out <- if (is.null(nm) || !any(nzchar(nm))) "label" else
    nm[nzchar(nm)][1L]
  list(name = out, from = unname(lb))
}

# `widen_ard()`'s arguments, assembled from the two places they are
# declared: the roles, said once beside the data, and the keyed
# layers, which merge one key at a time.
.plan_spread_args <- function(plan) {
  out <- plan$roles
  opts <- .plan_merge(.plan_of(plan, "cell_options"))
  for (k in names(opts)) out[[k]] <- opts[[k]]
  sep <- .plan_merge(.plan_of(plan, "columns"))$sep
  if (!is.null(sep)) out$sep <- sep
  srt <- .plan_merge(.plan_of(plan, "sort"))
  if (length(srt) && !is.null(srt$sort)) out$sort <- srt$sort
  if (length(srt) && !is.null(srt$sort_stat)) out$sort_stat <- srt$sort_stat
  # plan_stat_groups(): the last one says them
  sg <- .plan_of(plan, "stat_groups")
  if (length(sg)) out$stat_groups <- sg[[length(sg)]]$stat_groups
  # plan_filter(): the last one says them
  fl <- .plan_of(plan, "filter")
  if (length(fl)) out$filter <- fl[[length(fl)]]$filter
  # plan_compare(): the last one says them
  cp <- .plan_of(plan, "compare")
  if (length(cp)) out$compare <- cp[[length(cp)]]$compare
  # renames, not arguments: .plan_prepare() has already done them
  out[c("variable", "stat_name", "stat")] <- NULL
  lb <- .plan_label_spec(plan)
  if (!is.null(lb)) out$label <- stats::setNames(lb$name, lb$name)
  for (kind in c("levels", "labels")) {
    v <- .plan_merge(.plan_of(plan, kind), deep = kind)[[kind]]
    if (length(v)) out[[kind]] <- v
  }
  out <- .plan_levels_names(out)
  # plan_total(): the Total column at `position` in the order of the key it
  # totals over (.plan_total_fold(), #1103, #1109) -- the data's own order
  # (the overall rows bound first) would otherwise place it
  tt <- .plan_total_spec(plan)
  all_cols <- as.character(unlist(out$cols, use.names = FALSE))
  # `.stat_group` (plan_stat_groups()) is no key a Total is read for
  # (.plan_total_rows(), #1212), but still a key under the one totalled
  cols <- setdiff(all_cols, ".stat_group")
  if (!is.null(tt) && length(cols) && !identical(tt$direction %||% "cols", "rows")) {
    d <- plan$data
    for (key in cols[.plan_total_fold(d, cols, .plan_total_keys(plan, d, cols), tt$over)]) {
      lv <- out$levels[[key]]
      if (is.null(lv) && is.data.frame(d) && key %in% names(d) &&
          (length(all_cols) > 1L || identical(tt$position, "first"))) {
        k <- d[[key]]
        lv <- if (is.factor(k)) levels(k) else
          .ard_first_seen(as.character(k[.plan_total_has(d, cols)]))
      }
      if (length(lv)) {
        out$levels <- out$levels %||% list()
        out$levels[[key]] <- .plan_total_levels(lv, tt)
      }
    }
  }
  out
}

# plan_paginate_rows(split = ) is a split's name or the caller's own
# function (as_rtftables(split = f)).  Only a name is one of the named
# splits, and a function is written in a message as what it is.
.plan_split_named <- function(split, names) {
  is.character(split) && length(split) == 1L && split %in% names
}

.plan_split_label <- function(split) {
  if (is.function(split)) "<a function>" else sQuote(split)
}

# The display half, in the order a report is built.  Each step calls the
# function it stands for with the arguments the caller declared, so nothing
# here reimplements as_rtftables() or anything around it.
# One call built from the layers.  Each verb owns its own arguments, so
# this is a merge, not a translation -- the names never change.
.plan_rtf_args <- function(plan, tbl = NULL) {
  out <- list()
  for (kind in c("group", "hide", "blanks", "pages", "style")) {
    for (nm in names(l <- .plan_merge(.plan_of(plan, kind)))) {
      # a dot-name is the plan's own bookkeeping, not an argument
      if (startsWith(nm, ".")) next
      out[[nm]] <- l[[nm]]
    }
  }
  # the rules of one kind of row are an rtf_table_style(), the object that
  # carries them by those names; so does the table's default look
  zn <- grep("^border_", names(out), value = TRUE)
  # `border` and `border_*` together: the preset, as an rtf_table_border,
  # with each zone merged onto it side by side -- style_zone()'s merge.  The
  # result is the table's rules; border_group, which is not one of its
  # zones, stays with the style.  It is an object, not "tfl", so a style
  # given with it (border_group, the look fields) does not take the
  # preset's place.  A whole-table rtf_border() (outer / inside_*) is only
  # expanded to zones by rtftable(), which needs the table's header to do
  # it; its zones are merged after that, on the pages, by style_zone()
  # itself (.plan_border_zones()).
  if (!is.null(out[["border"]]) && length(zn)) {
    rows <- setdiff(zn, "border_group")
    for (z in rows) {
      if (!inherits(out[[z]], "rtf_border")) {
        stop(sprintf("`%s` must be NULL or an rtf_border object.", z),
             call. = FALSE)
      }
    }
    base <- .normalize_table_border(out[["border"]])
    if (length(rows) && !.plan_border_whole(base)) {
      base <- base %||% .rtf_table_border()
      for (z in rows) {
        k <- sub("^border_", "", z)
        base[[k]] <- .merge_rtf_border(base[[k]], out[[z]])
      }
    }
    out[["border"]] <- base %||% "none"
    out[rows] <- NULL
    zn <- intersect(zn, "border_group")
  }
  stl <- .plan_merge(.plan_of(plan, "style"))
  look <- stl[startsWith(names(stl) %||% character(0), ".style_")]
  names(look) <- sub(".style_", "", names(look), fixed = TRUE)
  if (length(zn) || length(look)) {
    out$style <- do.call(rtf_table_style, c(out[zn], look))
    out[zn] <- NULL
    # rtftable() reads border = "tfl" (its default) as "take the style's
    # rules", and this style has none of its own: given as an object, the
    # preset's rules are the table's, as they are with a zone above.  No
    # border said and no zone of the table's rows is the default preset,
    # "tfl", the same way: border_group adds a rule under each group, it
    # does not take the place of the table's rules.
    if (identical(out[["border"]], "tfl") ||
        (is.null(out[["border"]]) && !length(setdiff(zn, "border_group")))) {
      out[["border"]] <- .normalize_table_border("tfl")
    }
  }
  # plan_columns(widths = ) without names is col_rel_width itself, one a
  # column in order; named, it is applied to the pages by column name
  colset <- .plan_merge(.plan_of(plan, "columns"))
  cw <- colset$widths
  # (two plan_columns() calls, one each: still both)
  if (length(cw) && !is.null(colset$column_widths_twips)) .plan_widths_both()
  if (length(cw) && is.null(names(cw)) && is.null(out$col_rel_width)) {
    out$col_rel_width <- cw
  }
  if (!is.null(colset$row_title))  out$row_title  <- colset$row_title
  if (!is.null(colset$auto_width)) out$auto_width <- colset$auto_width
  if (!is.null(colset$cell_format)) out$cell_format <- colset$cell_format
  if (!is.null(colset$column_widths_twips)) {
    out$column_widths_twips <- colset$column_widths_twips
  }
  # how a plain table's names become a spanning header, and how the
  # header text sits: the header's own, so plan_col_header() says them
  hdr <- .plan_merge(.plan_of(plan, "header"))
  if (!is.null(hdr[["names_sep"]])) {
    out$header_sep <- hdr[["names_sep"]]
  } else if (.plan_ard_half(plan)) {
    # an ARD half widens its own column names on plan_columns(sep = ), so
    # that is the separator the header must be split on too -- unset, a
    # non-default sep would widen the table but never build its header
    out$header_sep <- .plan_sep(plan)
  }
  if (!is.null(hdr[["text_align"]])) {
    out$col_header_align <- hdr[["text_align"]]
  }
  # what an empty cell prints, on a table that is already built: there is
  # no widen_ard() to fill it, so as_rtftables() does
  if (!.plan_ard_half(plan)) {
    na <- .plan_merge(.plan_of(plan, "cell_options"))$na
    if (!is.null(na)) out$na <- na
  }
  # The row order goes to whichever half can do it: widen_ard() when
  # there are statistics to sort on, as_rtftables() when the source is
  # already the table.
  srt <- .plan_merge(.plan_of(plan, "sort"))
  if (length(srt) && !.plan_ard_half(plan) &&
      !is.null(srt$sort) && !is.logical(srt$sort)) {
    # `-name` is descending, as it is on the ARD half
    desc <- startsWith(srt$sort, "-")
    out$sort_by <- sub("^-", "", srt$sort)
    if (any(desc)) out$sort_desc <- desc
  }
  # The grouping carrier is the outermost row key, which the roles have
  # already named.
  gcol <- .plan_group_col(plan, tbl)
  if (!is.null(gcol)) out$group_col <- gcol
  # plan_paginate_group() is as_rtftables(split = "by_value").  Two
  # verbs asking for different splits is a mistake, not something to
  # resolve by order.
  if (isTRUE(.plan_merge(.plan_of(plan, "group"))$.page)) {
    if (!is.null(out$split) && !identical(out$split, "by_value")) {
      .ard_stop(paste0(
        "plan_paginate_group() splits the pages by the group value, ",
        "and\n  plan_paginate_rows(split = ",
        .plan_split_label(out$split), ") splits them another way.  Use one.
",
        "  A page per value with a row budget inside is ",
        "plan_paginate_rows(page_by = , max_rows = , split = ),
",
        "  which takes `heading =` too."))
    }
    out$split <- "by_value"
  }
  # A row budget with the split left out is "group_safe", whole groups to
  # a page: the budget is what was asked for, and a default that dropped
  # it would page nothing without a word (#836).  A listing already reads
  # it so in as_rtftables(), and a listing plan is left to that rule; a
  # split given, "none" included, is the caller's, checked below.
  if (!is.null(out$max_rows) && is.null(out$split) &&
      !length(.plan_of(plan, "listing"))) {
    out$split <- "group_safe"
  }
  # `max_rows` is the row budget, and three of the splits do not have
  # one: a value split makes a page per value, "rows" cuts at the
  # positions given, "none" makes one page.  Declaring a budget that
  # is then dropped is how someone spends an afternoon raising it and
  # watching nothing change.  A split function of the caller's is given
  # the budget (as_rtftables() passes it max_rows =), so it has one.
  if (!is.null(out$max_rows) &&
      .plan_split_named(out$split, c("by_value", "rows", "none"))) {
    .ard_stop(paste0(
      "plan_paginate_rows(max_rows = ", out$max_rows, ") has no ",
      "effect with split = ", sQuote(out$split), ".\n",
      if (identical(out$split, "by_value"))
        paste0("  A value split makes one page per group value, ",
               "however long it is --\n  it comes from ",
               "plan_paginate_group().  For a row budget as well, ",
               "page\n  the rows and hide the group key ",
               "instead:\n",
               "    plan_paginate_rows(max_rows = ", out$max_rows,
               ", split = \"group_safe\")\n",
               "  or drop the budget and keep the value split.")
      else paste0("  That split cuts where it is told, not by a ",
                  "count.  Drop `max_rows`,\n  or use ",
                  "split = \"group_safe\" / \"group_force\".")))
  }
  # A page per value is then handed over as `page_by`, the pages named by
  # the value as before, so the rows inside a page are grouped on the first
  # printed row key and not on the page key, which is the same on all of
  # them (#635).
  if (identical(out$split, "by_value") && .plan_group_as_page_by(plan)) {
    out$page_by <- .plan_page_group_key(plan)
    out$split <- NULL
  }
  # plan_paginate_group(col = ) is recorded as the group layer's
  # `group_col`; off a value split, a page key is never the row group.
  if (!identical(out$split, "by_value") &&
      isTRUE(out$group_col %in% .plan_page_keys(plan))) {
    out$group_col <- NULL
  }
  # ... and the two may not name different columns either.
  named <- unique(unlist(lapply(.plan_of(plan, "group"),
                                function(f) f$group_col),
                         use.names = FALSE))
  if (length(named) > 1L) {
    .ard_stop(paste0(
      "plan_paginate_group() and plan_row_group() name different ",
      "columns:\n  ", paste(sQuote(named), collapse = ", "),
      ".  There is one grouping column."))
  }
  # Hiding is the one thing that ADDS rather than replaces: two plan_hide()s
  # mean both columns go, and plan_paginate_group(keep = FALSE) writes one of
  # its own.
  # Last-wins there would silently un-hide whatever was named first.
  hid <- unique(unlist(lapply(.plan_of(plan, "hide"), `[[`, "drop_cols"),
                       use.names = FALSE))

  hid <- unique(c(hid, .plan_hidden(plan, tbl)))
  if (length(hid)) out$drop_cols <- hid
  # A plan's columns are named (a row key's name as table_plan(rows = )
  # gives it, `.values` for every value column) or counted on the PRINTED
  # columns, as widths, the header's col_cell()s and plan_paginate_cols()
  # are; as_rtftables() takes row_title and collapse_repeats in the table's
  # own positions, before drop_cols.  Read them across, so a hidden key
  # (plan_hide(), page_by) shifts nothing (#635).
  if (!is.null(tbl)) {
    nm <- names(tbl)
    shown <- which(!nm %in% hid)
    printed <- function() {
      paste0("the table prints ", length(shown), " columns (",
             paste(nm[shown], collapse = ", "), ")",
             if (length(hid)) paste0("; ", paste(hid, collapse = ", "),
                                     " hidden") else "")
    }
    across <- function(pos, what) {
      if (!length(pos)) return(pos)
      if (is.character(pos)) {
        want <- unique(unlist(lapply(pos, function(w)
          if (identical(w, ".values")) .plan_spread_cols(plan, tbl) else w)))
        p <- match(want, nm)
        bad <- want[is.na(p) | !p %in% shown]
        if (length(bad)) {
          .ard_stop(sprintf("%s = ): %s is not a printed column: %s.",
                            what, paste(sQuote(bad), collapse = ", "),
                            printed()))
        }
        return(sort(p))
      }
      if (!is.numeric(pos)) return(pos)
      p <- as.integer(pos)
      if (any(is.na(p) | p < 1L | p > length(shown))) {
        .ard_stop(sprintf(paste0(
          "%s = %s): %s; positions count those, or name the columns."),
          what, paste(p, collapse = ", "), printed()))
      }
      shown[p]
    }
    out$row_title <- across(out$row_title, "plan_columns(row_title")
    out$collapse_repeats <- across(out$collapse_repeats,
                                   "plan_row_group(collapse")
  }
  # A table built from an ARD is a plain data.frame: there is no adapter
  # metadata to read, and every report was saying so by hand.
  if (is.null(out$read_meta)) out$read_meta <- FALSE
  out
}

# Which of these names are actually columns.  Without the table in
# hand nothing is dropped, which is the safe way round: the caller
# gets the column rather than an error about a column that is not
# there.
.plan_present <- function(x, tbl) {
  if (is.null(tbl)) return(character(0))
  intersect(as.character(x), names(tbl))
}

# The columns the plan needs but does not print, from the verbs that
# name them.  ONE answer, because two would drift: the stub asks it to
# know what not to fold in, and as_rtftables() asks it to know what to
# drop.  A derived name is intersected with the table, since a sort
# may also name a statistic or ".depth", which are not columns.
.plan_hidden <- function(plan, tbl = NULL) {
  out <- character(0)
  g <- .plan_merge(.plan_of(plan, "group"))
  if (length(g) && isFALSE(g$.keep)) {
    # folded into the stub already?  then it is gone, not hidden.  With
    # no table to look at, keep it: the carrier is normally there.
    gc <- .plan_page_group_key(plan)
    out <- c(out, if (is.null(tbl)) gc else .plan_present(gc, tbl))
  }
  srt <- .plan_merge(.plan_of(plan, "sort"))
  if (length(srt) && isFALSE(srt$.keep) && !is.null(srt$sort) &&
      !is.logical(srt$sort)) {
    out <- c(out, .plan_present(sub("^-", "", srt$sort), tbl))
  }
  unique(out[!is.na(out)])
}

# Attach the title / footnote blocks to each page.  One block goes on
# every page; `pages =` is taken in order and must be as long as the
# pages there turned out to be -- a mismatch is a mistake, not something
# to recycle.
.plan_blocks <- function(plan, out) {
  one <- inherits(out, "rtftable")
  pg  <- if (one) list(out) else out
  for (kind in c("titles", "footnotes")) {
    l <- .plan_merge(.plan_of(plan, kind))
    # plan_empty(footnote = ): a line more, on an empty table only
    extra <- if (identical(kind, "footnotes") && isTRUE(plan$cache$empty)) {
      .plan_resolve(plan, "empty")$footnote
    }
    if (!length(l) && is.null(extra)) next
    blocks <- if (!length(l)) rep(list(character()), length(pg)) else
      if (!is.null(l$pages)) l$pages else
      rep(list(unlist(l$block, use.names = FALSE)), length(pg))
    if (!is.null(extra)) blocks <- lapply(blocks, function(b) c(unlist(b), extra))
    if (length(blocks) != length(pg)) {
      .ard_stop(paste0(
        "plan_", kind, "(pages = ) has ", length(blocks), " block",
        if (length(blocks) == 1L) "" else "s", " for ", length(pg),
        " page", if (length(pg) == 1L) "" else "s", ".\n",
        "  The page count is decided by plan_paginate_rows(); print(x) after a ",
        "run shows it.", .plan_blame(plan, kind)))
    }
    at <- if (identical(kind, "titles")) "rtf_titles" else "rtf_footnotes"
    for (i in seq_along(pg)) attr(pg[[i]], at) <- blocks[[i]]
    # the block's own border (plan_titles(border = )), which rtf_tables()
    # keeps with each page's content: it wins over the document's
    if (!is.null(l$border)) {
      for (i in seq_along(pg)) attr(pg[[i]], paste0(at, "_border")) <- l$border
    }
  }
  if (one) pg[[1L]] else pg
}

# The stub is the row keys plus the label column, minus any column that is
# only there to group by.  All of that was said on table_plan(), so saying it
# again is a place for the two to disagree.
# What the label column is called in the spread table.
.plan_label_name <- function(plan) {
  lb <- plan$roles[["label"]]
  if (is.null(lb)) return("label")
  if (length(lb) == 1L && !is.list(lb) && is.na(lb)) {
    return(character(0))
  }
  sp <- .plan_label_spec(plan)
  if (!is.null(sp)) return(sp$name)
  if (!is.null(names(lb)) && nzchar(names(lb)[1L])) names(lb)[1L]
  else "label"
}

.plan_stub_vars <- function(plan, tbl) {
  rn <- .plan_row_keys(plan)
  ln <- .plan_label_name(plan)
  # a column that is not printed is not part of the stub either: the
  # page key and the grouping carrier are row keys that do their work
  # without being read -- nor a BY page key, which as_rtftables() reads after the stub is built
  # (#635); a kept plan_paginate_group() key is printed, as the stub's
  # heading, since the pages are split before the stub
  v <- setdiff(c(rn, ln), c(.plan_hidden(plan, tbl),
                            .plan_hidden_by_verb(plan),
                            .plan_merge(.plan_of(plan, "pages"))$page_by))
  v <- intersect(v, names(tbl))
  if (!length(v)) {
    .ard_stop(paste0(
      "plan_stub(): nothing to fold.  The row keys and label column are ",
      "worked out from\n  table_plan(rows = , label = ) less ",
      "whatever `keep = FALSE` hides, and none\n  of them is in ",
      "the table.  ",
      "Name them with `vars = `.\n  Columns: ",
      paste(utils::head(names(tbl), 8L), collapse = ", ")))
  }
  v
}

# The names the row keys have in the spread table: what `rows` was called,
# or `group` when it was left to the analysis variable.
.plan_row_keys <- function(plan) {
  r <- plan$roles[["rows"]]
  if (is.null(r)) return("group")
  nm <- names(r)
  if (is.null(nm)) as.character(unlist(r, use.names = FALSE)) else nm
}

# A page key is a key the PAGES are cut on -- plan_paginate_group(col = )
# (the outermost row key when it is left out) and plan_paginate_rows(
# page_by = ).  It is the same on every row of a page, so it is never a row
# group: blank rows between groups, collapse, row_title, the stub and a
# column position all start at the first PRINTED row key.  Every verb asks
# this one function (#635).
.plan_page_keys <- function(plan) {
  unique(c(.plan_page_group_key(plan),
           .plan_merge(.plan_of(plan, "pages"))$page_by))
}

# plan_paginate_group()'s key: the column it names, or the outermost row
# key; NULL when the pages are not cut by a group value.
.plan_page_group_key <- function(plan) {
  m <- .plan_merge(.plan_of(plan, "group"))
  if (!isTRUE(m$.page)) return(NULL)
  m$group_col %||% .plan_row_keys(plan)[1L]
}

# The row keys the plan names but does not print as a row level: the page
# keys and what plan_hide() hides.
.plan_not_row_keys <- function(plan) {
  unique(c(.plan_page_keys(plan), .plan_hidden_by_verb(plan)))
}

# What plan_hide() hides.
.plan_hidden_by_verb <- function(plan) {
  unlist(lapply(.plan_of(plan, "hide"), `[[`, "drop_cols"), use.names = FALSE)
}

# Whether plan_paginate_group() is handed to as_rtftables() as `page_by`
# (a page per value, the rows grouped on the first printed key) rather
# than split = "by_value", which groups the rows on the page key itself.
# A stub keeps "by_value", which builds the stub per page; so does a
# second page key, whose pages would be named after both.
.plan_group_as_page_by <- function(plan) {
  !is.null(.plan_page_group_key(plan)) && !length(.plan_of(plan, "stub")) &&
    is.null(.plan_merge(.plan_of(plan, "pages"))$page_by)
}

# Which column groups the rows (as_rtftables(group_col = )).  Nobody names
# it twice: on a value split with a stub it is the page key, otherwise the
# first printed row key -- never a page key (#635) -- when plan_row_group()
# groups by it; a finished table's plan_row_group(group_col = ) names it;
# otherwise as_rtftables() has its own answer (the first column that is not
# a page_by key).
.plan_group_col <- function(plan, tbl = NULL) {
  g <- .plan_of(plan, "group")
  if (!length(g)) return(NULL)
  m <- .plan_merge(g)
  page <- .plan_page_group_key(plan)
  if (!is.null(page) && !.plan_group_as_page_by(plan)) return(page)
  if (!is.null(m$group_col) && is.null(page)) return(m$group_col)
  # folded into a stub, the groups are the stub's headings, which is what
  # as_rtftables() reads by default
  if (isTRUE(m$.rows) && !length(.plan_of(plan, "stub")) && !is.null(tbl)) {
    k <- setdiff(.plan_row_keys(plan), .plan_not_row_keys(plan))
    if (length(k) && k[1L] %in% names(tbl)) return(k[1L])
  }
  NULL
}

# A table splits on THREE axes and plan_paginate_rows() only ever covered one.
# The column blocks were reachable only through
# plan_after(paginate_cols(...)) -- a lambda around the very call the
# plan exists to take apart, and two of the six reports wrote one.
# This is that axis, with paginate_cols()'s own arguments, and
# `order` is where the three nest: "group" (a value split), "rows"
# (page_by and every row split) and "cols" (these blocks), outermost
# first, or the shorthands "across" / "down".
#' Cut a wide table into column blocks
#'
#' `plan_paginate_cols()` is the **column** axis of pagination: a table
#' too wide for one page is cut into blocks of columns, each block a page
#' that repeats the row headings.  Say where to cut one way --- before named
#' columns (`at`), into given blocks or by a key in the column names
#' (`cut_by`), or every so many columns (`every`, counted when the table
#' exists, so a study with more visits needs nothing rewritten).  With
#' `order` it also says how the three axes nest: this one, the row axis
#' ([plan_paginate_rows()]) and the group axis ([plan_paginate_group()]).
#'
#' @param .plan A [table_plan()].
#' @param at The columns to cut **before**, as names or positions,
#'   [paginate_cols()]'s `at`: `at = c(4, 6)` makes blocks `1:3`, `4:5` and
#'   `6:` the last.
#' @param cut_by Where to cut other than by position, one of:
#'   \describe{
#'     \item{a list of column blocks}{`list(2:3, 4:5)`.}
#'     \item{a separator}{one string found in the column names: with
#'       `"____"`, `"Placebo____Day 1"` keys on `"Placebo"`, and each run of
#'       one key is a block.}
#'     \item{one key per column}{a vector as long as the columns; each run of
#'       one key is a block.}
#'   }
#' @param every Cut a block every this many columns (a whole number, 1 or
#'   more), counting only the ones
#'   a block does not keep.  A table no wider than one block is not cut.
#' @param keep The columns every block repeats,
#'   such as the row headings; by default the table's row titles (column 1
#'   unless [plan_columns()] says otherwise).
#' @param col_header The header each block carries, written once for the
#'   whole table in its coordinates and sliced to each block,
#'   [paginate_cols()]'s `col_header`.  `NULL` slices the header the table
#'   has.
#' @param fit `TRUE` puts every block's widths on page 1's scale (the
#'   default: page 1 fills the sheet and a ratio is the same width
#'   throughout); `FALSE` keeps each column's own width.
#' @param allow_span_break `TRUE` (default) allows a cut inside a spanning
#'   header cell.
#' @param order The order the pages come out in, as the **axes** of the
#'   split, outermost first (`paginate_cols(order = )`): any of
#'   `"group"`, `"rows"` and `"cols"`, or the shorthands `"across"` and
#'   `"down"`.  Axes left out follow in that default order.
#'
#' @return The plan, with one more layer.
#' @family plan verbs
#' @seealso [plan_verbs] for every verb; [paginate_cols()] for the split in
#'   full.
#' @examples
#' # Invented laboratory means at five visits: too wide for one page
#' wide <- data.frame(
#'   Parameter = c("ALT (U/L)", "AST (U/L)"),
#'   Day1  = c("22.1", "25.4"), Day8  = c("23.0", "24.8"),
#'   Day15 = c("30.2", "29.1"), Day22 = c("28.4", "27.0"),
#'   Day29 = c("26.3", "26.1"))
#'
#' # Minimal: two visits a page, the parameter repeated on each
#' pages <- table_plan(wide) |>
#'   plan_paginate_cols(every = 2, keep = "Parameter") |>
#'   plan_apply()
#' length(pages)
#' lapply(pages, function(pg) names(pg$data))
#'
#' # The first two weeks on one page and the rest on the next, each column
#' # keeping its width
#' pages <- table_plan(wide) |>
#'   plan_paginate_cols(at = "Day15", keep = "Parameter", fit = FALSE) |>
#'   plan_apply()
#' lapply(pages, function(pg) names(pg$data))
#' pages[[2]]
#' @export
plan_paginate_cols <- function(.plan, at = NULL, cut_by = NULL,
                               every = NULL, keep = NULL, col_header = NULL,
                               fit = NULL, allow_span_break = NULL,
                               order = NULL) {
  given <- !vapply(list(at, cut_by, every), is.null, logical(1L))
  if (sum(given) > 1L) {
    .ard_stop("plan_paginate_cols(): say where to cut one way -- `at`, `cut_by` or `every`.")
  }
  if (!is.null(fit) && !(is.logical(fit) && length(fit) == 1L && !is.na(fit))) {
    .ard_stop("plan_paginate_cols(fit = ) is TRUE (every block fills the sheet as page 1 does) or FALSE (each column keeps its width).")
  }
  .plan_layer(.plan, "colpages",
              list(at = at, cut_by = cut_by, every = every, keep = keep,
                   col_header = col_header, fit = fit,
                   allow_span_break = allow_span_break, order = order))
}

# paginate_cols()'s arguments: the plan's words are its own (#594).
.plan_colpages_args <- function(cp) {
  out <- list(at = cp$at, cut_by = cp$cut_by, keep = cp$keep,
              col_header = cp[["col_header"]], allow_span_break = cp$allow_span_break,
              fit = cp$fit, order = cp$order)
  out[!vapply(out, is.null, logical(1L))]
}

# `every` in the columns the table actually has.  A plan is deferred, so
# it can count them; `at = c(16, 29)` is that count written out for one
# study, and a study with a different number of timepoints needs it
# rewritten.  Carried headings belong to every block, so they are not
# counted.
.plan_colpages_every <- function(cp, out) {
  first <- if (inherits(out, "rtftable")) out else out[[1L]]
  at <- .every_at(first, cp$every, cp$keep)
  cp$every <- NULL
  if (is.null(at)) return(NULL)
  cp$at <- at
  cp
}

# The columns to cut before, every `every` columns that a block does not
# keep (paginate_cols(every = ), plan_paginate_cols(every = )); NULL for a
# table narrower than one block -- not an error and not a one-block split:
# a table that needs no column pages at all.
.every_at <- function(first, every, keep = NULL) {
  # a whole number: 1.5 and "2" used to be taken as 1 and 2
  if (!.is_whole_number(every, 1)) {
    stop("`every` is a positive number of columns.", call. = FALSE)
  }
  k <- as.integer(every)
  nm <- names(first$data %||% first$data_list[[1L]])
  car <- keep %||% first$row_title %||% 1L
  ci <- if (is.character(car)) match(car, nm) else as.integer(car)
  rest <- setdiff(seq_along(nm), ci[!is.na(ci)])
  if (length(rest) <= k) return(NULL)
  rest[seq(k + 1L, length(rest), by = k)]
}

# ---------------------------------------------------------------------------
#  The header's N (#480, #482)
# ---------------------------------------------------------------------------
#  A header's number is the size of the population a column describes --
#  an arm's analysis set, an arm x sex cell.  An ARD states that number in
#  only a few places, and an analysis variable's `N` is NOT one of them: it
#  is the count of that variable's non-missing values, the arm size only
#  when nothing is missing, which the ARD cannot show.  Over 26 cards /
#  cardx builds (#482) reading it gave a plausible wrong number in six --
#  79 over 86 for an AGE with missing values, 151 for AE records counted
#  without a denominator, the study total in every column.  So a number is
#  taken only from:
#
#   1. a cards sentinel's `N` keyed by exactly these keys
#      (`..ard_hierarchical_overall..`: each arm's denominator);
#   2. the key variable's own tabulation (`.key_own`), when its `n` add up
#      to the `N` it states -- a partition of the population;
#   3. an analysis summary's `N` when it is a denominator by construction
#      (a hierarchical summary is a percentage of the denominator data), or
#      when two or more different variables state the same number.  Two
#      variables missing for exactly the same subjects is not what an
#      agreement usually means; one variable alone proves nothing.
#
#  It is read at EVERY depth of the column keys -- "Placebo" for the arm,
#  "Placebo____F" for the arm x sex cell -- because a spanner wants the
#  first and a leaf the second, and adding up the leaves is right only
#  when the lower key partitions the upper one (visits do not).  A key
#  with no stated number is left out, with the reason on attr "why"; the
#  header prints NA there and warns.  Nothing is guessed.

# A one-column table's N: the study total the ARD states (its
# ..ard_total_n.. row, or the attribute normalize_ard() keeps); NA when it
# states none, or two.
.plan_n_one <- function(d) {
  if (is.data.frame(d) && all(c("variable", "stat_name", "stat") %in% names(d))) {
    st <- suppressWarnings(as.numeric(as.character(d$stat)))
    tt <- unique(st[as.character(d$variable) %in% "..ard_total_n.." &
                      as.character(d$stat_name) %in% "N" & !is.na(st)])
    if (length(tt) == 1L) return(tt)
  }
  total <- .ard_total_n_of(d)
  if (is.numeric(total) && length(total) == 1L && !is.na(total)) return(total)
  NA_real_
}

# The keys of a header's N to add up, each population once: a
# plan_stat_groups() column's number is a copy of its record's (#709), so
# the record's columns count as the record
.plan_n_once <- function(v, keys) {
  of <- attr(v, "copy_of", exact = TRUE)
  if (is.null(of) || !length(keys)) return(keys)
  hit <- keys %in% names(of)
  unique(c(keys[!hit], unname(of[keys[hit]])))
}

# A column key's values relabelled as widen_ard() relabels them (its
# `labels`, the entries for that key or the flat ones)
.plan_n_relabel <- function(v, labels, ref) {
  v <- as.character(v)
  lab <- if (length(labels)) .ard_labels_for(labels, ref)
  if (is.null(lab)) return(v)
  hit <- !is.na(v) & v %in% names(lab)
  v[hit] <- unname(lab[v[hit]])
  v
}

.plan_n_read <- function(plan, sp, d = plan$data) {
  cols <- as.character(unlist(sp$cols, use.names = FALSE))
  sep <- sp$sep %||% "____"
  # plan_stat_groups()'s key (`.stat_group`, #709) is made when the plan
  # runs: one record's statistics side by side, each group the same
  # population as the record.  So its N is read without it -- the arm's --
  # and each group's column under the arm is given that arm's number.
  sg <- match(".stat_group", cols)
  if (!is.na(sg) && length(cols) > 1L && is.data.frame(d) &&
      !".stat_group" %in% names(d)) {
    sub <- sp
    sub$cols <- cols[-sg]
    base <- .plan_n_read(plan, sub, d)
    grp <- names(sp$stat_groups) %||% character(0)
    grp <- grp[nzchar(grp) & !startsWith(grp, ".")]
    if (!length(base) || !length(grp)) return(base)
    parts <- strsplit(names(base), sep, fixed = TRUE)
    extra <- unlist(lapply(seq_along(base), function(i) {
      p <- parts[[i]]
      # a key above the group's depth stays as it is; at the depth just
      # above it and below, each group's key is the record's number
      if (length(p) < sg - 1L) return(NULL)
      nm <- vapply(grp, function(g) paste(append(p, g, after = sg - 1L),
                                          collapse = sep), "")
      stats::setNames(rep(base[[i]], length(nm)), nm)
    }))
    # (each group's key -> the record's: a sum counts the record once)
    of <- unlist(lapply(seq_along(base), function(i) {
      p <- parts[[i]]
      if (length(p) < sg - 1L) return(NULL)
      nm <- vapply(grp, function(g) paste(append(p, g, after = sg - 1L),
                                          collapse = sep), "")
      stats::setNames(rep(names(base)[i], length(nm)), nm)
    }))
    keep <- vapply(parts, length, 1L) < sg
    return(structure(c(base[keep], extra), total = attr(base, "total"),
                     why = attr(base, "why"), copy_of = of))
  }
  total <- .ard_total_n_of(d)
  out <- numeric(0)
  why <- character(0)
  clash <- character(0)
  # two different counts for one column at the same level: a reason that
  # stops the header (.plan_n_warn()), naming both, unless another level
  # gives the column its number
  done <- function() {
    clash <- clash[setdiff(names(clash), names(out))]
    if (length(clash)) {
      why <- c(why, stats::setNames(paste0(.plan_n_clash_text, " (", clash,
                                           "): keep one"), names(clash)))
    }
    structure(out, total = total, why = why)
  }
  if (!is.data.frame(d) || !length(cols) || !all(cols %in% names(d)) ||
      !all(c("variable", "stat_name", "stat") %in% names(d))) {
    why <- c(.all = paste0("the data has no `variable` / `stat_name` / ",
                           "`stat` for these columns"))
    return(done())
  }
  v   <- as.character(d$variable)
  sn  <- as.character(d$stat_name)
  st  <- suppressWarnings(as.numeric(as.character(d$stat)))
  ctx <- if ("context" %in% names(d)) as.character(d$context) else
    rep(NA_character_, nrow(d))
  own <- if (".key_own" %in% names(d)) d$.key_own %in% TRUE else
    rep(FALSE, nrow(d))
  sent <- !is.na(v) & startsWith(v, "..")
  # `variable` as a column key (each arm's value and change side by side),
  # or `variable_level` / `.label` (a shift table's arm over its categories): another
  # key's own tabulation (the arms' count, variable TRT01A, level "A") is no
  # value of it, so that key's N is read at its own depth
  has  <- lapply(seq_along(cols), function(j) {
    h <- !is.na(d[[cols[j]]])
    if (cols[j] %in% c("variable", "variable_level", ".label")) h & !(v %in% cols[-j]) else h
  })
  # a sentinel keyed by nothing is ONE number for the study
  # (..ard_total_n..): a total, never every column's number
  none <- Reduce(`&`, lapply(has, `!`))
  tt <- unique(st[sent & none & sn %in% "N" & !is.na(st)])
  if (length(tt) == 1L) total <- tt
  # a population stated by group (..ard_total_n.. keyed by the columns:
  # cards::ard_strata(.f = ~ ard_total_n(.x))) is read first, before a
  # stack's denominator (..ard_hierarchical_overall..); two other
  # different sentinels are a choice, and choosing is a guess
  use <- sent & !none
  if (any(use & v %in% "..ard_total_n..")) use <- use & v %in% "..ard_total_n.."
  one_sent <- length(unique(v[use])) <= 1L
  for (k in seq_along(cols)) {
    at <- Reduce(`&`, has[seq_len(k)])
    if (k < length(cols)) {
      at <- at & Reduce(`&`, lapply(has[-seq_len(k)], `!`))
    }
    if (!any(at)) next
    # (a column key's values as the columns show them: relabelled by
    # plan_labels() / plan_levels() as widen_ard() does, so the N found is
    # named as the column it belongs to)
    key <- do.call(paste, c(lapply(cols[seq_len(k)], function(cc)
      .plan_n_relabel(d[[cc]], sp$labels, cc)), list(sep = sep)))
    got <- numeric(0)
    add <- function(x) {
      x <- x[!names(x) %in% names(got)]
      got <<- c(got, x)
    }
    if (one_sent) {
      u <- .plan_n_unique(st, key, at & use & sn %in% "N")
      # (one sentinel stating two different N for a column: same level)
      bad <- attr(u, "differ")
      if (length(bad)) {
        src <- .plan_n_source(d)
        clash <- c(clash, vapply(stats::setNames(nm = bad), function(b) {
          j <- at & use & sn %in% "N" & !is.na(st) & key == b
          paste0(src[j], " says ", st[j], collapse = ", ")
        }, ""))
      }
      attr(u, "differ") <- NULL
      add(u)
    }
    # a stacked key (normalize_ard(stack = )) is tabulated as its layer's
    # variable: `subgroup_level` F under `subgroup` SEX is SEX's own count
    kvar <- if (k > 1L && identical(cols[k], paste0(cols[k - 1L], "_level"))) {
      v == as.character(d[[cols[k - 1L]]])
    } else v %in% cols[k]
    part <- .plan_n_partition(d, cols, k, key, at & own & kvar %in% TRUE,
                              sn, st, sep)
    # the key tabulated on its own states the table's population too:
    # its N is what the columns add up to (ard_stack(.by = ) says 254)
    if (k == 1L && is.null(total) && length(attr(part, "N")) == 1L) {
      total <- attr(part, "N")
    }
    attr(part, "N") <- NULL
    cf <- attr(part, "conflict")
    cf <- cf[setdiff(names(cf), names(got))]
    attr(part, "conflict") <- NULL
    # two different counts for one column at the same level: the ARD is
    # wrong (no template or SPEC makes one), so the header stops
    clash <- c(clash, cf)
    add(part)
    s <- .plan_n_summaries(v, ctx, sn, st, key, at & !own & !sent)
    add(s$n)
    miss <- setdiff(names(s$why), names(got))
    why <- c(why, s$why[miss])
    # the columns' order: declared levels first, then the frame's own
    ord <- .ard_key_order(d[at, , drop = FALSE], cols[seq_len(k)], key[at])
    lv <- sp$levels[[cols[1L]]]
    if (!is.null(lv)) {
      top <- vapply(strsplit(ord, sep, fixed = TRUE), `[`, "", 1L)
      ord <- ord[order(match(top, lv), seq_along(ord))]
    }
    got <- got[c(intersect(ord, names(got)), setdiff(names(got), ord))]
    out <- c(out, got)
  }
  # plan_total(): the Total column's population is the study total the
  # ARD states (the key's own tabulation's N, ..ard_total_n..) -- the one
  # column it is; with two column keys, when the outer key is the one
  # folded (#1109), the Total group over the inner key's columns
  tt <- .plan_total_spec(plan)
  if (!is.null(tt) && 1L %in% .plan_total_fold(d, cols, .plan_total_keys(plan, d, cols), tt$over)) {
    if (!is.null(total)) {
      out[[tt$label]] <- total
    } else {
      why[[tt$label]] <- paste0(
        "the ARD states no study total for the Total column (tabulate the ",
        "column key on its own, or add cards::ard_total_n())")
    }
  }
  done()
}

# One number per key from the selected rows, or nothing for that key.
.plan_n_unique <- function(st, key, sel) {
  sel <- sel & !is.na(st)
  if (!any(sel)) return(numeric(0))
  vals <- lapply(split(st[sel], key[sel]), unique)
  differ <- names(vals)[lengths(vals) > 1L]
  vals <- vals[lengths(vals) == 1L]
  structure(unlist(vals) %||% numeric(0), differ = differ)
}

# The key variable's own tabulation at depth `k`: `cols[k]` counted within
# each value of `cols[1..k-1]`.  Taken only where it is a partition -- its
# `n` add up to the one `N` those rows state -- because a key tabulated
# as an EVENT (the treatment of the subjects with an AE) is not the
# population split by arm.
.plan_n_partition <- function(d, cols, k, key, sel, sn, st, sep) {
  n_sel <- sel & sn %in% "n"
  if (!any(n_sel)) return(numeric(0))
  grp <- if (k == 1L) rep("", nrow(d)) else
    do.call(paste, c(lapply(cols[seq_len(k - 1L)], function(cc)
      as.character(d[[cc]])), list(sep = sep)))
  out <- numeric(0)
  bigs <- numeric(0)
  conflict <- character(0)   # column -> where its counts come from
  for (g in unique(grp[n_sel])) {
    i <- n_sel & grp == g
    n <- st[i]
    kk <- key[i]
    if (anyNA(n)) next
    # the same count stated twice (the groups counted by two analyses: a
    # GROUPN row -- the subjects per group, which clinical reporting calls
    # big N -- and an ard_stack(.by_stats = TRUE)) is one count; two
    # different counts for one column are not a column's number
    if (anyDuplicated(kk)) {
      one <- vapply(split(n, kk), function(x) length(unique(x)) == 1L, NA)
      if (!all(one)) {
        src <- .plan_n_source(d)[i]
        for (b in names(one)[!one]) {
          j <- kk == b
          conflict[[b]] <- paste0(src[j], " says ", n[j], collapse = ", ")
        }
        next
      }
      keep <- !duplicated(kk)
      n <- n[keep]
      kk <- kk[keep]
    }
    big <- unique(st[sel & sn %in% "N" & grp == g])
    if (length(big) != 1L || is.na(big) || !isTRUE(all.equal(sum(n), big))) {
      next
    }
    out <- c(out, stats::setNames(n, kk))
    bigs <- c(bigs, big)
  }
  # the population the partition splits -- at depth 1, the whole table's;
  # and the columns two different counts were stated for
  structure(out, N = bigs, conflict = conflict)
}

# The reason a column's N is two different counts (.plan_n_read()), which
# stops the header (.plan_n_warn())
.plan_n_clash_text <- "the ARD states two different counts for this column"

# Where each ARD row comes from, to name it in a message: its
# `analysis_id`, else its `context`, else its `variable`.
.plan_n_source <- function(d) {
  pick <- function(col) {
    if (col %in% names(d)) as.character(.ard_unlist_col(d[[col]])) else
      rep(NA_character_, nrow(d))
  }
  aid <- pick("analysis_id")
  ctx <- pick("context")
  v <- pick("variable")
  ifelse(!is.na(aid), paste0("analysis_id ", aid),
         ifelse(!is.na(ctx), paste0("context ", ctx), paste0("variable ", v)))
}

# The analysis summaries' `N`, where it can be trusted to be a column's
# population, and why not where it cannot.
.plan_n_summaries <- function(v, ctx, sn, st, key, sel) {
  idx <- which(sel & sn %in% "N" & !is.na(st))
  none <- list(n = numeric(0), why = character(0))
  if (!length(idx)) return(none)
  who <- paste(v[idx], ctx[idx], sep = "\r")
  tabs <- list()
  split_up <- character(0)
  for (s in unique(who)) {
    j <- idx[who == s]
    vals <- lapply(split(st[j], key[j]), unique)
    # more than one N per column is not a column's number -- one per
    # visit, per parameter, per row
    if (any(lengths(vals) != 1L)) {
      split_up <- c(split_up, sub("\r.*$", "", s))
      next
    }
    tabs[[s]] <- unlist(vals)
  }
  out <- numeric(0)
  why <- character(0)
  # Variables that disagree for ANY column are counting their own
  # non-missing values, so where they happen to agree it is chance
  # (80 and 80 for one arm, 79 and 80 for the next), not a population.
  clash <- character(0)
  for (kk in unique(key[idx])) {
    vals <- unlist(lapply(tabs, function(t) if (kk %in% names(t)) t[[kk]]))
    if (length(unique(vals)) > 1L) {
      clash <- c(clash, paste0(kk, " -- ", paste0(
        sub("\r.*$", "", names(vals)), " ", vals, collapse = ", ")))
    }
  }
  for (kk in unique(key[idx])) {
    have <- Filter(function(t) kk %in% names(t), tabs)
    if (!length(have)) {
      why[[kk]] <- sprintf(paste0(
        "%s states an N per row (a visit, a parameter), not one per column"),
        paste(unique(split_up), collapse = ", "))
      next
    }
    vals <- vapply(have, function(t) t[[kk]], 0)
    vars <- sub("\r.*$", "", names(have))
    hier <- grepl("hierarch", sub("^[^\r]*\r", "", names(have)))
    if (length(clash)) {
      why[[kk]] <- sprintf(
        "the analysis variables state different N (%s)", clash[[1L]])
    } else if (any(hier) || length(unique(vars)) >= 2L) {
      out[[kk]] <- vals[[1L]]
    } else {
      why[[kk]] <- sprintf(paste0(
        "only %s states an N (%s) -- the count of its non-missing ",
        "values, not necessarily the analysis set"), vars[[1L]], vals[[1L]])
    }
  }
  list(n = out, why = why)
}

# Every token a header cell may carry, with what it resolves to.
# `print()` shows this because the answer is otherwise invisible:
# the values come from the ARD and the columns from the spread, and
# neither is written in the call.  One row a token: its values as they
# are (a list column) and as print() shows them (`text`).
.plan_header_tokens <- function(plan) {
  tbl <- plan$cache$table
  hdr <- .plan_merge(.plan_of(plan, "header"))
  hn <- .plan_header_n(hdr)
  why <- NULL
  nvals <- tryCatch(.plan_n_values(plan, hn), error = function(e) {
    why <<- conditionMessage(e)
    NULL
  })
  toks <- if (is.list(nvals) && !is.null(names(nvals)) &&
              any(nzchar(names(nvals)))) nvals
          else if (is.null(nvals)) list() else list(n = nvals)
  cols <- if (is.null(tbl)) NULL else .plan_spread_cols(plan, tbl)
  sep <- .plan_sep(plan)
  rows <- list()
  add <- function(token, kind, values, text, resolved = TRUE,
                  note = NA_character_) {
    rows[[length(rows) + 1L]] <<- list(token = token, kind = kind,
                                       values = list(values), text = text,
                                       resolved = resolved, note = note)
  }
  # A token that cannot be resolved is the one worth printing: saying
  # nothing is what sent you here.
  if (!is.null(why) && !is.null(hn)) {
    first <- strsplit(why, "\n", fixed = TRUE)[[1L]][1L]
    add("{n}", "population", NULL, paste0("-- NOT resolved: ", first),
        FALSE, first)
  }
  # Show the values, not a description of them: a denominator, and the
  # text a level prints as, are the things you came to check.
  show <- function(v) {
    if (length(v) == 1L && is.null(names(v))) {
      return(paste0("= ", format(v, trim = TRUE)))
    }
    nm <- names(v) %||% rep("", length(v))
    one <- paste0(ifelse(nzchar(nm), paste0(nm, " = "), ""),
                  vapply(v, function(z) format(z, trim = TRUE), ""))
    txt <- paste0("= c(", paste(one, collapse = ", "), ")")
    if (nchar(txt) > 96L) {
      keep <- 0L
      w <- 0L
      for (i in seq_along(one)) {
        w <- w + nchar(one[i]) + 2L
        if (w > 80L) break
        keep <- i
      }
      keep <- max(keep, 1L)
      txt <- paste0("= c(", paste(one[seq_len(keep)], collapse = ", "),
                    ", ... ", length(one) - keep, " more)")
    }
    txt
  }
  if (!is.null(cols) && length(cols)) {
    pp <- strsplit(cols, sep, fixed = TRUE)
    lv <- max(vapply(pp, length, 1L))
    lvl <- function(i) unique(vapply(pp, function(z)
      if (i <= length(z)) z[i] else NA_character_, ""))
    leaf <- unique(vapply(pp, function(z) z[length(z)], ""))
    leaf <- leaf[!is.na(leaf)]
    add("{col}", "column", leaf, show(leaf))
    if (lv > 1L) {
      for (i in seq_len(lv)) {
        v <- lvl(i)
        v <- v[!is.na(v)]
        add(paste0("{col", i, "}"), "column", v, show(v))
      }
    }
  }
  for (nm in names(toks)) {
    v <- toks[[nm]]
    why_n <- attr(v, "why", exact = TRUE)
    tok <- paste0("{", nm, "}")
    if (!length(v)) {
      note <- if (length(why_n)) why_n[[1L]] else
        "the ARD states no population size for these columns"
      add(tok, "population", NULL, paste0("-- NOT resolved: ", note), FALSE,
          note)
      next
    }
    add(tok, "population", unlist(v), show(v))
    if (length(why_n)) {
      note <- paste0(paste0(ifelse(names(why_n) == ".all", "",
                                   paste0(names(why_n), ": ")), why_n)[[1L]],
                     if (length(why_n) > 1L)
                       sprintf(" (+%d more)", length(why_n) - 1L))
      add(paste0(tok, " NOT resolved"), "population", NULL,
          paste0("-- ", note), FALSE, note)
    }
    # the leaves only: a vector keyed at several depths holds each
    # subject once per depth
    nmv <- names(v) %||% character(0)
    lv <- v
    if (length(nmv) && !is.null(cols)) {
      leafy <- intersect(cols, nmv)
      if (length(leafy)) lv <- v[leafy]
    } else if (length(nmv)) {
      dep <- lengths(strsplit(nmv, sep, fixed = TRUE))
      lv <- v[dep == max(dep)]
    }
    # a Total column (plan_total()) is the sum of the others, not one of
    # the parts
    tc <- .plan_total_spec(plan)$label
    if (!is.null(tc) && length(names(lv))) {
      lv <- lv[!.plan_total_of(names(lv), tc, sep)]
    }
    if (length(names(lv))) lv <- v[.plan_n_once(v, names(lv))]
    tot <- suppressWarnings(sum(as.numeric(unlist(lv)), na.rm = TRUE))
    add(paste0("{", nm, ":sum}"), "sum", tot, paste0(
      "= ", format(tot, trim = TRUE),
      " over every column (less over a spanner: its own columns)"))
    for (k in names(v) %||% character(0)) {
      add(paste0("{", nm, ":", k, "}"), "one", v[[k]],
          paste0("= ", format(v[[k]], trim = TRUE)))
    }
  }
  if (!length(rows)) {
    return(data.frame(token = character(), kind = character(),
                      values = I(list()), text = character(),
                      resolved = logical(), note = character(),
                      stringsAsFactors = FALSE))
  }
  out <- data.frame(
    token = vapply(rows, `[[`, "", "token"),
    kind = vapply(rows, `[[`, "", "kind"),
    text = vapply(rows, `[[`, "", "text"),
    resolved = vapply(rows, `[[`, NA, "resolved"),
    note = vapply(rows, function(r) as.character(r$note), ""),
    stringsAsFactors = FALSE)
  out$values <- lapply(rows, function(r) r$values[[1L]])
  out[c("token", "kind", "values", "text", "resolved", "note")]
}

#' The tokens a plan's column header may carry, with their values
#'
#' What `print(plan)` lists under "header tokens", as data: one row per
#' token a [plan_col_header()] cell may carry, with the values it resolves
#' to here.  A program that offers them (a GUI's "insert" menu that shows
#' each token's values) reads this instead of the printed text.
#'
#' * `kind = "column"`: `{col}` (the leaf of each spread column's name) and,
#'   with several `cols` keys, `{col1}`, `{col2}`, ... (each depth's
#'   values) -- known once the table has been made, which this does.
#' * `kind = "population"`: `{n}` (and the other names of
#'   `plan_col_header(values = )`), each column's population from the ARD;
#'   `resolved = FALSE` with the reason in `note` when the ARD does not state
#'   it.
#' * `kind = "sum"`: `{n:sum}`, the total over every column (over a spanner,
#'   over its own columns).
#' * `kind = "one"`: `{n:<column>}`, one column's value.
#'
#' @param .plan A [table_plan()].
#' @return A data frame: `token`, `kind`, `values` (a list column: the
#'   values, named by column where they are), `text` (as `print()` shows
#'   them), `resolved`, `note`.
#' @seealso [plan_col_header()]
#' @examples
#' if (requireNamespace("cards", quietly = TRUE)) {
#'   ard <- normalize_ard(cards::ard_stack(cards::ADSL, .by = ARM,
#'     cards::ard_summary(variables = AGE)))
#'   p <- table_plan(ard, cols = "ARM") |>
#'     plan_col_header(values = list(n = TRUE))
#'   plan_header_tokens(p)[, c("token", "text")]
#' }
#' @export
plan_header_tokens <- function(.plan) {
  if (!inherits(.plan, "table_plan")) {
    .ard_stop("plan_header_tokens(): expected a table_plan.")
  }
  # the column tokens need the table: make it once (the cache keeps it)
  if (is.null(.plan$cache$table)) {
    try(suppressMessages(suppressWarnings(plan_apply(.plan, "table"))),
        silent = TRUE)
  }
  .plan_header_tokens(.plan)
}

# The denominator, read once, with the keys table_plan() already has.
.plan_n_values <- function(plan, n, data = plan$data, page = NULL) {
  if (is.null(n)) return(NULL)
  sp <- .plan_spread_args(plan)
  # A page split by a group value (a lab parameter) has two populations:
  # its own -- the subjects with that test, the rows carrying the page
  # key -- and the table's -- the analysis set, rows without it.  Which
  # one a header says is the author's choice, `"page"` or `"table"`;
  # both must be in the ARD, and neither is filled in from elsewhere.
  if (!is.null(page)) {
    g <- as.character(data[[page$col]])
    mine <- data[!is.na(g) & g == page$value, , drop = FALSE]
    rest <- data[is.na(g), , drop = FALSE]
    attr(rest, "ard_total_n") <- .ard_total_n_of(data)
  }
  read <- function(scope) {
    if (is.null(page)) return(.plan_n_read(plan, sp, data))
    tbl <- .plan_n_read(plan, sp, rest)
    if (identical(scope, "table")) return(tbl)
    own <- .plan_n_read(plan, sp, mine)
    out <- .plan_n_join(own, tbl)
    if (identical(scope, "auto") && .plan_n_differ(own, tbl)) {
      attr(out, "choice") <- TRUE
    }
    out
  }
  one <- function(v) {
    scope <- if (isTRUE(v)) "auto"
             else if (is.character(v) && length(v) == 1L &&
                      v %in% c("page", "table")) v
    if (is.character(v) && is.null(scope)) {
      .ard_stop(sprintf(paste0(
        "plan_col_header(values = list(n = %s)): a population is \"page\" (each ",
        "page's own) or \"table\"\n  (the analysis set); numbers are ",
        "given as numbers, or a function of the data."), sQuote(v[1L])))
    }
    if (!is.null(scope)) {
      if (is.null(sp$cols)) {
        # one column ("All", no column key): its N is the total the ARD
        # states (cards::ard_total_n())
        tot <- .plan_n_one(data)
        if (is.na(tot)) {
          .ard_stop(paste0(
            "plan_col_header(values = list(n = TRUE)): a table of one column (no ",
            "`cols`) reads its N from\n  the ARD's total -- add ",
            "cards::ard_total_n() to the ARD -- or give the number."))
        }
        return(structure(c(All = tot), total = tot, why = character()))
      }
      # Only a number the ARD STATES as a population size, at every
      # depth of the keys; what it does not state is left out, and the
      # header prints NA there and says why (see .plan_n_read()).
      # pull_ard() is not asked: it reads an analysis variable's `N`,
      # the count of its non-missing values.
      return(read(scope))
    }
    if (is.function(v)) {
      return(v(if (is.null(page)) data else rbind(mine, rest)))
    }
    v
  }
  if (is.list(n) && !is.null(names(n)) && any(nzchar(names(n)))) {
    return(lapply(n, one))
  }
  one(n)
}

# The data column the pages are split on, and each page's value of it,
# when the plan splits pages by a group value.  A page whose name is not
# a value of that column (relabelled, or cut further) gets NULL and falls
# back to the whole table's numbers: a page never borrows another's.
.plan_page_group <- function(plan, page_names) {
  src <- .plan_page_col(plan)
  if (is.null(src) || is.null(page_names)) return(NULL)
  raw <- .ard_first_seen(plan$data[[src]])
  value <- lapply(page_names, function(nm) {
    if (nm %in% raw) return(nm)
    # a value cut into several pages ("ALT...1"): its name less the tail,
    # so "ALT2...1" is never read as "ALT" (#1211)
    b <- .page_name_base(nm)
    if (b %in% raw) return(b)
    hit <- raw[startsWith(nm, raw)]
    if (length(hit)) hit[which.max(nchar(hit))] else NULL
  })
  list(col = src, value = value)
}

# plan_paginate_group(heading = ): each page's name -- the heading
# rtf_tables(auto_section = TRUE) puts in the section header and
# `auto_title = TRUE` above the table -- from a template.  `{value}` is the
# page's value as printed, `{n}` the page's population as the ARD states
# it: the page variable's own tabulation (cards::ard_tabulate(adsl,
# variables = TRT01A), the `.key_own` rows), never an analysis's `N`.  The
# "...n" tail of a page in several parts is kept, and the page's own keys
# (rtf_paginate_meta) are not touched.
.plan_page_headings <- function(plan, out) {
  h <- .plan_merge(.plan_of(plan, "group"))[[".heading"]]
  pb <- .plan_merge(.plan_of(plan, "pages"))
  na_label <- pb[[".na_label"]]
  by_rows <- is.null(h) && !is.null(pb[[".heading"]])
  if (by_rows) h <- pb[[".heading"]]
  verb <- if (by_rows) "plan_paginate_rows(heading = )"
          else "plan_paginate_group(heading = )"
  if (inherits(out, "rtftable") || is.null(names(out))) return(out)
  # the sentence alone (plan_empty()): no page value to name, so no heading
  if (isTRUE(plan$cache$empty) && isTRUE(plan$cache$empty_alone) &&
      (!is.null(h) || !is.null(pb[[".heading"]]))) {
    names(out) <- rep("", length(out))
    return(out)
  }
  nm <- names(out)
  base <- .page_name_base(nm)
  tail <- substring(nm, nchar(base) + 1L)
  # a blank BY value says `na_label`, in the heading and in the page's name
  blank_val <- function(v) is.na(v) | !nzchar(trimws(v))
  if (is.null(h)) {
    if (length(na_label) && nzchar(na_label) && length(pb$page_by) == 1L) {
      b <- blank_val(base)
      names(out)[b] <- paste0(na_label, tail[b])
    }
    return(out)
  }
  # several page_by columns: each page's values by column, from the page
  # itself (rtf_paginate_meta$page_values), into the heading's `{<column>}`
  if (by_rows && length(pb$page_by) > 1L) {
    filled <- vapply(seq_along(out), function(i) {
      meta <- attr(out[[i]]$data, "rtf_paginate_meta", exact = TRUE)
      v <- meta$page_values
      vals <- as.list(if (is.null(v)) character() else v[intersect(names(v), pb$page_by)])
      if (length(na_label)) vals[blank_val(unlist(vals))] <- na_label
      .fill_text_tokens(h, vals, verb)
    }, character(1L))
    names(out) <- paste0(filled, tail)
    return(out)
  }
  pg <- if (by_rows) .plan_page_by_values(plan, pb$page_by, base)
        else .plan_page_group(plan, base)
  wants_n <- "n" %in% .text_tokens(h)
  missed <- character(0)
  shown <- base
  if (by_rows && length(na_label)) shown[blank_val(shown)] <- na_label
  filled <- vapply(seq_along(out), function(i) {
    n <- NA
    if (wants_n) {
      n <- if (is.null(pg) || is.null(pg$value[[i]])) NA
           else .plan_page_own_n(plan$data, pg$col, pg$value[[i]])
      if (is.na(n)) missed <<- c(missed, base[[i]])
    }
    .fill_text_tokens(h, list(value = shown[[i]], n = if (is.na(n)) "NA" else n),
                      verb)
  }, character(1L))
  if (length(missed)) {
    warning(sprintf(paste0(
      "%s: the ARD states no population for %s, ",
      "so `{n}` is NA.
  A page's N is its variable's own tabulation: bind ",
      "cards::ard_tabulate(adsl, variables = %s)."),
      verb, paste(sQuote(unique(missed)), collapse = ", "),
      if (is.null(pg)) "<the page variable>" else pg$col), call. = FALSE)
  }
  names(out) <- paste0(filled, tail)
  out
}

# plan_paginate_group(heading_at = ) (or plan_paginate_rows()'s, for the BY
# pages): each page carries it as `rtf_heading_at`, the default of
# rtf_tables(auto_section = , auto_title = ) -- an attribute of the page, as
# its titles are, so it goes wherever the page goes.
.plan_heading_at <- function(plan, out) {
  at <- .plan_merge(.plan_of(plan, "group"))[[".heading_at"]]
  if (is.null(at)) at <- .plan_merge(.plan_of(plan, "pages"))[[".heading_at"]]
  if (is.null(at)) return(out)
  if (inherits(out, "rtftable")) {
    attr(out, "rtf_heading_at") <- at
    return(out)
  }
  for (i in seq_along(out)) attr(out[[i]], "rtf_heading_at") <- at
  out
}

# Where a page's name prints: one of section / title / none, or NULL.
.plan_check_heading_at <- function(heading_at, verb) {
  if (is.null(heading_at)) return(NULL)
  ok <- c("section", "title", "none")
  if (!is.character(heading_at) || length(heading_at) != 1L || !heading_at %in% ok) {
    .ard_stop(sprintf('%s(heading_at = ) is one of "section", "title", "none".', verb))
  }
  heading_at
}

# The BY pages' (plan_paginate_rows(page_by = )) data column and each page's
# value of it, as .plan_page_group() says them for a page per value.
.plan_page_by_values <- function(plan, page_by, page_names) {
  r <- plan$roles$rows
  src <- if (!is.null(names(r)) && page_by %in% names(r)) r[[page_by]] else page_by
  if (!is.character(src) || length(src) != 1L || !src %in% names(plan$data)) {
    return(NULL)
  }
  raw <- .ard_first_seen(plan$data[[src]])
  list(col = src, value = lapply(page_names, function(nm)
    if (nm %in% raw) nm else NULL))
}

# A page heading is one template text.
.plan_check_heading <- function(heading, verb) {
  if (!is.null(heading) && (!is.character(heading) || length(heading) != 1L ||
                            is.na(heading) || !nzchar(heading))) {
    .ard_stop(sprintf(paste0("%s(heading = ) is one text with `{value}` and ",
                             "`{n}`: \"Treatment: {value} (N={n})\"."), verb))
  }
}

# The page variable's own tabulation: the `n` of its `.key_own` row for one
# value, or NA when the ARD has none (or more than one number).
.plan_page_own_n <- function(d, col, value) {
  if (!all(c(".key_own", "variable", "stat_name", "stat", col) %in% names(d))) {
    return(NA)
  }
  hit <- d[d$.key_own %in% TRUE & d$variable %in% col & d$stat_name %in% "n" &
             as.character(d[[col]]) %in% value, , drop = FALSE]
  v <- unique(suppressWarnings(as.numeric(unlist(hit$stat))))
  if (length(v) == 1L && !is.na(v)) v else NA
}

# The data's column that a page split by a group value is split on
# (plan_paginate_group(), or plan_paginate_rows(page_by = ) with one key,
# #1211), or NULL when the pages are not split so.
.plan_page_col <- function(plan) {
  gcol <- .plan_page_group_key(plan)
  if (is.null(gcol)) {
    pb <- .plan_merge(.plan_of(plan, "pages"))$page_by
    if (length(pb) != 1L) return(NULL)
    gcol <- pb
  }
  r <- plan$roles$rows
  src <- if (!is.null(names(r)) && gcol %in% names(r)) r[[gcol]] else gcol
  if (!is.character(src) || length(src) != 1L ||
      !src %in% names(plan$data)) {
    return(NULL)
  }
  src
}

#' The populations a column header's `{n}` can say
#'
#' Which numbers the ARD states for `{n}`, before choosing one: a GUI that
#' asks "what does the header's `{n}` count?" shows each choice with its
#' values.  A table whose pages are split by a group value (a lab
#' parameter, with [plan_paginate_group()], or [plan_paginate_rows()] with
#' one `page_by` key) has two:
#'
#' * `scope = "page"`: each page's own -- the rows carrying the page's key
#'   (the subjects with that test), what `plan_col_header(values = list(n =
#'   "page"))` prints;
#' * `scope = "table"`: the table's -- the rows without the page key (the
#'   analysis set), the same on every page, what `n = "table"` prints.
#'
#' A table not split so has one, `scope = "all"`.  The numbers are the ones
#' [plan_col_header()] reads with `values = list(n = TRUE)` or a scope: only
#' a number the ARD states as a population size; a column it does not state
#' has no row.
#'
#' @param .plan A [table_plan()] with `cols`.
#' @return A data frame: `scope` (`"all"`, `"page"` or `"table"`), `page`
#'   (the page's group value; `NA` but on `"page"` rows), `column` (the
#'   spread column's key, as `{n:<column>}` names it; `NA` for the
#'   population over all the columns, what a spanning cell's `{n}` reads),
#'   `value`.  Attribute `differ`: `TRUE` when a page's numbers and the
#'   table's are not the same, so which one `{n}` says is a choice (left
#'   unmade, the pages' are used, with a warning); `page_col`: the column
#'   the pages are split on (`NULL` when they are not).
#' @seealso [plan_col_header()], [plan_header_tokens()]
#' @examples
#' if (requireNamespace("cards", quietly = TRUE)) {
#'   ard <- normalize_ard(cards::ard_stack(cards::ADSL, .by = ARM,
#'     cards::ard_summary(variables = AGE)))
#'   plan_n_candidates(table_plan(ard, cols = "ARM"))
#' }
#' @export
plan_n_candidates <- function(.plan) {
  if (!inherits(.plan, "table_plan")) {
    .ard_stop("plan_n_candidates(): expected a table_plan.")
  }
  rows <- function(n, scope, page) {
    nm <- names(n) %||% rep("", length(n))
    tot <- attr(n, "total", exact = TRUE)
    # no number and no total: no row (the ARD states none for these columns)
    if (!length(n) && is.null(tot)) {
      scope <- character(0)
      page <- character(0)
    }
    data.frame(scope = scope, page = page,
               column = c(nm, if (!is.null(tot)) NA_character_),
               value = c(unname(as.numeric(n)), if (!is.null(tot)) as.numeric(tot)),
               stringsAsFactors = FALSE)
  }
  none <- rows(numeric(0), character(0), character(0))
  attr(none, "differ") <- FALSE
  sp <- .plan_spread_args(.plan)
  if (is.null(sp$cols)) return(none)
  data <- .plan$data
  src <- .plan_page_col(.plan)
  if (is.null(src)) {
    out <- rows(.plan_n_read(.plan, sp, data), "all", NA_character_)
    attr(out, "differ") <- FALSE
    return(out)
  }
  # as .plan_n_values() reads them: the table's from the rows without the
  # page key, a page's from its own rows and the table's for what it lacks
  g <- as.character(data[[src]])
  rest <- data[is.na(g), , drop = FALSE]
  attr(rest, "ard_total_n") <- .ard_total_n_of(data)
  tbl <- .plan_n_read(.plan, sp, rest)
  parts <- list()
  differ <- FALSE
  for (v in setdiff(.ard_first_seen(data[[src]]), NA)) {
    own <- .plan_n_read(.plan, sp, data[!is.na(g) & g == v, , drop = FALSE])
    differ <- differ || .plan_n_differ(own, tbl)
    parts[[length(parts) + 1L]] <- rows(.plan_n_join(own, tbl), "page", as.character(v))
  }
  out <- do.call(rbind, c(parts, list(rows(tbl, "table", NA_character_))))
  rownames(out) <- NULL
  attr(out, "differ") <- differ
  attr(out, "page_col") <- src
  out
}

# A page's own numbers first, then the table's for what the page lacks.
.plan_n_join <- function(x, y) {
  keep <- setdiff(names(y) %||% character(0), names(x))
  out <- c(x, y[keep])
  wx <- attr(x, "why", exact = TRUE)
  wy <- attr(y, "why", exact = TRUE)
  attr(out, "total") <- attr(x, "total", exact = TRUE) %||%
    attr(y, "total", exact = TRUE)
  why <- c(wx, wy[!names(wy) %in% names(wx)])
  attr(out, "why") <- why[!names(why) %in% names(out)]
  out
}

# Do the page and the table state DIFFERENT numbers for the same thing?
# Then "which N" is a choice the author has to make.
.plan_n_differ <- function(own, tbl) {
  k <- intersect(names(own), names(tbl))
  if (length(k) && any(own[k] != tbl[k])) return(TRUE)
  a <- attr(own, "total", exact = TRUE)
  b <- attr(tbl, "total", exact = TRUE)
  !is.null(a) && !is.null(b) && !isTRUE(all.equal(a, b))
}

# One warning for the pages whose ARD states two populations and whose
# header did not say which it wants.
.plan_n_choice_warn <- function(pages) {
  warning(paste(c(
    sprintf(paste0("Column header: the ARD states two populations for ",
                   "page%s %s --"), if (length(pages) > 1L) "s" else "",
            paste(sQuote(utils::head(pages, 4L)), collapse = ", ")),
    "  the page's own (e.g. the subjects with that test) and the table's (the analysis set).",
    "  {n} used the page's.  Say which: plan_col_header(values = list(n = \"page\")) or \"table\"",
    "  (tables sheet: header_n = page | table), or both: values = list(n = \"page\", N = \"table\")."),
    collapse = "\n"), call. = FALSE)
}

# `n = "page"` / `"table"` / list of them, as the tables sheet writes it;
# NULL for anything else (numbers, a function, TRUE).
.plan_scope_text <- function(n) {
  sc <- function(v) is.character(v) && length(v) == 1L &&
    v %in% c("page", "table")
  if (sc(n)) return(n)
  if (is.list(n) && length(n) && !is.null(names(n)) &&
      all(vapply(n, sc, NA))) {
    return(paste(paste(names(n), "=", unlist(n)), collapse = " | "))
  }
  NULL
}

.plan_to_pages <- function(plan, tbl) {
  hdr <- .plan_merge(.plan_of(plan, "header"))
  n_req <- .plan_header_n(hdr)
  # a stack of parts reads the header's n off the first plan (its ARD)
  n_plan <- plan$cache$n_plan %||% plan
  nvals <- .plan_n_values(n_plan, n_req)

  tbl <- .plan_digits_display(plan, tbl)

  .plan_remember(plan, "table", tbl)

  stub <- .plan_resolve(plan, "stub")
  if (length(stub) && is.null(stub$vars)) {
    stub$vars <- .plan_stub_vars(plan, tbl)
  }
  before <- isTRUE(stub$before)
  stub$before <- NULL
  pre <- tbl
  if (length(stub) && before) {
    # only what the caller named: stub_cols() has its own defaults, and
    # handing it NULL is not the same as leaving it alone
    a <- list(vars = stub$vars, label = stub$name, indent = stub$indent,
              group_summary = stub$group_summary)
    a <- a[!vapply(a, is.null, logical(1L))]
    # a change of a page key -- page_by or plan_paginate_group()'s --
    # writes the heading rows again (stub_cols()), so a page opens with its
    # own headings
    pb <- intersect(.plan_page_keys(plan), names(tbl))
    if (length(pb) && nrow(tbl)) {
      attr(tbl, "rtf_stub_break") <- do.call(paste, c(lapply(pb, function(k) {
        .fill_page_by_gaps(as.character(tbl[[k]]))
      }), list(sep = "\r")))
    }
    tbl <- do.call(stub_cols, c(list(data = tbl), a))
    # The page keys, carried on every row: a heading row the fold added has
    # none, and a page key with gaps reads as a group value only on its
    # first row -- a page per data row (#1108).  A heading row takes the
    # keys of the row it introduces (at the foot, of the row it follows),
    # as plan_append()'s fold and the page_by split do.
    pk <- intersect(pb, names(tbl))
    src <- attr(tbl, "rtf_stub_src", exact = TRUE)
    if (length(pk) && length(src) == nrow(tbl) && anyNA(src) &&
        !all(is.na(src))) {
      s <- .carry_back(src)
      s[is.na(s)] <- .carry_forward(src)[is.na(s)]
      for (k in pk) {
        lb <- attr(pre[[k]], "label", exact = TRUE)
        tbl[[k]] <- pre[[k]][s]
        if (!is.null(lb)) attr(tbl[[k]], "label") <- lb
      }
    }
    # (stub_cols() puts the folded column first)
    if (!is.null(stub$heading)) attr(tbl[[1L]], "rtf_heading") <- stub$heading
  }

  lst <- .plan_merge(.plan_of(plan, "listing"))
  rtf <- .plan_rtf_args(plan, tbl)
  if (length(lst)) {
    cols <- lst$cols; lst$cols <- NULL
    lst <- lst[!vapply(lst, is.null, logical(1L))]
    # a listing of no record, the sentence alone: not wrapped at a column's
    # width (one cell across the table, FR-PL1009)
    if (isTRUE(plan$cache$empty) && isTRUE(plan$cache$empty_alone)) {
      cols <- lapply(cols, function(cl) { cl$width <- NULL; cl })
    }
    # plan_blanks(where = "records") is a listing's record separator, and
    # where = "none" takes it away (the multiline type ends each record
    # with one)
    if (identical(rtf$blank_rows, "records")) {
      lst$blank_row <- TRUE
      rtf$blank_rows <- NULL
    } else if (identical(rtf$blank_rows, "none")) {
      lst$blank_row <- FALSE
      rtf$blank_rows <- NULL
    }
    rtf$listing <- do.call(listing_spec, c(list(cols = cols), lst))
  } else if (identical(rtf$blank_rows, "none")) {
    rtf$blank_rows <- NULL
  } else if (identical(rtf$blank_rows, "between_parts")) {
    .ard_stop(paste0(
      "plan_blanks(where = \"between_parts\") separates the parts of a table, ",
      "and this plan\n  has no plan_append().  Between the groups of a table ",
      "is where = \"between_groups\"."))
  } else if (identical(rtf$blank_rows, "records")) {
    .ard_stop(paste0(
      "plan_blanks(where = \"records\") separates the records of a listing, ",
      "and this plan\n  has no plan_listing().  Between the groups of a ",
      "table is where = \"between_groups\"."))
  }
  if (length(stub) && !before) {
    rtf$stub <- do.call(stub_spec, c(
      list(stub$vars),
      Filter(Negate(is.null), list(label = stub$name, indent = stub$indent,
                                   group_summary = stub$group_summary))))
    rtf$stub$heading <- stub$heading
    rtf <- rtf[!vapply(rtf, is.null, logical(1L))]
  }
  # done here, where the final column count is known
  if (!is.null(rtf$col_rel_width)) {
    w <- rtf$col_rel_width
    nfinal <- ncol(tbl) -
      (if (!is.null(rtf$stub)) length(rtf$stub$vars) - 1L else 0L) -
      length(intersect(rtf$drop_cols %||% character(0), names(tbl)))
    if (length(w) >= 1L && length(w) < nfinal) {
      rtf$col_rel_width <- c(w, rep(w[length(w)], nfinal - length(w)))
    }
  }

  st  <- .plan_merge(.plan_of(plan, "styles"))
  if (length(st)) {
    # The styles are built against the rows the plan can SEE.  Folding the
    # stub inside as_rtftables() adds heading rows the plan never saw, and
    # rtftable() would reject the length with nothing to say about why.
    if (!is.null(rtf$stub)) {
      .ard_stop(paste0(
        "plan_cell_style() needs plan_stub(before = TRUE).\n",
        "  Folded inside as_rtftables(), the stub adds group heading rows ",
        "the conditions\n  never saw, so a style would land on the ",
        "wrong row."))
    }
    rtf$cell_styles <- .plan_cell_styles(st, tbl, pre)
  }
  # a stack of parts: each part's styles, read off the stack already
  if (!is.null(plan$cache$cell_styles)) rtf$cell_styles <- plan$cache$cell_styles
  out <- .plan_stage(
    do.call(as_rtftables, c(list(x = tbl), rtf)), plan,
    c("group", "hide", "sort", "blanks", "pages", "style", "stub",
      "styles"))
  zs <- .plan_border_zones(plan)
  if (length(zs)) out <- do.call(style_zone, c(list(out), zs))
  # a border plan_cell_style(where = / a formula) put on a page's last row
  # gives way to the table's border_last_row, as border_group does
  if (!is.null(rtf$cell_styles)) out <- .plan_last_row_wins(out)
  # plan_empty(): the sentence's row -- one cell when alone, border_top
  out <- .plan_empty_rule(plan, out)

  # the `columns` sheet names the columns, so it is applied to the pages,
  # where the names are the ones printed (a folded stub, a hidden carrier)
  colset <- .plan_merge(.plan_of(plan, "columns"))
  spread <- .plan_spread_cols(plan, pre)
  if (length(colset$widths) && is.null(rtf$col_rel_width)) {
    out <- .plan_col_widths(out, colset$widths, spread, hidden = rtf$drop_cols %||% character())
  }
  # what tfl_as_table_spec() reads back: the columns and widths before the
  # column axis cuts them into blocks
  fp <- if (inherits(out, "rtftable")) out else out[[1L]]
  .plan_remember(plan, "pre_cols", list(
    names = names(fp$data), spread = intersect(spread, names(fp$data)),
    widths = fp$col_rel_width))

  if (!is.null(hdr$header)) {
    #  a function of the resolved `n`, so "(N=86)" is written once and
    #  the number comes from the ARD rather than from memory.  The
    #  header may need the finished table -- "a spanner over columns 3
    #  to the last" is a fact about the table, not about the ARD -- so
    #  a function of two arguments is given (values, table).
    #
    #  `cols` / `stub` are the same thing without the function, for
    #  the header that only repeats itself over the columns.
    build <- function(page_d, nv) {
      sc <- intersect(.plan_spread_cols(plan, pre), names(page_d))
      h <- if (inherits(hdr$header, "plan_header_cells"))
             .plan_header_cells_resolve(hdr$header, names(page_d), sc, plan)
           else if (!is.function(hdr$header)) hdr$header
           else if (length(formals(hdr$header)) >= 2L)
             hdr$header(nv, tbl)
           else hdr$header(nv)
      # the columns before the spread ones lead; plan_compare()'s, after
      # them, are no spread column and no lead either (#631)
      at <- match(sc, names(page_d))
      n_lead <- if (length(at)) min(at) - 1L else length(page_d) - length(sc)
      trail <- if (length(at)) names(page_d)[seq_along(page_d) > max(at)] else character(0)
      filled <- .plan_header_fill(h, nv, sc, n_lead, .plan_sep(plan),
                                  total_col = .plan_total_spec(plan)$label)
      list(raw = h, filled = .plan_header_trail(filled, n_lead + length(sc), trail))
    }
    first_d <- if (inherits(out, "rtftable")) out$data else out[[1L]]$data
    # Pages split by a group value (a lab parameter, a visit) each
    # describe their own population, so each page's `{n}` is read from
    # that page's rows of the ARD -- the subjects with an ALT result are
    # not the subjects with a haemoglobin one.
    pg <- if (is.null(n_req) || inherits(out, "rtftable")) NULL
          else .plan_page_group(plan, names(out))
    if (!is.null(pg)) {
      choice <- character(0)
      said <- character(0)
      for (i in seq_along(out)) {
        nv <- if (is.null(pg$value[[i]])) nvals
              else .plan_n_values(n_plan, n_req, page = list(
                col = pg$col, value = pg$value[[i]]))
        chose <- if (is.list(nv) && !is.numeric(nv))
          any(vapply(nv, function(z) isTRUE(attr(z, "choice")), NA))
          else isTRUE(attr(nv, "choice"))
        if (chose) choice <- c(choice, names(out)[i])
        # the same missing number on every page is one warning, not one
        # per page
        b <- withCallingHandlers(build(out[[i]]$data, nv),
          warning = function(w) {
            said <<- unique(c(said, conditionMessage(w)))
            invokeRestart("muffleWarning")
          })
        if (i == 1L) .plan_remember(plan, "header_raw", b$raw)
        args <- list(x = out[[i]], b$filled)
        if (is.data.frame(hdr$values)) args$values <- hdr$values
        out[[i]] <- do.call(set_col_header, args)
      }
      for (w in said) warning(w, call. = FALSE)
      if (length(choice)) .plan_n_choice_warn(choice)
    } else {
      b <- build(first_d, nvals)
      .plan_remember(plan, "header_raw", b$raw)
      # the tokens and the short-row rule, on whatever came back
      args <- list(x = out, b$filled)
      if (is.data.frame(hdr$values)) args$values <- hdr$values
      out <- do.call(set_col_header, args)
    }
  }

  if (length(colset$decimal)) {
    first_d <- if (inherits(out, "rtftable")) out$data else out[[1L]]$data
    # a name that is no column of the table stops
    # (#864); a hidden column is not printed, so it is left alone
    bad <- setdiff(colset$decimal,
                   c(names(first_d), ".values", rtf$drop_cols %||% character()))
    if (length(bad)) {
      .ard_stop(paste0(
        "plan_columns(decimal = ) names ", paste(sQuote(bad, FALSE), collapse = ", "),
        ", not a column of the table.\n",
        "  Its printed columns: ", paste(sQuote(names(first_d), FALSE), collapse = ", "),
        " (`.values` covers the value columns)."))
    }
    dc <- .plan_col_names(colset$decimal, names(first_d), spread)
    if (length(dc)) out <- set_decimal_split(out, cols = dc)
  }
  for (l in .plan_of(plan, "restyle")) {
    a <- l$args
    if (is.character(a$cols)) {
      first_d <- if (inherits(out, "rtftable")) out$data else out[[1L]]$data
      a$cols <- .plan_col_names(a$cols, names(first_d), spread)
    }
    f <- get(l$fun, envir = asNamespace("rtfreporter"), mode = "function")
    out <- do.call(f, c(list(out), a))
  }
  for (l in .plan_of(plan, "after")) {
    for (f in l$steps) out <- f(out)
  }
  # The column axis comes LAST: cutting the table into blocks renumbers
  # its columns, and everything that names a column by position -- a
  # plan_after() step like set_decimal_split(cols = 3:31) -- means the
  # table as it was written, not the first block of it.
  cp <- .plan_merge(.plan_of(plan, "colpages"))
  cp <- cp[!vapply(cp, is.null, logical(1L))]
  if (!is.null(cp$every)) cp <- .plan_colpages_every(cp, out) %||% list()
  cp <- .plan_colpages_args(cp)
  if (length(cp)) {
    out <- .plan_stage(do.call(paginate_cols, c(list(x = out), cp)),
                       plan, "colpages")
  }
  # the blocks that sit above and below the table on each page
  out <- .plan_blocks(plan, out)
  # each page's heading (plan_paginate_group(heading = )): last, since the
  # page names are what the header's page keys were read from
  out <- .plan_page_headings(plan, out)
  # and where it prints (plan_paginate_group(heading_at = )): rtf_tables()
  # reads it off the pages
  out <- .plan_heading_at(plan, out)
  out <- .plan_empty_no_header(plan, out)

  # the names plan_cell_style() / plan_style(widths = ) / plan_col_header() use:
  # read off the finished page rather than predicted
  first <- if (inherits(out, "rtftable")) out else out[[1L]]
  if (!is.null(first$data)) .plan_remember(plan, "printed", first$data)
  out
}

# plan_levels(SEX = c(F = "Female", M = "Male")): a named element is a value
# and its text, as factor(levels, labels) -- the values go to widen_ard()'s
# `levels`, their text to its `labels`, under what plan_labels() says: its
# text wins value by value, whatever the order the two were called in
# (plan_labels() names without ordering: a study's dictionary of headings,
# one variable's heading changed).  `variable = c(AGE = "Age (years)")` is a
# heading, under plan_labels(AGE = ) or plan_labels(variable = c(AGE = )).
.plan_levels_names <- function(out) {
  lv <- out$levels
  if (!length(lv)) return(out)
  lb <- out$labels %||% list()
  own_heading <- function(a) {
    x <- lb[[a]]
    (!is.null(x) && is.null(names(x)) && length(x) == 1L) ||
      (!is.null(names(x)) && a %in% names(x))
  }
  for (k in names(lv)) {
    x <- lv[[k]]
    if (is.list(x)) x <- unlist(x)
    nm <- names(x)
    if (!is.character(x) || is.null(nm) || !any(!is.na(nm) & nzchar(nm))) next
    named <- !is.na(nm) & nzchar(nm)
    lv[[k]] <- ifelse(named, nm, unname(x))
    txt <- x[named]
    if (identical(k, "variable")) txt <- txt[!vapply(names(txt), own_heading, NA)]
    if (!length(txt)) next
    own <- lb[[k]]
    # plan_labels() names a value by itself or by the text the order gives
    # it (plan_labels(SEX = c(Female = "Women")) is F); the same text both a
    # value and another value's text: the value, said
    if (is.character(own) && !is.null(names(own))) {
      vals <- lv[[k]]
      for (i in seq_along(own)) {
        n <- names(own)[i]
        by_txt <- names(txt)[txt == n]
        if (!length(by_txt)) next
        if (n %in% vals) {
          if (!identical(by_txt, n)) {
            message(sprintf(paste0("plan_labels(%s = ): %s is a value and the text plan_levels() ",
                                   "gives %s; it names the value %s."),
                            k, encodeString(n, quote = "\""), encodeString(by_txt[1L], quote = "\""),
                            encodeString(n, quote = "\"")))
          }
          next
        }
        names(own)[i] <- by_txt[1L]
      }
    }
    lb[[k]] <- if (is.null(own)) txt
      else if (is.null(names(own)) && length(own) == 1L && is.character(own)) c(stats::setNames(own, k), txt)
      else if (is.character(own) && !is.null(names(own))) c(txt[!names(txt) %in% names(own)], own)
      else own
  }
  out$levels <- lv
  if (length(lb)) out$labels <- lb
  out
}

# The populations a header's tokens ask the plan for: `values`, unless it
# is a table of per-page values (that one is set_col_header()'s own).  A
# single `n` entry is the value itself -- `list(n = TRUE)` is `TRUE` --
# so the one-token header resolves exactly as it always has.
.plan_header_n <- function(hdr) {
  v <- hdr$values
  if (is.null(v) || is.data.frame(v)) return(NULL)
  if (is.list(v) && identical(names(v), "n")) return(v[["n"]])
  v
}

# `plan_digits()` on a finished table: a key that names a column formats
# that column, and `.rows` formats the value columns by the value of the
# label column -- `.rows = c(Mean = 2, SD = "3s")`.  A number is the
# decimals and "3s" the significant digits, as everywhere else in the plan.
.plan_digits_display <- function(plan, tbl) {
  dig <- .plan_merge(.plan_of(plan, "digits"))
  cols <- if (identical(plan$kind, "wide")) setdiff(names(dig), ".rows")
          else plan$cache$digit_cols %||% character(0)
  if (!length(cols) && is.null(dig[[".rows"]])) return(tbl)
  rnd <- .plan_merge(.plan_of(plan, "round"))$rounding
  one <- function(d) {
    d <- d[[1L]]
    if (is.character(d) && grepl("^[0-9]+s$", trimws(d))) {
      list(signif = as.integer(sub("s$", "", trimws(d))))
    } else list(digits = as.integer(d))
  }
  for (k in cols) {
    tbl <- do.call(fmt_numeric, c(list(data = tbl, cols = k, rounding = rnd),
                                  one(dig[[k]])))
  }
  r <- dig[[".rows"]]
  if (!is.null(r)) {
    lb <- .plan_label_name(plan)
    if (!length(lb) || !lb %in% names(tbl)) {
      .ard_stop(paste0(
        "plan_digits(.rows = ) is keyed by the value of the label column, ",
        "and this table has none.\n  Columns: ",
        paste(utils::head(names(tbl), 8L), collapse = ", ")))
    }
    tbl <- fmt_numeric(tbl, cols = .plan_spread_cols(plan, tbl), by = lb,
                       formats = lapply(as.list(r), one), rounding = rnd)
  }
  tbl
}

# A digits key that is a VALUE of a row key (the parameter's name written
# at the top level) belongs one level down, under the row key.  One line for
# each such key (at most three), or "" when there is none.
.plan_digit_value_hint <- function(plan, src, miss) {
  if (!is.data.frame(src)) return("")
  rk <- unlist(lapply(plan$roles$rows %||% list(), function(r) {
    if (inherits(r, "formula")) character(0) else as.character(r)
  }), use.names = FALSE)
  cand <- unique(c(rk, grep("^group[0-9]+_level$", names(src), value = TRUE)))
  cand <- cand[cand %in% names(src)]
  out <- character(0)
  for (m in miss) {
    for (k in cand) {
      if (m %in% as.character(unlist(src[[k]]))) {
        out <- c(out, paste0("  ", sQuote(m), " is a value of ", k,
                             ": write plan_digits(", k, " = list(`", m,
                             "` = ...))\n"))
        break
      }
    }
  }
  paste(utils::head(out, 3L), collapse = "")
}

# A digits key must reach something: a variable (checked before the
# table is made) or a column of the table.  Silence is how a typo
# survives review -- "AST = 3" on a frame whose variable column is PARAM
# does nothing -- so a key that reaches nothing is an error.
.plan_check_digit_cols <- function(plan, tbl, keys, vars = FALSE, src = NULL) {
  miss <- setdiff(keys, names(tbl))
  if (!length(miss)) return(invisible(TRUE))
  .ard_stop(paste0(
    "plan_digits() names ", paste(sQuote(miss), collapse = ", "),
    ", which matched nothing.\n",
    "  A key is ",
    if (vars) "an analysis variable, a context, a kind (continuous / categorical), " else "",
    "a column of the table, `.rows` or \"default\".\n",
    .plan_digit_value_hint(plan, src, miss),
    "  Columns: ",
    paste(utils::head(names(tbl), 8L), collapse = ", ")))
}

# The `cols` keys are joined with the separator into the value columns'
# names, and as_rtftables() splits them back on it to build the spanning
# header.  A key value that contains it could not be split back.
.plan_check_key_sep <- function(plan, x) {
  if (!is.data.frame(x) || is.null(plan$roles$cols)) return(invisible(TRUE))
  sep <- .plan_sep(plan)
  keys <- intersect(unname(as.character(unlist(plan$roles$cols))), names(x))
  for (k in keys) {
    v <- unique(as.character(x[[k]]))
    bad <- v[!is.na(v) & grepl(sep, v, fixed = TRUE)]
    if (length(bad)) {
      .ard_stop(sprintf(paste0(
        "%s has a value containing the key separator %s (%s).\n",
        "  The column keys are joined with it, so the name could not be ",
        "split back.\n  Recode the value, or choose another separator ",
        "with plan_columns(sep = )."), sQuote(k), dQuote(sep, FALSE),
        sQuote(bad[1L])))
    }
  }
  invisible(TRUE)
}

# The columns the spread made: everything that is not a row key or the
# label.  Knowing them is what lets a header be written as ONE cell
# template instead of a function that reassembles the names.
.plan_spread_cols <- function(plan, tbl) {
  lb <- .plan_label_name(plan)
  setdiff(names(tbl), c(.plan_row_keys(plan), lb, .plan_compare_cols(plan, tbl),
                        .plan_wide_heads(plan, tbl)))
}

# A finished table's row-heading columns, which no role names: those
# plan_columns(row_title = ) gives (names or positions), else its first
# column -- not value columns, so `.values` leaves them out (#755).  None
# for a plan of an ARD (its row keys and label say them).
.plan_wide_heads <- function(plan, tbl) {
  if (!identical(plan$kind, "wide") || !ncol(tbl)) return(character(0))
  rt <- .plan_merge(.plan_of(plan, "columns"))$row_title
  if (is.null(rt)) return(names(tbl)[1L])
  rt <- if (is.numeric(rt)) names(tbl)[rt[rt >= 1 & rt <= ncol(tbl)]] else as.character(unlist(rt))
  intersect(rt, names(tbl))
}

# plan_compare()'s columns, which have no population and no `{col}`: the
# header leaves them to the author.
.plan_compare_cols <- function(plan, tbl) {
  cp <- .plan_of(plan, "compare")
  if (!length(cp)) return(character(0))
  spec <- cp[[length(cp)]]$compare
  nm <- names(spec$cols)
  if (is.null(spec$by)) return(intersect(nm, names(tbl)))
  b <- if (is.data.frame(plan$data) && spec$by %in% names(plan$data))
    .ard_first_seen(as.character(plan$data[[spec$by]])) else character(0)
  b <- b[!is.na(b)]
  # no comparison record: the values plan_levels() gives the column (#1179,
  # #1181)
  if (!length(b)) {
    b <- .plan_compare_by_values(
      .plan_merge(.plan_of(plan, "levels"), deep = "levels")$levels, spec$by)
  }
  cand <- if (length(nm) == 1L) b else
    as.vector(outer(b, nm, paste, sep = .plan_sep(plan)))
  intersect(cand, names(tbl))
}

# "arm name over (N=86)" is the commonest header in clinical work, and
# writing it needed a function only because the arms are not known
# until the table exists.  The plan knows them, so a template per
# HEADER ROW is enough: `{col}` is the column, `{n}` its denominator.
# Fill `{col}` / `{n}` in a header, and repeat a short row's last
# cell over the spread columns.  `cols` are the spread columns and
# `n_lead` the ones to the left of them.
#
# Several `cols` keys make a name like "Placebo____Negative", which
# nobody wants printed.  `{col}` is therefore the LEAF -- the last
# level, which is what a single header row over those columns says --
# and `{col1}`, `{col2}`, ... are the levels in order.  With one key
# the leaf is the whole name, so nothing changes there.  The hierarchy
# itself needs no header at all: as_rtftables(header_sep = ) builds
# the spanning rows from the same separator.
# Which spread columns are a Total's (plan_total()): the label is one of the
# levels of the column's key path -- "Total" (one key), "Placebo____Total" (an
# arm's), "Total____F" or "Total____Total" (the Total group's), also with
# several measures under it -- never the whole name only.  With no Total
# (`label` NULL) none is.
.plan_total_of <- function(cols, label, sep = "____") {
  if (is.null(label) || !length(cols)) return(rep(FALSE, length(cols)))
  vapply(strsplit(cols, sep, fixed = TRUE), function(z) any(z %in% label), NA)
}

.plan_header_fill <- function(h, nvals, cols, n_lead, sep = NULL,
                              total_col = NULL) {
  if (is.null(h) || !length(cols)) return(h)
  sep <- sep %||% "____"
  parts <- function(col) {
    if (is.null(col)) character(0) else
      strsplit(col, sep, fixed = TRUE)[[1L]]
  }
  # a column as a message says it: its levels, the outer first
  levels_of <- function(x) gsub(sep, " / ", x, fixed = TRUE)
  # `n` may be one value, a vector named by column, or a NAMED LIST of
  # either -- and then each name is its own token.  That is how a
  # header says both numbers at once: the study total in a spanner
  # (`{total}`) and each column's own underneath it (`{n}`), with no
  # function to carry them.  `{n}` is the entry called `n`, or the
  # only entry when there is one.
  toks <- if (is.list(nvals) && !is.null(names(nvals)) &&
              any(nzchar(names(nvals)))) nvals else list(n = nvals)
  if (is.null(toks[["n"]]) && length(toks) == 1L) names(toks) <- "n"
  # A NAMED vector is keyed at any depth of the column keys: "Placebo"
  # is the arm, "Placebo____F" the arm x sex cell.  An UNNAMED single
  # number is every cell's.  The study total (attr "total") answers
  # only for the whole table: a one-column table, or a cell over all
  # of it -- never each column, which is how 254 got into every arm.
  whole <- function(v) {
    t <- attr(v, "total", exact = TRUE)
    if (is.null(t)) NA else t
  }
  lookup <- function(v, key, all_cols = FALSE) {
    if (is.null(v)) return(NA)
    nm <- names(v)
    if (length(v) == 1L && (is.null(nm) || !any(nzchar(nm)))) {
      return(v[[1L]])
    }
    if (!is.null(key) && key %in% nm) return(v[[key]])
    if (all_cols || length(cols) == 1L) return(whole(v))
    NA
  }
  # Every token that came out NA, so ONE warning can say which and why
  # -- a header that quietly printed "" was how a missing N went unseen.
  missed <- character(0)
  miss <- function(tok, where) {
    missed[[length(missed) + 1L]] <<- sprintf("{%s} over %s", tok, where)
  }
  # `{n:sum}` is the total over the columns THIS CELL COVERS -- so a
  # spanner over an arm's two columns shows that arm's N, and one over
  # all of them shows the study total, without the header being told
  # either.  A cell covering one column sums to that column; a cell
  # outside the data (the stub) sums over every column.  Only the
  # columns themselves are added: a vector keyed at several depths
  # would otherwise count each subject twice.
  summed <- function(v, over) {
    if (is.null(v)) return(NA)
    nm <- names(v) %||% character(0)
    if (!length(nm)) return(if (length(v) == 1L) v[[1L]] else NA)
    # a Total column (plan_total()) is the sum of the others, not a part:
    # found by its key path, at any number of keys; a cell over the Total
    # alone keeps its N
    parts_of <- cols[!.plan_total_of(cols, total_col, sep)]
    over_all <- over
    over <- over[!.plan_total_of(over, total_col, sep)]
    if (!length(over) && length(over_all)) over <- over_all
    if (!length(over)) {
      keep <- intersect(parts_of, nm)
      # a vector keyed by something else entirely: every entry
      if (!length(keep)) keep <- nm[!.plan_total_of(nm, total_col, sep)]
      else if (length(keep) < length(parts_of)) return(NA)
    } else {
      keep <- intersect(over, nm)
      # a column with no number makes the sum a wrong number, not a
      # smaller one
      if (!length(keep) ||
          length(keep) < length(intersect(over, parts_of))) return(NA)
    }
    sum(suppressWarnings(as.numeric(unlist(v[.plan_n_once(v, keep)]))), na.rm = TRUE)
  }
  one <- function(tpl, col, over = character(0), n_depth = NULL, n_cut = FALSE) {
    if (!is.character(tpl) || !length(tpl) ||
        !grepl("{", tpl, fixed = TRUE)) {
      return(tpl)
    }
    # A SPANNER has no single column, but it does have the levels its
    # columns agree on: over "Placebo____Negative" and
    # "Placebo____Positive", `{col1}` is "Placebo" and `{col2}` is empty.
    # That is the arm name a spanning cell wants, and it comes from the
    # columns rather than from the author.
    pp <- if (!is.null(col)) parts(col) else if (length(over)) {
      lv <- lapply(over, parts)
      k <- max(vapply(lv, length, 1L))
      vapply(seq_len(k), function(i) {
        v <- unique(vapply(lv, function(z)
          if (i <= length(z)) z[i] else NA_character_, ""))
        if (length(v) == 1L && !is.na(v)) v else ""
      }, "")
    } else character(0)
    # how many leading levels the cell stands for: all of them over one
    # column, the agreed ones over a spanner, none over everything
    depth <- if (!is.null(col)) length(pp) else {
      a <- which(!nzchar(pp))
      if (length(a)) a[1L] - 1L else length(pp)
    }
    all_cols <- is.null(col) && (!length(over) || setequal(over, cols))
    where <- if (!is.null(col)) sQuote(col) else if (depth > 0L)
      sQuote(paste(pp[seq_len(depth)], collapse = sep)) else if (all_cols)
      "all columns" else paste(sQuote(over), collapse = " + ")
    out <- tpl
    for (i in seq_along(pp)) {
      out <- gsub(paste0("{col", i, "}"), pp[i], out, fixed = TRUE)
    }
    leaf <- if (!is.null(col) && length(pp)) pp[length(pp)]
            else if (is.null(col) && length(pp)) pp[length(pp)]
            else (col %||% "")
    out <- gsub("{col}", leaf, out, fixed = TRUE)
    say <- function(v, tok) {
      if (is.null(v) || all(is.na(v))) {
        miss(tok, where)
        return("NA")
      }
      format(v, trim = TRUE)
    }
    for (nm in names(toks)) {
      v <- toks[[nm]]
      if (grepl(paste0("{", nm, ":sum}"), out, fixed = TRUE)) {
        out <- gsub(paste0("{", nm, ":sum}"),
                    say(summed(v, over), paste0(nm, ":sum")), out,
                    fixed = TRUE)
      }
      # `{n:<key>}` names ONE of the values, for a cell that has to say
      # a number belonging to a column it does not sit over.
      for (k in names(v) %||% character(0)) {
        tk <- paste0("{", nm, ":", k, "}")
        if (grepl(tk, out, fixed = TRUE)) {
          out <- gsub(tk, say(v[[k]], paste0(nm, ":", k)), out, fixed = TRUE)
        }
      }
      # `{n1}`, `{n2}`, ... the number at that depth of the keys: the
      # arm over an arm x sex column, whatever cell it is written in
      for (i in seq_along(pp)) {
        tk <- paste0("{", nm, i, "}")
        # a token of the user's own by that name is theirs
        if (paste0(nm, i) %in% names(toks) ||
            !grepl(tk, out, fixed = TRUE)) next
        val <- if (i <= depth) lookup(v, paste(pp[seq_len(i)],
                                               collapse = sep)) else NA
        out <- gsub(tk, say(val, paste0(nm, i)), out, fixed = TRUE)
      }
      # `{n}`: the number of what the cell stands for -- its column, or
      # the level a spanner's columns agree on, or the whole table
      tk <- paste0("{", nm, "}")
      if (grepl(tk, out, fixed = TRUE)) {
        key <- if (depth > 0L) paste(pp[seq_len(depth)], collapse = sep)
        # plan_total()'s "Placebo____Total" totals the column group it sits
        # in: with no number of its own, it is that group's ("Placebo")
        if (!is.null(col) && depth > 1L && !is.null(total_col) &&
            pp[depth] %in% total_col && !(key %in% names(v))) {
          key <- paste(pp[seq_len(depth - 1L)], collapse = sep)
        }
        # a cell that spans a key (its columns may be one, or left one by a
        # later cell on its line) says the number at the key it spans, the
        # arm's over arm x sex, never a group's further out (over arm x sex,
        # "Female" is not the arm's, #1252).  With none there: an arm that
        # really has one column says that column's number (#1252, #1259); a
        # spanner a later cell cut down to one column does not -- that is
        # one column's number under the arm's name -- and stops when the
        # numbers are of the columns only.
        if (!is.null(n_depth) && !is.null(key)) {
          akey <- paste(pp[seq_len(min(n_depth, depth))], collapse = sep)
          if (akey %in% names(v)) {
            key <- akey
          } else if (isTRUE(n_cut)) {
            key <- akey
            if (any(startsWith(names(v) %||% character(0), paste0(akey, sep)))) {
              .ard_stop(sprintf(paste0(
                "`col_header`: the cell %s says `%s` over %s, which has no number of its own; the numbers are of its columns, and a later cell on the line cut this one down to one of them.",
                "\n  Give the number of %s in `values`, or write `{%s:sum}` for the number of the columns it covers."),
                sQuote(gsub("\n", " ", tpl, fixed = TRUE)), tk, sQuote(levels_of(akey)), levels_of(akey), nm))
            }
          } else if (!(key %in% names(v))) {
            key <- akey
          }
        }
        val <- lookup(v, key, all_cols)
        # no column has a number at this cell's level, but the group it is in
        # has one: stop and name that level's token, never print it as the
        # column's own (#1252, #1259)
        if (all(is.na(val)) && !is.null(key)) {
          kd <- length(parts(key))
          up <- vapply(seq_len(kd - 1L), function(i)
            paste(pp[seq_len(i)], collapse = sep), "")
          i <- which(up %in% names(v)[!is.na(v)])
          if (length(i) && !any(lengths(strsplit(names(v), sep, fixed = TRUE)) == kd)) {
            i <- max(i)
            .ard_stop(sprintf(paste0(
              "`col_header`: the cell %s says `%s` over the column%s %s of %s, which has no number of its own.",
              "\n  Write `{%s%d}` for the number of %s."),
              sQuote(gsub("\n", " ", tpl, fixed = TRUE)), tk, if (length(over) > 1L) "s" else "",
              pp[kd], levels_of(up[kd - 1L]), nm, i, levels_of(up[i])))
          }
        }
        # a cell over several columns of no one group has no number of its
        # own; when their sum can be said, stop and name that token (#1256)
        if (all(is.na(val)) && depth == 0L && length(over) > 1L &&
            !is.na(summed(v, over))) {
          .ard_stop(sprintf(paste0(
            "`col_header`: `%s` is one column's number; the cell %s covers %s.",
            "\n  Write `{%s:sum}` for the number of all of them."),
            tk, sQuote(gsub("\n", " ", tpl, fixed = TRUE)),
            paste(levels_of(over), collapse = ", "), nm))
        }
        out <- gsub(tk, say(val, nm), out, fixed = TRUE)
      }
    }
    out
  }
  # which spread column a cell sits over, when it sits over just one
  cell_col <- function(pos) {
    if (!is.numeric(pos) || length(pos) != 1L) return(NULL)
    i <- as.integer(pos) - n_lead
    if (i >= 1L && i <= length(cols)) cols[i] else NULL
  }
  # every spread column a cell covers, for `{n:sum}`
  cell_cols <- function(pos) {
    if (is.character(pos)) return(intersect(pos, cols))
    if (!is.numeric(pos) || !length(pos)) return(character(0))
    p <- as.integer(pos)
    rng <- if (length(p) >= 2L) seq(p[1L], p[2L]) else p[1L]
    i <- rng - n_lead
    cols[i[i >= 1L & i <= length(cols)]]
  }
  total <- n_lead + length(cols)
  fix <- function(r) {
    if (is.character(r)) {
      if (is.null(names(r)) && length(r) >= 1L && length(r) < total) {
        lead <- r[-length(r)]
        r <- c(lead, rep("", n_lead - length(lead)),
               rep(r[length(r)], length(cols)))
      }
      # (a cell over one spread column sums to that column, as a styled
      # cell does; the stub's cell, over none, to every column)
      for (i in seq_along(r)) {
        cl <- if (i > n_lead) cols[i - n_lead] else NULL
        r[i] <- one(r[i], cl, over = cl %||% character(0))
      }
      return(r)
    }
    if (is.list(r)) {
      return(lapply(r, function(cc) {
        if (inherits(cc, "rtf_col_cell")) {
          cc$label <- one(cc$label, cell_col(cc$pos),
                          cell_cols(cc$pos), attr(cc, "n_depth", exact = TRUE),
                          isTRUE(attr(cc, "n_cut", exact = TRUE)))
        }
        cc
      }))
    }
    r
  }
  out <- lapply(h, fix)
  if (inherits(h, "rtf_col_header")) class(out) <- class(h)
  if (length(missed)) .plan_n_warn(unique(missed), toks)
  out
}

# A header row written short (lead cells, then one repeated over the spread
# columns) ends at the last spread column; the columns after it --
# plan_compare()'s -- get a cell each: its name on the first row, nothing
# below.  A row of the table's full length, or one of cells, is left alone.
.plan_header_trail <- function(h, width, trail) {
  if (!length(trail) || !is.list(h)) return(h)
  cls <- class(h)
  first <- TRUE
  out <- lapply(h, function(r) {
    if (is.character(r) && is.null(names(r)) && length(r) == width) {
      r <- c(r, if (first) trail else rep("", length(trail)))
    }
    first <<- FALSE
    r
  })
  class(out) <- cls
  out
}

# One warning for every header number that could not be had, with the
# reason the ARD gave and the way to supply it.  The header still gets
# built -- with NA where the number would be -- so the table can be
# looked at; a guessed number would look exactly like a right one.
.plan_n_warn <- function(missed, toks) {
  why <- unique(unlist(lapply(toks, function(v) {
    w <- attr(v, "why", exact = TRUE)
    if (length(w)) paste0(ifelse(names(w) == ".all", "", paste0(names(w), ": ")),
                          w)
  })))
  # Two different counts for one column at the same level: the ARD is
  # wrong (no template or SPEC makes one), so the header stops and names
  # both, for the author to drop one
  clash <- why[grepl(.plan_n_clash_text, why, fixed = TRUE)]
  if (length(clash)) {
    .ard_stop(paste(c(
      "Column header: the ARD states two different counts for a column's N.",
      paste0("  ", clash),
      "  Keep one of them (drop the other analysis's rows)."), collapse = "
"))
  }
  show <- utils::head(missed, 6L)
  more <- length(missed) - length(show)
  msg <- c(
    "Column header: a number could not be read from the ARD and is printed as NA.",
    paste0("  ", show),
    if (more > 0L) sprintf("  ... and %d more", more),
    if (length(why)) c("  Why:", paste0("    ", utils::head(why, 6L))),
    paste0("  An ARD states a column's population only as a sentinel's N ",
           "(ard_stack_hierarchical),"),
    paste0("  the column variable's own tabulation (ard_stack(.by = )), ",
           "or a denominator several"),
    "  variables agree on.  Otherwise give the numbers yourself:",
    paste0("    plan_col_header(values = c(\"Placebo\" = 86, ...))  -- names at any ",
           "level (\"Placebo\", \"Placebo____F\"),"),
    "    or values = function(data) ... , or values = pull_ard(ard, cols, variable = \"AGE\").")
  warning(paste(msg, collapse = "\n"), call. = FALSE)
}

# The cells map, looked up WITHOUT parsing: `.ard_lookup_cells()` returns the
# parsed entry, and a plan has to rewrite the template text before the engine
# ever sees it.
.plan_lookup_raw <- function(cells, variable, context, kind,
                             group = NA_character_, whole = FALSE) {
  if (!is.list(cells) || !any(nzchar(names(cells) %||% ""))) return(NULL)
  # the cells map wants the FIRST match, not every candidate: a template
  # is one recipe, and specificity picks it outright
  hit <- .plan_pick(cells, variable, context, kind, group, whole)
  if (length(hit)) hit[[1L]] else NULL
}

# Last-wins across layers has already happened; what is left is specificity,
# the same order `.ard_lookup_cells()` uses, so a key set for a variable beats
# one set for its kind.
# Every declaration that could apply, MOST SPECIFIC FIRST.  It used to
# return only the first, which was enough when a declaration was one
# number; now that it can name statistics, a narrower one may answer
# for `mean` and a wider one for `sd`.
# With plan_stat_groups() (`group`), a split record's group comes after
# its variable and a whole one's (`whole`, `.others`) after its kind, as in
# `.ard_lookup_cells()` (FR-PL239); the digits follow the same order.
.plan_pick <- function(map, variable, context, kind, group = NA_character_,
                       whole = FALSE) {
  if (!length(map)) return(list())
  grp <- !is.null(group) && !is.na(group)
  keys <- c(variable, if (grp && !whole) group)
  if (!is.null(context) && !is.na(context)) {
    keys <- c(keys, .ard_context_aliases(context))
  }
  if (!is.null(kind) && !is.na(kind)) {
    keys <- c(keys, .ard_context_aliases(kind))
  }
  if (grp && whole) keys <- c(keys, group)
  out <- list()
  for (k in c(unique(keys), "default")) {
    if (!is.na(k) && k %in% names(map)) out[[length(out) + 1L]] <- map[[k]]
  }
  out
}


# ============================================================================
#  plan_template()
# ============================================================================

# One `verb(` line, its arguments indented under it, and the pipe on the
# close.  Written here rather than pasted six times below.
.plan_call <- function(verb, args, op, last = FALSE) {
  if (!length(args)) {
    return(paste0("  rtfreporter::", verb, "()", if (last) "" else
                  paste0(" ", op)))
  }
  args[-length(args)] <- paste0(args[-length(args)], ",")
  c(paste0("  rtfreporter::", verb, "("),
    paste0("    ", args),
    paste0("  )", if (last) "" else paste0(" ", op)))
}

#' What a plan declares, and what it resolved to
#'
#' Reads a plan from the outside: its roles, the layers each verb declared
#' (merged per kind, a later layer winning, as the resolver merges them),
#' and --- because reading a plan means running it --- what its pages came
#' out as: the column names, the value columns, the widths, the column
#' header as cell rows, the pages themselves.  It is the one way another
#' package reads a plan: `tflspec::tfl_as_table_spec()` writes a workbook from
#' nothing but this and [plan_apply()].
#'
#' @param .plan An [table_plan()].
#' @return A list: `data` (the plan's data); `roles`; `label` (the label
#'   column's name, or none); `group_col`; `declared` (the kinds of layer,
#'   in the order declared); `layers` (by kind, the merged fields; for
#'   `after` and `restyle` one entry per call); `cells` (the cell
#'   templates, each parsed into its label rows and template chains ---
#'   `NULL` when the statistics are rows); `compare` (plan_compare()'s
#'   columns, each `column`, `context` and its parsed `entry`, with `by`
#'   and `position`; `NULL` without one); `columns` (`names`, `spread`,
#'   `page_names`, `widths`); `header` (`source`: `"cells"` for a header
#'   given as cell rows, `"resolved"` for one the plan built; `cells`: the
#'   header as cell rows, a data frame; `n_text`: the `{n}` scope as text,
#'   or `NULL`; `literal_n`: whether `n` was a number written in); and
#'   `pages`.
#'
#' @examples
#' if (requireNamespace("cards", quietly = TRUE)) {
#'   ard <- cards::ard_stack(
#'     cards::ADSL, .by = ARM,
#'     cards::ard_summary(variables = AGE),
#'     cards::ard_tabulate(variables = SEX))
#'   p <- table_plan(normalize_ard(ard), cols = "ARM",
#'                   rows = c(group = "variable")) |>
#'     plan_cells(continuous  = c("Mean (SD)" = "{mean} ({sd})"),
#'                categorical = "{n} ({p:%})", notes = FALSE) |>
#'     plan_digits(1)
#'   lay <- plan_layers(p)
#'   lay$declared                  # the kinds of layer, in the order declared
#'   lay$columns$names             # the columns the pages print
#' }
#'
#' @seealso [plan_apply()], `tflspec::tfl_as_table_spec()`
#' @export
plan_layers <- function(.plan) {
  if (!inherits(.plan, "table_plan")) .ard_stop("Expected a table_plan.")
  a <- plan_apply(.plan, "args")
  pages <- plan_apply(.plan, "pages")
  first <- if (inherits(pages, "rtftable")) pages else pages[[1L]]
  seen <- .plan$cache[["pre_cols"]]
  page_names <- names(first$data)
  pnames <- seen$names %||% page_names
  spread <- seen$spread %||% intersect(.plan_spread_cols(.plan, first$data),
                                       pnames)
  kinds <- vapply(.plan$layers, `[[`, "", "kind")
  layers <- list()
  for (k in unique(kinds)) {
    layers[[k]] <- if (k %in% c("after", "restyle", "part")) .plan_of(.plan, k)
                   else if (k %in% c("levels", "labels", "nest"))
                     .plan_merge(.plan_of(.plan, k), deep = k)
                   else .plan_resolve(.plan, k)
  }
  s <- a$widen
  cells <- NULL
  cm <- s$cells
  if (!is.null(cm) && !identical(s$stats, "rows")) {
    is_map <- is.list(cm) && !inherits(cm, "cell_rows") &&
      any(nzchar(names(cm) %||% ""))
    if (!is_map) cm <- list(default = cm)
    cells <- lapply(names(cm), function(k) list(
      variable = if (identical(k, "default")) NA_character_ else
        sub("\r.*$", "", k),
      context = if (grepl("\r", k, fixed = TRUE)) sub("^.*\r", "", k) else
        NA_character_,
      entry = .ard_cell_entry(cm[[k]])))
  }
  # plan_compare(): its columns, parsed as the cells are
  compare <- NULL
  cs <- s$compare
  if (!is.null(cs)) {
    rows <- list()
    for (nm in names(cs$cols)) {
      m <- cs$cols[[nm]]
      is_map <- is.list(m) && !inherits(m, "cell_rows") &&
        any(nzchar(names(m) %||% ""))
      if (!is_map) m <- list(default = m)
      for (k in names(m)) {
        rows[[length(rows) + 1L]] <- list(
          column = nm, context = if (identical(k, "default")) NA_character_ else k,
          entry = .ard_cell_entry(m[[k]]))
      }
    }
    compare <- list(cols = rows, by = cs$by, position = cs$position)
  }
  hd <- layers$header
  hn <- .plan_header_n(hd)
  header <- list(source = NULL, cells = NULL, n_text = .plan_scope_text(hn),
                 literal_n = !is.null(hn) && !isTRUE(hn) &&
                   is.null(.plan_scope_text(hn)))
  if (inherits(hd$header, "plan_header_cells")) {
    header$source <- "cells"
    header$cells <- do.call(rbind, lapply(hd$header$cells, function(cc)
      data.frame(line = as.character(cc$line), cols = cc$cols,
                 span = cc$span %||% NA,
                 text = if (is.null(cc$text)) NA else cc$text,
                 align = cc$align %||% NA,
                 bold = if (is.null(cc$bold)) NA else as.character(cc$bold),
                 border_top = cc$border_top %||% NA,
                 border_bottom = cc$border_bottom %||% NA,
                 stringsAsFactors = FALSE)))
  } else if (!is.null(.plan$cache[["header_raw"]])) {
    header$source <- "resolved"
    header$cells <- .plan_header_rows(.plan$cache[["header_raw"]], pnames,
                                      spread, .plan)
  }
  list(data = .plan$data, roles = .plan$roles, label = .plan_label_name(.plan),
       group_col = .plan_group_col(.plan), declared = kinds, layers = layers,
       cells = cells, compare = compare,
       columns = list(names = pnames, spread = spread, page_names = page_names,
                      widths = seen$widths %||% first$col_rel_width),
       header = header, pages = pages)
}

#' Write the plan for you
#'
#' The counterpart of `plan_template(form = "widen")` for the deferred form: reads an ARD
#' and writes a runnable [table_plan()] pipeline, filled in with the keys,
#' hierarchy, contexts and statistics it actually found.
#'
#' It writes **both halves** --- the ARD to the table, and the table to the
#' RTF pages --- because a plan that stops at the table is a plan that made
#' you look up the `stub` and the header somewhere else.  The display half
#' is a starting point and is meant to be edited: only `plan_stub()` is
#' derivable from the ARD, and the rest are display decisions nothing can
#' guess.
#'
#' @param x A cards / cardx ARD (or anything [normalize_ard()] takes).
#' @param cols The column keys, as [table_plan()]'s `cols`; `NULL` takes the
#'   first key the ARD has.
#' @param hierarchy The hierarchy columns, as [normalize_ard()]'s.
#' @param form `"plan"` (default) writes the deferred form, a [table_plan()]
#'   pipeline; `"widen"` writes the immediate form, [normalize_ard()] into
#'   [widen_ard()] with the seam left open for a `dplyr::mutate()`.
#' @param file When given, the code is also written there.
#' @param pipe `"|>"` or `"%>%"`; `NULL` follows
#'   `getOption("rtfreporter.ard_pipe")`, then RStudio's own preference,
#'   then `%>%`.
#' @return The generated code, a character vector of class
#'   `"rtfreporter_plan_code"`, one element per line.  Its print method
#'   shows the code, so typing the call prints it and assigning the result
#'   prints nothing.
#'
#' @examples
#' if (requireNamespace("cards", quietly = TRUE)) {
#'   ard <- cards::ard_stack(
#'     cards::ADSL, .by = ARM,
#'     cards::ard_summary(variables = AGE),
#'     cards::ard_tabulate(variables = SEX))
#'   plan_template(ard, cols = "ARM")          # prints the code
#'   code <- plan_template(ard, cols = "ARM")  # prints nothing
#' }
#' @seealso [table_plan()], [plan_apply()]
#' @export
plan_template <- function(x, cols = NULL, hierarchy = character(),
                          form = c("plan", "widen"), file = NULL,
                          pipe = NULL) {
  ard <- x
  form <- match.arg(form)
  if (identical(form, "widen")) {
    return(.ard_template(ard, cols = cols, hierarchy = hierarchy, file = file,
                         pipe = pipe))
  }
  op <- .ard_pipe_op(pipe)
  f  <- .ard_template_facts(ard, cols, hierarchy)
  q <- f$q; vecq <- f$vecq; tok <- f$tok

  L <- c(
    .ard_bar("", "="),
    "#  generated by rtfreporter::plan_template()",
    "#",
    paste0("#  keys       : ", paste(f$keys, collapse = ", ")),
    paste0("#  variables  : ",
           if (length(f$vars)) paste(utils::head(f$vars, 12), collapse = ", ")
           else "(none -- the rows come from `hierarchy`)"),
    paste0("#  kinds      : ", paste(f$kinds, collapse = ", ")),
    "#",
    "#  normalize_ard() runs; the plan does not, until it is asked.",
    "#  print(p) says how far it will go, and what its columns are called.",
    "#  A later layer wins, so tune one variable by ADDING a line.",
    if (f$guessed)
      "#  NOTE: `cols` was not given; the first key is used.  Check it."
    else NULL,
    if (length(f$rest))
      paste0("#  NOTE: keys outside `cols` became row keys: ",
             paste(f$rest, collapse = ", "))
    else NULL,
    if (f$overall)
      "#  NOTE: an overall sentinel is present; edit the `overall` label."
    else NULL,
    .ard_bar("", "="),
    "",
    if (identical(op, "%>%"))
      c("library(magrittr)   # for %>% ; dplyr re-exports it too", "")
    else NULL)

  # -- 1. the ARD half ---------------------------------------------------
  norm <- c(
    if (length(hierarchy)) paste0("hierarchy = ", vecq(hierarchy))
    else NULL,
    if (f$overall) "overall   = \"Any event\"" else NULL)

  spread <- c(
    paste0("cols = ", vecq(f$cols)),
    if (length(f$row_parts))
      paste0("rows = c(", paste(f$row_parts, collapse = ", "), ")")
    else NULL,
    if (length(hierarchy) > 1L)
      paste0("label = c(label = ", q(utils::tail(hierarchy, 1L)), ")")
    else NULL)

  # Flattening is RUN, not declared: the roles below name columns of
  # its result, so they can be looked at before they are named.
  L <- c(L,
         .ard_bar("1. the ARD half"),
         paste0("p <- ard ", op),
         if (length(norm)) .plan_call("normalize_ard", norm, op)
         else paste0("  rtfreporter::normalize_ard() ", op))
  L <- c(L, .plan_call("table_plan", spread, op))
  # already indented and comma-ed: a `c(` entry spans several lines,
  # so it cannot go through .plan_call(), which commas every argument.
  L <- c(L, "  rtfreporter::plan_cells(", .plan_cell_lines(f),
         paste0("  ) ", op))

  # -- 2. the display half -----------------------------------------------
  L <- c(L, "", .ard_bar("2. the display half -- edit this"))
  n_ok <- !is.null(tryCatch(pull_ard(ard, cols = f$cols),
                            error = function(e) NULL))
  # `plan_stub()` rather than plan_rtf(stub_vars = ): the plan then sees the
  # rows that will be printed, which plan_cell_style() needs.
  # `vars` is left out on purpose: plan_stub() works it out from
  # table_plan(rows = , label = ) less any plan_row_group(col = ).
  L <- c(L, .plan_call("plan_stub",
                       "name = \"row_label\"", op))
  # One concern per line.  Delete the ones this report does not want;
  # none of them has to be read in order to change another.
  L <- c(L,
         paste0("  rtfreporter::plan_row_group(mode = \"indent\") ", op),
         paste0("  rtfreporter::plan_blanks(\"between_groups\") ", op),
         paste0("  rtfreporter::plan_paginate_rows(max_rows = 22, ",
                "split = \"group_safe\") ", op),
         paste0("  rtfreporter::plan_style(border = \"tfl\") ", op))
  if (n_ok && length(f$cols) == 1L) {
    L <- c(L, .plan_call(
      "plan_col_header",
      c("values = list(n = TRUE)",
        paste0("header = function(n) c(\"Characteristic\", ",
               "paste0(names(n), \"\\nN = \", ",
               "as.integer(n)))")), op, last = TRUE))
  } else {
    # fixed: the base pipe is " |>", and "|" is alternation in a regex
    L[length(L)] <- sub(paste0(" ", op), "", L[length(L)], fixed = TRUE)
    L <- c(L, if (length(f$cols) == 1L) {
      # one column key but no denominators to show (#990)
      c("# The ARD has no denominator (N) rows, so no \"N = \" header is written:",
        "# the columns are headed by their values.  plan_col_header() sets",
        "# other labels.")
    } else {
      c("# Several column keys: as_rtftables(header_sep = ) rebuilds the",
        "# spanning header from the \"____\" in the names, so plan_col_header()",
        "# is only needed for text the data does not carry.")
    })
  }

  L <- c(L, "",
         "# rtf_tables() takes the plan directly -- plan_apply() is only for",
         "# looking inside:",
         "#",
         "#   doc <- rtf_document() |>",
         "#     rtf_section(page = 1, secinfo = <your header / footer>) |>",
         "#     rtf_tables(p)",
         "#",
         "#   print(p)        what it declares, and how far it goes",
         "#   plan_apply(p)   the object itself")

  code <- L[!vapply(L, is.null, logical(1))]
  if (!is.null(file)) writeLines(code, file)
  structure(code, class = "rtfreporter_plan_code")
}

#' @export
print.rtfreporter_plan_code <- function(x, ...) {
  cat(paste(unclass(x), collapse = "\n"), "\n")
  invisible(x)
}

# The `cells` entries, one per kind, with the digits the ARD already knows.
.plan_cell_lines <- function(f) {
  blocks <- list()
  for (kd in f$kinds) {
    d <- f$d[!is.na(f$d$.kind) & f$d$.kind == kd, , drop = FALSE]
    have <- .ard_first_seen(d$stat_name)
    if (identical(kd, "continuous")) {
      cand <- c(
        "n"              = f$tok("N"),
        "Mean (SD)"      = paste0(f$tok("mean"), " (", f$tok("sd"), ")"),
        "Median"         = f$tok("median"),
        "Q1, Q3"         = paste0(f$tok("p25"), ", ", f$tok("p75")),
        "Min, Max"       = paste0(f$tok("min"), ", ", f$tok("max")),
        "CV (%)"         = f$tok("cv"),
        "Geometric Mean" = f$tok("geom_mean"),
        "95% CI"         = paste0(f$tok("conf.low"), ", ",
                                  f$tok("conf.high")))
      keep <- vapply(cand, function(t)
        all(gsub("[{}]", "", gsub(":[^}]*", "", .ard_tokens(t))) %in% have),
        logical(1))
      cand <- cand[keep]
      if (!length(cand)) next
      rows <- .ard_aligned(names(cand), unname(cand), "      ")
      rows[-length(rows)] <- paste0(rows[-length(rows)], ",")
      blocks[[length(blocks) + 1L]] <-
        c(paste0("    ", kd, " = c("), rows, "    )")
    } else {
      tpl <- if (all(c("n", "p") %in% have))
        paste0(f$tok("n"), " ({p:.1f%})")
      else if ("n" %in% have) f$tok("n") else paste0("{", have[1], "}")
      blocks[[length(blocks) + 1L]] <-
        paste0("    ", kd, " = ", encodeString(tpl, quote = "\""))
    }
  }
  # a comma after every block but the last
  for (i in seq_along(blocks)) {
    if (i < length(blocks)) {
      b <- blocks[[i]]
      b[length(b)] <- paste0(b[length(b)], ",")
      blocks[[i]] <- b
    }
  }
  unlist(blocks, use.names = FALSE)
}

# A resolved header, row by row, as header cells (what plan_layers()
# hands out, and tfl_as_table_spec() writes to the `col_header` sheet).  Literal text
# that is a column's own key value becomes the token; a cell repeated on
# every value column becomes `span = each`; a spanner per value of a key
# becomes `span = <key>`.
.plan_header_rows <- function(h, pnames, spread, p) {
  keys <- unname(as.character(unlist(p$roles$cols)))
  sep <- .plan_sep(p)
  kv <- list()
  d <- p$data
  if (length(keys) && all(keys %in% names(d))) {
    combo <- unique(as.data.frame(lapply(d[keys], as.character),
                                  stringsAsFactors = FALSE))
    combo <- combo[stats::complete.cases(combo), , drop = FALSE]
    nm <- do.call(paste, c(unname(as.list(combo)), sep = sep))
    for (i in seq_along(nm)) kv[[nm[i]]] <- unlist(combo[i, ], use.names = FALSE)
  }
  kvals <- function(col) kv[[col]] %||% strsplit(col, sep, fixed = TRUE)[[1L]]
  n <- length(pnames); lead <- n - length(spread)
  side <- function(b, s) if (is.null(b) || is.null(b[[s]])) NA else b[[s]]$style
  # the token a literal stands for, over these value columns
  tokenize <- function(txt, cols) {
    if (!length(cols) || grepl("{", txt, fixed = TRUE)) return(txt)
    kvs <- lapply(cols, kvals)
    if (length(cols) == 1L && identical(txt, cols)) return("{col}")
    k <- max(vapply(kvs, length, 1L))
    for (i in seq_len(k)) {
      v <- unique(vapply(kvs, function(z) if (i <= length(z)) z[i] else NA, ""))
      if (length(v) == 1L && identical(v, txt)) {
        return(if (length(cols) == 1L && i == length(kvs[[1L]])) "{col}"
               else paste0("{col", i, "}"))
      }
    }
    txt
  }
  out <- list()
  spanner <- NULL
  for (li in seq_along(h)) {
    r <- h[[li]]
    units <- list()
    if (is.character(r)) {
      if (length(r) < n) {
        ld <- r[-length(r)]
        r <- c(ld, rep("", lead - length(ld)), rep(r[length(r)], length(spread)))
      }
      for (i in seq_len(n)) units[[i]] <- list(from = i, to = i, label = r[i])
    } else {
      for (cc in r) {
        pos <- cc$pos
        if (is.character(pos)) pos <- match(pos, pnames)
        units[[length(units) + 1L]] <- list(
          from = min(pos), to = max(pos), label = cc$label %||% "",
          align = cc$align, bold = if (isTRUE(cc$bold)) TRUE else NULL,
          top = side(cc$border, "top"), bottom = side(cc$border, "bottom"))
      }
    }
    for (u in seq_along(units)) {
      cols <- intersect(pnames[units[[u]]$from:units[[u]]$to], spread)
      units[[u]]$label <- tokenize(units[[u]]$label, cols)
      units[[u]]$cols <- pnames[units[[u]]$from:units[[u]]$to]
    }
    sig <- function(u) paste(u$label, u$align %||% "", u$bold %||% "",
                             u$top %||% "", u$bottom %||% "", sep = "\r")
    done <- rep(FALSE, length(units))
    row <- function(cols, span, u) data.frame(
      line = as.character(li), cols = cols, span = span,
      text = if (nzchar(u$label)) u$label else NA,
      align = u$align %||% NA, bold = if (is.null(u$bold)) NA else "TRUE",
      border_top = u$top %||% NA, border_bottom = u$bottom %||% NA,
      stringsAsFactors = FALSE)
    rows <- list()
    for (u in seq_along(units)) {
      if (done[u]) next
      same <- which(!done & vapply(units, sig, "") == sig(units[[u]]))
      on_values <- vapply(units[same], function(x)
        all(x$cols %in% spread), NA)
      grp <- same[on_values]
      if (u %in% grp && length(grp)) {
        covered <- unlist(lapply(units[grp], `[[`, "cols"))
        single <- all(vapply(units[grp], function(x) x$from == x$to, NA))
        if (setequal(covered, spread) && length(grp) == 1L && !single) {
          # one arm today is still an arm's spanner: a `{colK}` over a key
          # with a single value is `span = <key>`, so a study with three
          # arms gets three
          k <- suppressWarnings(as.integer(regmatches(units[[u]]$label,
                 regexec("[{]col([0-9]+)[}]", units[[u]]$label))[[1L]][2L]))
          sp_k <- if (!is.na(k) && k < length(keys) &&
                      length(unique(vapply(spread, function(cc)
                        kvals(cc)[k] %||% NA_character_, ""))) == 1L) keys[k]
                  else NA
          if (!is.na(sp_k)) spanner <- sp_k
          rows[[length(rows) + 1L]] <- row(".values", sp_k, units[[u]])
          done[grp] <- TRUE; next
        }
        if (single && setequal(covered, spread) && length(spread) > 1L) {
          rows[[length(rows) + 1L]] <- row(".values", "each", units[[u]])
          done[grp] <- TRUE; next
        }
        if (single && length(spread) == 1L && setequal(covered, spread)) {
          rows[[length(rows) + 1L]] <- row(".values", "each", units[[u]])
          done[grp] <- TRUE; next
        }
        if (setequal(covered, spread) && !single) {
          # one spanner per value of a key?
          for (ki in seq_along(keys)) {
            parts <- split(spread, vapply(spread, function(cc)
              kvals(cc)[ki] %||% NA_character_, ""))
            ranges <- lapply(units[grp], `[[`, "cols")
            if (length(parts) == length(ranges) &&
                all(vapply(ranges, function(rg) any(vapply(parts, function(pp)
                  setequal(pp, rg), NA)), NA))) {
              rows[[length(rows) + 1L]] <- row(".values", keys[ki], units[[u]])
              done[grp] <- TRUE
              break
            }
          }
          if (all(done[grp])) next
        }
        if (single) {
          # KEY = value: the columns sharing one key value
          hit <- NULL
          for (ki in seq_along(keys)) {
            vals <- unique(vapply(covered, function(cc) kvals(cc)[ki] %||% NA_character_, ""))
            if (length(vals) == 1L && !is.na(vals) &&
                setequal(covered, spread[vapply(spread, function(cc)
                  identical(kvals(cc)[ki], vals), NA)])) {
              hit <- paste(keys[ki], "=", vals); break
            }
          }
          if (!is.null(hit)) {
            rows[[length(rows) + 1L]] <- row(hit, "each", units[[u]])
            done[grp] <- TRUE; next
          }
        }
      }
      # otherwise the cell as it is, by name
      rows[[length(rows) + 1L]] <- row(paste(units[[u]]$cols, collapse = " | "),
                                       NA, units[[u]])
      done[u] <- TRUE
    }
    out <- c(out, rows)
  }
  res <- do.call(rbind, out)
  # a bordered blank under that spanner is the spanner's rule, per arm
  if (!is.null(res) && !is.null(spanner)) {
    rule <- res$cols == ".values" & is.na(res$span) & is.na(res$text) &
      (!is.na(res$border_top) | !is.na(res$border_bottom))
    res$span[rule] <- spanner
  }
  res
}


# A plan is a table source: rtf_tables(doc, plan) and
# as_rtftables(plan) both work through the generic.  The plan holds all of
# its table's settings, so an argument given here would be lost: it stops.
#' @export
as_rtftables.table_plan <- function(x, ...) {
  dots <- match.call(expand.dots = FALSE)$...
  if (length(dots)) {
    nm <- names(dots) %||% character(length(dots))
    shown <- ifelse(nzchar(nm), paste0("`", nm, "`"), "an unnamed argument")
    stop("as_rtftables(): a table_plan takes no other argument; got ",
         paste(shown, collapse = ", "), ".\n  A plan's table settings go in ",
         "plan_style() and the other plan_*() verbs (plan_paginate_rows() for ",
         "max_rows and split).", call. = FALSE)
  }
  plan_apply(x, "pages")
}
