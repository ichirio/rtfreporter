# Internal utility: inches to twips.
.in_to_twips <- function(x) {
  as.integer(round(x * 1440))
}

# NULL-coalescing operator.
`%||%` <- function(a, b) if (!is.null(a)) a else b

.load_rtf_commands <- local({
  cache <- NULL
  function() {
    if (!is.null(cache)) {
      return(cache)
    }

    # the package's own file only, never one in the working folder (under
    # pkgload::load_all(), system.file() finds the source tree's inst/)
    resource_path <- system.file("resources", "rtf_commands.R", package = "rtfreporter")
    if (!nzchar(resource_path)) {
      stop("RTF command resource file not found.", call. = FALSE)
    }

    env <- new.env(parent = baseenv())
    sys.source(resource_path, envir = env)
    if (!exists("rtf_commands", envir = env, inherits = FALSE)) {
      stop("`rtf_commands` not defined in resource file.", call. = FALSE)
    }
    cache <<- get("rtf_commands", envir = env, inherits = FALSE)
    cache
  }
})

.load_rtfreporter_defaults <- local({
  cache <- NULL
  function() {
    if (!is.null(cache)) {
      return(cache)
    }

    # the package's own file only, never one in the working folder
    resource_path <- system.file("resources", "rtfreporter_defaults.R", package = "rtfreporter")
    if (!nzchar(resource_path)) {
      # Built-in fallback: hard-coded approximation of the resource file.
      cache <<- list(
        default_row_height_twips_by_font_half_points = list("18" = 230L),
        default_row_height_twips_per_half_point      = 12.8,
        default_row_height_twips_min                 = 180L,
        default_cell_padding_left_twips              = 72L,
        default_cell_padding_right_twips             = 72L,
        default_cell_padding_top_twips               = 0L,
        default_cell_padding_bottom_twips            = 0L
      )
      return(cache)
    }

    env <- new.env(parent = baseenv())
    sys.source(resource_path, envir = env)
    if (!exists("rtfreporter_defaults", envir = env, inherits = FALSE)) {
      stop("`rtfreporter_defaults` not defined in resource file.", call. = FALSE)
    }
    cache <<- get("rtfreporter_defaults", envir = env, inherits = FALSE)
    cache
  }
})

# Resolve the default row (cell) height for a given font size.
#
# Looked up from `rtfreporter_defaults.R`:
#   1. If the font size (in half-points) appears in the lookup table, that
#      value is returned.
#   2. Otherwise a linear fallback `font_half_points * per_half_point` is
#      used.
#   3. The result is clamped to `default_row_height_twips_min`.
#
# Used by all table-shaped renderers (header / footer / table body /
# footnote) so a single resource-file entry controls the package-wide
# default visual density.
.default_row_height_twips <- function(font_half_points = 18L) {
  defaults <- .load_rtfreporter_defaults()
  fhp <- as.integer(font_half_points %||% 18L)

  tbl <- defaults$default_row_height_twips_by_font_half_points
  key <- as.character(fhp)
  h <- if (!is.null(tbl) && key %in% names(tbl)) {
    as.integer(tbl[[key]])
  } else {
    rate <- defaults$default_row_height_twips_per_half_point %||% 12.8
    as.integer(round(fhp * as.numeric(rate)))
  }

  lo <- as.integer(defaults$default_row_height_twips_min %||% 0L)
  if (h < lo) lo else h
}

# A `{name}` slot in a command template.  RTF's own groups always open with a
# control word (`{\header`, `{\fonttbl`) or are escaped in text (`\{`), so a
# brace wrapping a bare identifier is unambiguously one of ours.
.CMD_FMT_SLOT <- "\\{[A-Za-z_][A-Za-z0-9_]*\\}"

# Placeholder names a template declares, in order of appearance.
.cmd_fmt_slots <- function(template) {
  hits <- unlist(regmatches(template, gregexpr(.CMD_FMT_SLOT, template)),
                 use.names = FALSE)
  unique(sub("^\\{(.*)\\}$", "\\1", hits))
}

# Fill a command template.
#
# Every slot the template declares must be supplied.  Substitution used to be
# best-effort -- an unsupplied key was simply left in the output -- which let
# `{orientation_cmd}` and friends ship inside six committed example files
# (#306): the template gained slots that the renderer of the day did not fill,
# and the literal text landed in the RTF where a reader shows it on the page.
# A leftover slot is never valid RTF, so treat it as the bug it is.
.cmd_fmt <- function(template, values = list()) {
  missing <- setdiff(.cmd_fmt_slots(template), names(values))
  if (length(missing)) {
    stop(sprintf(
      "Command template has unsupplied placeholder%s: %s.\n  Template: %s",
      if (length(missing) > 1L) "s" else "",
      paste0("`{", missing, "}`", collapse = ", "),
      paste(template, collapse = " ")), call. = FALSE)
  }
  out <- template
  for (nm in names(values)) {
    out <- gsub(paste0("{", nm, "}"), as.character(values[[nm]]), out, fixed = TRUE)
  }
  out
}

# -- Text processing ------------------------------------------------------------

# Text as UTF-8, marked so: a string marked with its encoding is converted; an
# unmarked one that is already valid UTF-8 keeps its bytes (a value read from
# a UTF-8 file without `encoding = "UTF-8"` in a C or other non-UTF-8 locale,
# whose code points utf8ToInt() would otherwise give as NA); any other is
# native and converted.
.as_utf8 <- function(x) {
  x <- as.character(x)
  keep <- !is.na(x) & Encoding(x) == "unknown" & validUTF8(x)
  x[!keep] <- enc2utf8(x[!keep])
  Encoding(x[keep]) <- "UTF-8"
  x
}

# Character-level RTF escape + Unicode conversion.
# Handles: \, {, }, newline -> \line , non-ASCII -> \uN?
# Does NOT handle markup tokens (^{}, _{}); those are handled by .format_cell_text().
.rtf_escape_unicode_raw <- function(x) {
  if (!nzchar(x)) return(x)
  x <- .as_utf8(x)
  chars <- strsplit(x, "", fixed = TRUE)[[1]]
  out <- vapply(chars, function(ch) {
    cp <- utf8ToInt(ch)
    if      (ch == "\\") return("\\\\")
    if      (ch == "{")  return("\\{")
    if      (ch == "}")  return("\\}")
    if      (ch == "\n") return("\\line ")
    if (cp > 127L)       return(.rtf_unicode_escape(cp))
    ch
  }, character(1L))
  paste0(out, collapse = "")
}

# One code point -> its RTF `\uN?` escape.  RTF reads N as a signed 16-bit
# number, so a UTF-16 unit above 32767 is written as unit - 65536, and a code
# point above U+FFFF is written as its surrogate pair (two `\uN?`).
# U+8868 -> "\u-30616?";  U+00E9 -> "\u233?";  U+1F600 -> "\u-10179?\u-8704?".
.rtf_unicode_escape <- function(cp) {
  cp <- as.integer(cp)
  units <- if (cp > 65535L) {
    v <- cp - 65536L
    c(55296L + v %/% 1024L, 56320L + v %% 1024L)
  } else {
    cp
  }
  units <- ifelse(units > 32767L, units - 65536L, units)
  paste0(sprintf("\\u%d?", units), collapse = "")
}

# The reverse: replace every run of `\uN?` escapes in `x` by the characters.
# N may be signed or unsigned; a surrogate pair becomes one character, and a
# lone surrogate (or an unreadable N) becomes U+FFFD.
.rtf_unicode_decode <- function(x) {
  m <- gregexpr("(?:\\\\u-?[0-9]+\\?)+", x, perl = TRUE)
  runs <- regmatches(x, m)
  regmatches(x, m) <- lapply(runs, function(r) {
    vapply(r, .rtf_unicode_decode_run, character(1L), USE.NAMES = FALSE)
  })
  x
}

.rtf_unicode_decode_run <- function(run) {
  n <- suppressWarnings(
    as.integer(regmatches(run, gregexpr("-?[0-9]+", run))[[1L]]))
  n <- n %% 65536L
  n[is.na(n)] <- 65533L
  out <- integer(0)
  i <- 1L
  while (i <= length(n)) {
    u <- n[i]
    if (u >= 55296L && u <= 56319L && i < length(n) &&
        n[i + 1L] >= 56320L && n[i + 1L] <= 57343L) {
      out <- c(out, 65536L + (u - 55296L) * 1024L + (n[i + 1L] - 56320L))
      i <- i + 2L
      next
    }
    if (u >= 55296L && u <= 57343L) u <- 65533L
    out <- c(out, u)
    i <- i + 1L
  }
  intToUtf8(out)
}

# Process a segment of text that may contain ^{} / _{} markup recursively,
# escaping plain-text parts along the way.
.process_markup <- function(x) {
  if (!nzchar(x)) return(x)
  n <- nchar(x)

  # Find the first ^{ or _{ occurrence.
  m_super <- regexpr("\\^\\{", x, perl = TRUE)
  m_sub   <- regexpr("_\\{",   x, perl = TRUE)

  # Pick the earliest match.
  pos  <- Inf
  kind <- ""
  if (m_super[1] > 0L && m_super[1] < pos) { pos <- m_super[1]; kind <- "super" }
  if (m_sub[1]   > 0L && m_sub[1]   < pos) { pos <- m_sub[1];   kind <- "sub"   }

  if (kind == "") {
    # No markup found - escape the whole segment.
    return(.rtf_escape_unicode_raw(x))
  }

  prefix_len <- 2L  # both ^{ and _{ are 2 chars
  before  <- substr(x, 1L, pos - 1L)
  rest    <- substr(x, pos + prefix_len, n)

  # Find the matching closing brace.
  depth     <- 1L
  end_pos   <- 0L
  rest_chars <- strsplit(rest, "", fixed = TRUE)[[1]]
  for (i in seq_along(rest_chars)) {
    ch <- rest_chars[i]
    if (ch == "{") depth <- depth + 1L
    if (ch == "}") { depth <- depth - 1L; if (depth == 0L) { end_pos <- i; break } }
  }

  if (end_pos == 0L) {
    # Unmatched brace - treat the whole thing as plain text.
    return(.rtf_escape_unicode_raw(x))
  }

  inner <- substr(rest, 1L, end_pos - 1L)
  after <- substr(rest, end_pos + 1L, nchar(rest))
  cmd   <- if (kind == "super") "\\super " else "\\sub "

  paste0(
    .process_markup(before),
    "{", cmd, .process_markup(inner), "}",
    .process_markup(after)
  )
}

# Full cell-text processing pipeline, gated by the enabled `markup` tokens:
#   "script"     -> ^{} / _{} super/subscript (via .process_markup)
#   "relational" -> >= / <= converted to U+2265 / U+2264
# RTF escaping + Unicode + newline handling always happen.  Default "script"
# matches the package default (relational conversion is opt-in).
.format_cell_text <- function(x, markup = "script") {
  if (is.null(x) || is.na(x)) return("")
  x <- as.character(x)
  relational <- "relational" %in% markup
  script     <- "script"     %in% markup

  # Relational symbols: stash as placeholders before escaping so the literal
  # ">=" / "<=" are not themselves escaped, then swap in the RTF Unicode escape.
  if (relational) {
    x <- gsub(">=", "\x01GE\x01", x, fixed = TRUE)
    x <- gsub("<=", "\x01LE\x01", x, fixed = TRUE)
  }

  # Script markup parses ^{}/_{} (and escapes plain parts); otherwise escape the
  # text verbatim so ^{ / _{ stay literal.
  result <- if (script) .process_markup(x) else .rtf_escape_unicode_raw(x)

  if (relational) {
    result <- gsub("\x01GE\x01", "\\u8805?", result, fixed = TRUE)
    result <- gsub("\x01LE\x01", "\\u8804?", result, fixed = TRUE)
  }

  result
}

# RTF-safe escape for header/footer text (no markup processing, supports tokens).
.rtf_escape <- function(x) {
  if (length(x) == 0L || is.na(x)) return("")
  .rtf_escape_unicode_raw(as.character(x))
}

# Replace every literal occurrence of `token` in `x` with `replacement`.
# A generic string substitution helper -- it does NOT escape, and knows nothing
# about page tokens (that semantics lives in .render_tokens() below).  A rare
# sentinel is appended before splitting so strsplit() does not silently drop a
# trailing empty match (R drops a trailing "" when the delimiter ends the string).
.replace_token <- function(x, token, replacement) {
  # Append a rare sentinel so strsplit never drops a trailing empty string
  # (R's strsplit silently drops trailing "" when the match is at end-of-string).
  sentinel <- "\x01RTFTOK_END\x01"
  parts <- strsplit(paste0(x, sentinel), token, fixed = TRUE)[[1L]]
  # Remove the sentinel from the last element.
  parts[length(parts)] <- sub(sentinel, "", parts[length(parts)], fixed = TRUE)
  paste(parts, collapse = replacement)
}

# Replace page tokens, then RTF-escape.
#
# Token reference (after escaping, braces appear as \{ and \}):
#   \{AUTO_PAGE\}                    -> \chpgn  (RTF DYNAMIC per-page number;
#                                        the viewer renders the actual page
#                                        the user is looking at)
#   \{AUTO_TOTAL_PAGES\}             -> RTF NUMPAGES field (DYNAMIC total,
#                                        recomputed across the document)
#   \{PAGE\}                         -> STATIC integer at render time
#                                        (the section's first-page number)
#   \{TOTAL_PAGES\}                  -> STATIC integer at render time
#                                        (document total page count)
#   \{BOOK_PAGE\}                    -> a RESERVED SLOT, empty here, filled by
#                                        assemble_rtf(book_page =) with the
#                                        compiled document's page number
#
# The static tokens freeze at render time and stay verbatim through
# downstream tooling (notably assemble_rtf, which never rewrites
# numbers in the source files).  The AUTO_* tokens are recomputed
# every time the RTF viewer opens the file, so they pick up the
# correct numbers even after `assemble_rtf()` has concatenated
# multiple deliverables.
.render_tokens <- function(x, current_page = NULL, total_pages = NULL,
                           markup = character(0)) {
  if (is.null(x)) return("")
  # Escape first; after escaping, { becomes \{ and } becomes \}, so
  # the token {PAGE} appears as \{PAGE\} and can be substituted safely.
  # Markup, when the band asks for it, escapes as it goes; otherwise plain
  # escaping.  Either way braces come out as \{ \}, so the token
  # substitutions below still match.
  out <- if (length(markup)) .format_cell_text(x, markup) else .rtf_escape(x)
  .substitute_page_tokens(out, current_page, total_pages)
}

# The substitution half of `.render_tokens()`, on text that is ALREADY escaped.
#
# Split out so the bands that do their own escaping -- the title and footnote
# blocks, which run the text through `.format_cell_text()` themselves -- resolve
# the same four tokens with the same semantics, instead of printing them
# literally (#398).  Header / footer keep going through `.render_tokens()`.
# ---------------------------------------------------------------------------
#  {PROGRAM} / {PROGRAM_FULL} / {PROGRAM_NAME} / {PROGRAM_DIR} / {DATETIME}
# ---------------------------------------------------------------------------
#
#  What a footer says about the run: which program wrote the file and when.
#  They are filled while the file is WRITTEN -- so "Generated on" is the time
#  the file was generated, not the time a footer list was built -- from a
#  context generate_rtfreport() sets for the length of one call.  Every page
#  of a file therefore shows the same time.  The text reaching here is already
#  RTF-escaped, so a token reads `\{PROGRAM\}`.

.run_ctx <- new.env(parent = emptyenv())

# The program the run tokens name.  Said: generate_rtfreport(program = ),
# else rtf_document(program = ), else options(rtfreporter.program) -- quietly.
# Else found, when a {PROGRAM...} token first needs it (so a file without
# one is not searched, and says nothing): the file source() is running (the
# innermost), the script Rscript runs (--file=), the document knitr is
# knitting, the file open in RStudio's editor -- said in one message.
.check_program <- function(program, arg = "program") {
  if (!is.null(program) &&
      (!is.character(program) || length(program) != 1L || is.na(program) ||
       !nzchar(program))) {
    stop("`", arg, "` must be a single string: the path of the program ",
         "that writes the file.", call. = FALSE)
  }
  program
}

.resolve_program <- function(program = NULL) {
  if (is.null(program)) program <- getOption("rtfreporter.program")
  .check_program(program)
}

# the file the innermost source() call is running
.program_from_source <- function() {
  n <- sys.nframe()
  for (i in rev(seq_len(n))) {
    if (!identical(sys.function(i), base::source)) next
    f <- sys.frame(i)
    of <- get0("ofile", envir = f, inherits = FALSE)
    if (is.character(of) && length(of) == 1L && nzchar(of)) return(of)
    sf <- get0("srcfile", envir = f, inherits = FALSE)
    if (inherits(sf, "srcfile") && is.character(sf$filename) &&
        nzchar(sf$filename)) return(sf$filename)
  }
  NULL
}

.program_from_rscript <- function() {
  f <- sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))
  if (length(f) == 1L && nzchar(f)) f else NULL
}

# knit's input as a full path: knitr's working folder is the document's,
# not the session's
.program_from_knitr <- function() {
  if (!isTRUE(getOption("knitr.in.progress")) ||
      !requireNamespace("knitr", quietly = TRUE)) return(NULL)
  f <- tryCatch(knitr::current_input(dir = TRUE), error = function(e) NULL)
  if (is.character(f) && length(f) == 1L && nzchar(f)) f else NULL
}

# interactive() is a primitive, which a test cannot mock; this binding it can
.is_interactive <- function() interactive()

.program_from_rstudio <- function() {
  if (!.is_interactive() || !requireNamespace("rstudioapi", quietly = TRUE)) {
    return(NULL)
  }
  ok <- tryCatch(rstudioapi::isAvailable(), error = function(e) FALSE)
  if (!isTRUE(ok)) return(NULL)
  f <- tryCatch(rstudioapi::getSourceEditorContext()$path,
                error = function(e) NULL)
  # an Untitled editor has no path
  if (is.character(f) && length(f) == 1L && nzchar(f)) f else NULL
}

.find_program <- function() {
  ways <- list(
    "the file source() is running" = .program_from_source,
    "the script Rscript runs" = .program_from_rscript,
    "the document knitr is knitting" = .program_from_knitr,
    "the file open in RStudio's editor" = .program_from_rstudio)
  for (w in names(ways)) {
    f <- ways[[w]]()
    if (!is.null(f)) return(list(path = f, how = w))
  }
  NULL
}

# A program's file name as it is on disk: the real case of a file that is
# there (t_dm.R that is T_DM.r on Windows); with no extension, the program
# of that name in the folder (.R, .r, .Rmd, .qmd), else ".R" added; a name
# with an extension that is not there, as it is.
.complete_program <- function(path) {
  dir <- dirname(path)
  stem <- basename(path)
  lead <- substr(path, 1L, nchar(path) - nchar(stem))
  here <- tryCatch(list.files(dir, all.files = TRUE, no.. = TRUE),
                   error = function(e) character())
  pick <- function(name) {
    if (name %in% here) return(name)
    m <- here[tolower(here) == tolower(name)]
    if (length(m)) m[1L] else NULL
  }
  if (file.exists(path) && !dir.exists(path)) {
    real <- pick(stem)
    return(if (is.null(real)) path else paste0(lead, real))
  }
  if (nzchar(tools::file_ext(stem))) return(path)
  for (ext in c(".R", ".r", ".Rmd", ".qmd")) {
    real <- pick(paste0(stem, ext))
    if (!is.null(real)) return(paste0(lead, real))
  }
  paste0(path, ".R")
}

# The program for this file: said, else found (once per file, with a
# message); NULL when there is none.
.program_now <- function() {
  if (!isTRUE(.run_ctx$program_done)) {
    p <- .run_ctx$program
    if (is.null(p)) {
      found <- .find_program()
      if (!is.null(found)) {
        p <- found$path
        message("rtfreporter: {PROGRAM} is ", .complete_program(p), " (",
                found$how, "); rtf_document(program = ) says it for sure.")
      } else if (!is.null(.run_ctx$program_fallback)) {
        # the last resort: no file name was found
        p <- .run_ctx$program_fallback
        message("rtfreporter: {PROGRAM} is ", .complete_program(p),
                " (no file name was found: program_fallback); ",
                "rtf_document(program = ) says it for sure.")
      }
    }
    .run_ctx$program <- if (!is.null(p)) .complete_program(p)
    .run_ctx$program_done <- TRUE
  }
  .run_ctx$program
}

# {PROGRAM_FULL}: the program's path made absolute, with the system's own
# separator (`\` on Windows, `/` elsewhere).  normalizePath() alone is not
# enough for a path that does not exist (yet): elsewhere than on Windows it
# stays relative, and on Windows an 8.3 short folder name (RUNNER~1) is not
# expanded.  So the nearest folder that exists is normalised, and the rest
# of the path is joined to it.
.full_path <- function(path) {
  win <- .Platform$OS.type == "windows"
  sep <- if (win) "\\" else "/"
  p <- path
  if (!grepl("^([A-Za-z]:)?[/\\\\]", p)) p <- file.path(getwd(), p)
  rest <- character()
  d <- p
  while (!file.exists(d) && !identical(dirname(d), d)) {
    rest <- c(basename(d), rest)
    d <- dirname(d)
  }
  base <- normalizePath(d, winslash = "\\", mustWork = FALSE)
  # "." and ".." in the part that does not exist
  parts <- character()
  for (x in rest) {
    if (x == ".") next
    if (x == "..") {
      if (length(parts)) parts <- parts[-length(parts)] else base <- dirname(base)
      next
    }
    parts <- c(parts, x)
  }
  if (!length(parts)) return(base)
  paste(c(sub("[/\\\\]$", "", base), parts), collapse = sep)
}

.resolve_render_time <- function() {
  t <- getOption("rtfreporter.render_time")
  if (is.null(t)) return(Sys.time())
  if (!inherits(t, "POSIXt")) t <- as.POSIXct(t)
  t
}

# strftime in the C locale, so %b is "Sep" wherever the file is written.
.format_run_time <- function(time, fmt) {
  old <- Sys.getlocale("LC_TIME")
  on.exit(Sys.setlocale("LC_TIME", old), add = TRUE)
  suppressWarnings(Sys.setlocale("LC_TIME", "C"))
  format(time, fmt)
}

.substitute_run_tokens <- function(out, keep_marks = FALSE) {
  has <- function(tok) grepl(paste0("\\{", tok), out, fixed = TRUE)
  if (has("PROGRAM")) {
    prog <- .program_now()
    if (is.null(prog)) {
      stop("A header, footer, title or footnote uses {PROGRAM}, ",
           "{PROGRAM_FULL}, {PROGRAM_NAME} or {PROGRAM_DIR}, but no program ",
           "is known.\n",
           "  Say which with rtf_document(program = \"path/to/prog.R\"), or run ",
           "the program with source() or Rscript.", call. = FALSE)
    }
    # the longer tokens first: {PROGRAM_FULL} is never read as {PROGRAM}
    out <- .replace_token(out, "\\{PROGRAM_FULL\\}", .token_value(.full_path(prog)))
    out <- .replace_token(out, "\\{PROGRAM_NAME\\}", .token_value(basename(prog)))
    out <- .replace_token(out, "\\{PROGRAM_DIR\\}", .token_value(dirname(prog)))
    out <- .replace_token(out, "\\{PROGRAM\\}", .token_value(prog))
  }
  if (has("DATETIME")) {
    time <- .run_ctx$time %||% .resolve_render_time()
    dflt <- getOption("rtfreporter.datetime_format", "%d%b%Y  %H:%M")
    # `\{DATETIME\}` or `\{DATETIME:<format>\}`, the format up to the `\}`
    hits <- regmatches(out, gregexpr("\\\\\\{DATETIME(:.*?)?\\\\\\}", out,
                                     perl = TRUE))[[1L]]
    for (h in unique(hits)) {
      fmt <- substr(h, nchar("\\{DATETIME") + 1L, nchar(h) - 2L)
      fmt <- sub("^:", "", fmt)
      if (!nzchar(fmt)) fmt <- dflt
      out <- .replace_token(out, h, .rtf_escape(.format_run_time(time, fmt)))
    }
  }
  # tokens of one's own (rtf_document(tokens = ), the option), then the
  # page's values by column, {PARAM} (R/page_values.R): set only while a
  # page's text is written, so they never reach another page
  # A value is written as it is: its braces stay marked until the page
  # tokens are done (.token_value()), so a `{PAGE}` in a value is not filled.
  out <- .substitute_user_tokens(out)
  out <- .substitute_column_tokens(out)
  if (keep_marks) out else .drop_token_marks(out)
}

# `{{` / `}}` are literal braces in a band, as in a column header (#876).  The
# text is already RTF-escaped, so a doubled brace reads `\{\{` / `\}\}`; it is
# parked on a control character while the tokens are filled, then put back as
# one escaped brace.  A markup's own braces (`{\super ...}`) are not escaped,
# so they never match.
.BAND_BRACE_OPEN  <- "\u0006"
.BAND_BRACE_CLOSE <- "\u0007"

.substitute_page_tokens <- function(out, current_page = NULL, total_pages = NULL) {
  out <- gsub("\\{\\{", .BAND_BRACE_OPEN, out, fixed = TRUE)
  out <- gsub("\\}\\}", .BAND_BRACE_CLOSE, out, fixed = TRUE)
  out <- .substitute_run_tokens(out, keep_marks = TRUE)
  # `{SECTION_PAGES}` was removed in 0.7.31 (#410).  An unrecognised token is
  # passed through as literal text, so falling through silently would print
  # "{SECTION_PAGES}" into a rendered deliverable -- error instead, and say
  # what to use.
  if (grepl("\\{SECTION_PAGES\\}", out, fixed = TRUE)) {
    stop("`{SECTION_PAGES}` was removed: the RTF SECTIONPAGES field it wrote ",
         "equals `{AUTO_TOTAL_PAGES}` in a standalone file, and after ",
         "assemble_rtf() it keeps counting one table while the page number ",
         "counts the whole document (\"Page 4 of 2\").\n",
         "  per-table total  -> `{TOTAL_PAGES}` (static, survives assembly)\n",
         "  document total   -> `{AUTO_TOTAL_PAGES}`", call. = FALSE)
  }

  # The reserved slot for the compiled document's page number (#413).  It goes
  # in as an empty ignorable destination and stays that way unless
  # assemble_rtf(book_page =) fills it, so a deliverable rendered on its own
  # shows an empty -- but full height -- row where the book number will sit.
  out <- gsub("\\{BOOK_PAGE\\}", .load_rtf_commands()$fields$book_page_slot,
              out, fixed = TRUE)

  # Dynamic per-page page number: viewer-rendered.
  out <- gsub("\\{AUTO_PAGE\\}", "\\chpgn ", out, fixed = TRUE)

  # Dynamic total-pages: RTF NUMPAGES field with static fallback count.
  fallback <- if (!is.null(total_pages)) as.character(total_pages) else "?"
  cmds <- .load_rtf_commands()
  numpages_rtf <- .cmd_fmt(cmds$fields$auto_total_pages, list(total_pages = fallback))
  out <- gsub("\\{AUTO_TOTAL_PAGES\\}", numpages_rtf, out, fixed = TRUE)

  # Static per-section page number: integer baked in at render time.
  # `current_page` is the first-page number of the section being rendered.
  if (!is.null(current_page)) {
    out <- gsub("\\{PAGE\\}", as.character(current_page), out, fixed = TRUE)
  }

  # Static total-pages: integer resolved at render time.
  if (!is.null(total_pages)) {
    out <- gsub("\\{TOTAL_PAGES\\}", as.character(total_pages), out, fixed = TRUE)
  }

  out <- .drop_token_marks(out)
  out <- gsub(.BAND_BRACE_OPEN, "\\{", out, fixed = TRUE)
  gsub(.BAND_BRACE_CLOSE, "\\}", out, fixed = TRUE)
}

# Cell shading: `\clcbpat<N>` names a colour-table index as the cell's fill.
# It belongs in the cell DEFINITION (next to the borders and \cellx), not in
# the cell content -- a fill is a property of the cell, not of its text.
# Returns "" for no fill, so callers can paste0() it unconditionally.
# The fill colour for each of a row's `ncols` cells: the column's own
# `background`, overridden by a non-NA `cell_styles$background` entry.  Mirrors
# how `.data_cell_content()` resolves text colour, so the two behave alike.
.row_backgrounds <- function(col_spec, row_cell_styles, ncols) {
  cs <- row_cell_styles$background
  lapply(seq_len(ncols), function(j) {
    bg <- col_spec[[j]]$background %||% NULL
    if (!is.null(cs) && j <= length(cs) && !is.na(cs[j])) bg <- as.character(cs[j])
    bg
  })
}

.cell_shading_cmd <- function(hex, color_index_map = NULL) {
  if (is.null(hex) || length(hex) != 1L || is.na(hex) || !nzchar(hex)) return("")
  if (is.null(color_index_map)) return("")
  idx <- color_index_map[[hex]]
  if (is.null(idx)) return("")
  paste0("\\clcbpat", as.integer(idx))
}

# -- Border helpers -------------------------------------------------------------

# Build RTF border commands for all four sides of a single cell.
# border_spec: rtf_border object (new style), OR
#              plain list with keys top/bottom/left/right (type string or "none"/NULL)
#              and optional width (integer twips, default 15) (old style).
# color_index_map: named list mapping "#RRGGBB" -> integer color-table index.
# Returns "" when border_spec is NULL (no borders).
.build_border_commands <- function(border_spec, color_index_map = NULL) {
  if (is.null(border_spec)) return("")
  cmds     <- .load_rtf_commands()
  prefixes <- cmds$border$side_prefix
  styles   <- cmds$border$style

  if (inherits(border_spec, "rtf_border")) {
    # New-style: rtf_border with rtf_border_line elements.
    .side <- function(side) {
      b <- border_spec[[side]]
      if (is.null(b)) return("")
      # An explicit "none" side draws no line (it exists only to override an
      # inherited border when merged on top of another spec).
      if (identical(b$style, "none")) return("")
      s <- styles[[b$style]]
      if (is.null(s)) stop(sprintf("Unknown border style: '%s'", b$style), call. = FALSE)
      color_cmd <- ""
      if (!is.null(b$color) && !is.null(color_index_map)) {
        idx <- color_index_map[[b$color]]
        if (!is.null(idx)) color_cmd <- paste0("\\brdrcf", idx)
      }
      paste0(prefixes[[side]], s, "\\brdrw", b$width, color_cmd)
    }
  } else {
    # Old-style: plain list with top/bottom/left/right as strings + width.
    width <- as.integer(border_spec$width %||% 15L)
    .side <- function(side) {
      type <- border_spec[[side]]
      if (is.null(type) || type %in% c("none", "")) return("")
      s <- styles[[type]]
      if (is.null(s)) stop(sprintf("Unknown border type: '%s'", type), call. = FALSE)
      paste0(prefixes[[side]], s, "\\brdrw", width)
    }
  }
  paste0(.side("top"), .side("bottom"), .side("left"), .side("right"))
}

# Merge an override border on top of a base border.
#
#   base = NULL, override = NULL -> NULL
#   base = X,    override = NULL -> X
#   base = NULL, override = Y    -> Y           (was: dropped -- bug)
#   base = X,    override = Y    -> X with non-NULL sides of Y replacing X
#
# Used by:
#   * the data-row loop (body x first_row / last_row),
#   * `.render_header_row()` (zone x col_spec per-cell),
#   * `.render_spanning_rows()` (zone x col_spec per-cell).
.effective_row_border <- function(base_border, override) {
  if (is.null(override) || length(override) == 0L) return(base_border)
  if (is.null(base_border)) return(override)
  if (inherits(base_border, "rtf_border")) {
    return(.merge_rtf_border(base_border, override))
  }
  .merge_list(base_border, override)
}

# -- Column width computation ---------------------------------------------------

# Compute cumulative cellx positions for a table.
# Priority: column_widths_twips > col_rel_width > the default (default_col_widths()).
.compute_cellx <- function(ncols, writable_width_twips, tbl) {
  if (!is.null(tbl$column_widths_twips)) {
    widths <- tbl$column_widths_twips
    if (length(widths) != ncols) {
      stop(sprintf("`column_widths_twips` length (%d) must match ncol (%d).",
                   length(widths), ncols), call. = FALSE)
    }
    # a width that is no positive whole number of twips (NA, -1, Inf, "a")
    # used to be written as it came, NA or negative
    if (!is.numeric(widths) || any(!is.finite(widths)) || any(widths <= 0) ||
        any(widths != round(widths))) {
      stop("`column_widths_twips` values must be positive whole numbers ",
           "(twips).", call. = FALSE)
    }
    widths <- as.integer(widths)
    return(cumsum(widths))
  }

  # Determine total table width.
  total_w <- if (!is.null(tbl$table_width_twips)) {
    as.integer(tbl$table_width_twips)
  } else if (!is.null(tbl$table_width_pct_of_writable)) {
    as.integer(round(writable_width_twips * as.numeric(tbl$table_width_pct_of_writable)))
  } else {
    as.integer(writable_width_twips)
  }

  if (!is.null(tbl$col_rel_width)) {
    rel <- suppressWarnings(as.numeric(tbl$col_rel_width))
    if (length(rel) != ncols) {
      stop(sprintf("`col_rel_width` length (%d) must match ncol (%d).",
                   length(rel), ncols), call. = FALSE)
    }
    # NA or a string used to stop with "missing value where TRUE/FALSE
    # needed", Inf to pass
    if (!is.numeric(tbl$col_rel_width) || any(!is.finite(rel)) || any(rel <= 0))
      stop("`col_rel_width` values must be positive.", call. = FALSE)
    widths <- as.integer(round(total_w * rel / sum(rel)))
    widths[ncols] <- total_w - sum(widths[-ncols])  # absorb rounding drift
    return(cumsum(widths))
  }

  # None given: the row headings by their content, the data columns sharing
  # the rest (default_col_widths())
  cumsum(.default_cellx_widths(tbl, ncols, total_w))
}

# Total rendered width (twips) of a page's content, so the title / footnote
# block can be drawn as a table of the SAME width as the content above/below it.
#   * rtftable -> the column total (last cumulative \cellx position).
#   * rtfplot  -> the figure display width (mirrors .render_rtfplot()).
#   * otherwise (no content) -> the writable page width.
.content_width_twips <- function(ct, writable_width_twips) {
  if (inherits(ct, "rtftable")) {
    ref_df <- if (!is.null(ct$data_list)) ct$data_list[[1L]] else ct$data
    ncols  <- ncol(ref_df)
    if (is.null(ncols) || ncols == 0L) return(as.integer(writable_width_twips))
    cellx <- .compute_cellx(ncols, writable_width_twips, ct)
    return(as.integer(cellx[ncols]))
  }
  if (inherits(ct, "rtfplot")) {
    return(as.integer(.rtfplot_display_twips(ct)$w))
  }
  as.integer(writable_width_twips)
}

# Horizontal placement of the title / footnote table: follow the content so the
# block sits directly above / below it (table_align for tables, align for plots).
.content_align <- function(ct) {
  if (inherits(ct, "rtftable")) return(ct$table_align %||% "left")
  if (inherits(ct, "rtfplot"))  return(ct$align %||% "center")
  "left"
}

# -- Cell content builder -------------------------------------------------------

# Build the content string for one table cell (no \trowd / \cellx, just text+\cell).
# align: "left"|"right"|"center"
# All decoration flags are logical scalars.
.build_cell_content <- function(text, align = "left", bold = FALSE, italic = FALSE,
                                 underline = FALSE, indent_twips = 0L,
                                 pad_l = 72L, pad_r = 72L, color_idx = NULL,
                                 fs_cmd = "") {
  align_cmd <- switch(align, left = "\\ql", right = "\\qr", center = "\\qc", "\\ql")
  li <- as.integer(pad_l) + as.integer(indent_twips)
  ri <- as.integer(pad_r)

  # Apply decorations inside-out (outermost last so they wrap correctly).
  if (underline) text <- paste0("\\ul ", text, "\\ulnone ")
  if (italic)    text <- paste0("\\i ",  text, "\\i0 ")
  if (bold)      text <- paste0("\\b ",  text, "\\b0 ")
  # Text colour outermost: \cf<idx> ... \cf1 (reset to the default black at
  # colour-table index 1).
  if (!is.null(color_idx)) {
    text <- paste0("\\cf", as.integer(color_idx), " ", text, "\\cf1 ")
  }

  paste0(align_cmd, "\\li", li, "\\ri", ri, fs_cmd, " ", text, "\\cell")
}

# Top / bottom cell padding, as cell-definition commands written before a
# cell's \cellx (#125).  "" when both are 0 (or NULL), so a document that sets
# neither is written exactly as before.
#
# Word reads \clpadl as the TOP padding and \clpadt as the LEFT one -- the
# reverse of the RTF specification's names -- and writes them that way itself;
# LibreOffice follows Word.  So the top padding is written as Word writes it,
# \clpadl<N>\clpadfl3, and the bottom as \clpadb<N>\clpadfb3 (twips; the
# \clpadf* unit 3 is twips).  Left / right padding stays the paragraph
# indent \li / \ri.
.cell_vpad_cmd <- function(top = 0L, bottom = 0L) {
  top    <- as.integer(top    %||% 0L)
  bottom <- as.integer(bottom %||% 0L)
  paste0(if (top    > 0L) paste0("\\clpadl", top,    "\\clpadfl3") else "",
         if (bottom > 0L) paste0("\\clpadb", bottom, "\\clpadfb3") else "")
}

# -- Row renderers --------------------------------------------------------------

# Build one complete RTF table row string.
# cell_defs:    character vector - one border+valign+\cellx string per column.
# cell_contents: character vector - one \q..\li..\ri.. text\cell string per column.
# row_height_twips: integer or NULL.
.build_row <- function(cell_defs, cell_contents, row_height_twips = NULL, table_align = "left") {
  rh <- if (!is.null(row_height_twips) && as.integer(row_height_twips) != 0L)
    paste0("\\trrh", as.integer(row_height_twips)) else ""
  align_cmd <- switch(table_align, center = "\\trqc", right = "\\trqr", "")
  paste0("\\trowd", rh, align_cmd, paste(cell_defs, collapse = ""), paste(cell_contents, collapse = ""), "\\row")
}

# Build cell definition strings (border + valign + \cellx) for all columns.
# Resolve one cell's vertical edges within a row of `n` cells.
#
# An rtf_border always describes a *selection*: `left`/`right` are the
# selection's outer edges and `inside_v` is what separates the cells inside it.
# There is no second reading to switch to -- an absent `inside_v` simply means
# no interior rule -- so this runs unconditionally.
#
# `j` and `n` count *cells*, not columns: on a row with a spanning cell the
# interior rules land on cell boundaries, so nothing is drawn inside a merged
# cell.  Same as Word.
.cell_edge_border <- function(b, j, n) {
  if (!inherits(b, "rtf_border")) return(b)
  b$left  <- if (j == 1L) b$left  else b$inside_v
  b$right <- if (j == n)  b$right else b$inside_v
  b
}

# Resolve one row's horizontal edges within a zone of `n` rows.
#
# Mirror image of .cell_edge_border on the other axis: `top`/`bottom` are the
# zone's outer edges and `inside_h` is what separates its rows.
.zone_row_border <- function(b, idx, n) {
  if (!inherits(b, "rtf_border")) return(b)
  # Interior boundaries are drawn once, as the bottom of the upper row: giving
  # the lower row a matching top as well would emit the same rule twice.
  b$top    <- if (idx == 1L) b$top    else NULL
  b$bottom <- if (idx == n)  b$bottom else b$inside_h
  b
}

# The border of each row of a block whose rows are fixed -- a page header or
# footer band, a title or footnote block -- written as one zone.
#
# `zone` (an rtf_border or NULL) is the whole block's: `top` above the first
# row, `bottom` below the last, `inside_h` between rows (.zone_row_border());
# its `left` / `right` / `inside_v` are left for .cell_edge_border() to place
# on each row's cells.  `own` holds each row's own rtf_border (or NULL),
# merged side by side over the zone's, so a side the row sets wins.
#
# A boundary both rows draw is drawn once, as the upper row's bottom, as
# .zone_row_border() does: the lower row's own `top` is dropped, after
# replacing the upper row's bottom when that came only from the zone (a row's
# side beats the zone's).  A lower row's top with nothing above it stays.
.block_row_borders <- function(zone, own) {
  n   <- length(own)
  eff <- lapply(seq_len(n), function(i) {
    .merge_rtf_border(.zone_row_border(zone, i, n), own[[i]])
  })
  for (i in seq_len(n)[-1L]) {
    top    <- if (inherits(eff[[i]], "rtf_border")) eff[[i]]$top
    bottom <- if (inherits(eff[[i - 1L]], "rtf_border")) eff[[i - 1L]]$bottom
    if (is.null(top) || is.null(bottom)) next
    # both rows draw the boundary: the upper row's bottom carries it -- the
    # lower row's own top when the upper row's comes only from the zone
    if (is.null(own[[i - 1L]]$bottom)) eff[[i - 1L]]["bottom"] <- list(top)
    eff[[i]]["top"] <- list(NULL)
  }
  eff
}

.build_cell_defs <- function(cellx, border_spec, valign_cmd,
                             color_index_map = NULL, shade = NULL) {
  n <- length(cellx)
  # One shading command per column, "" where the column has no fill.
  shade_cmds <- if (is.null(shade)) rep("", n) else
    vapply(seq_len(n), function(j)
      .cell_shading_cmd(if (j <= length(shade)) shade[[j]] else NULL,
                        color_index_map), character(1L))
  # Nothing to distribute when the row carries no vertical rules at all, which
  # is the common case (clinical tables draw horizontal rules only).
  if (!inherits(border_spec, "rtf_border") ||
      (is.null(border_spec$left) && is.null(border_spec$right) &&
       is.null(border_spec$inside_v))) {
    border_cmds <- .build_border_commands(border_spec, color_index_map)
    return(vapply(seq_len(n),
                  function(j) paste0(border_cmds, shade_cmds[j], valign_cmd,
                                     "\\cellx", cellx[j]),
                  character(1L)))
  }
  vapply(seq_len(n), function(j) {
    paste0(.build_border_commands(.cell_edge_border(border_spec, j, n),
                                  color_index_map),
           shade_cmds[j], valign_cmd, "\\cellx", cellx[j])
  }, character(1L))
}

# Outer-frame border for a header row at position `idx` of `n` total.
#
#   * top      -> present only on the FIRST row
#   * bottom   -> present only on the LAST row
#   * left/right -> preserved on every row (per-cell behaviour is
#                  controlled by the renderer; this just passes them
#                  through unchanged)
#
# Returns NULL when nothing would be emitted.
.header_outer_border <- function(idx, n, zone_border) {
  if (is.null(zone_border)) return(NULL)
  # Same outer/inside rule as every other zone.
  b <- .zone_row_border(zone_border, idx, n)
  if (is.null(b$top) && is.null(b$bottom) && is.null(b$left) &&
      is.null(b$right) && is.null(b$inside_v)) return(NULL)
  rtf_border(top = b$top, bottom = b$bottom, left = b$left, right = b$right,
             inside_v = b$inside_v)
}

# Render spanning-header row(s).
#
# spanning_header: list of spec lists with the following fields:
#   from, to     -- (required) 1-based column range covered by the cell.
#   label        -- (required) cell text.
#   align        -- (optional) "left" / "center" / "right".
#                   Default: inherit from col_spec[[from]]$header_align
#                   (the leftmost covered column's header alignment),
#                   which itself cascades from col_spec$align.
#                   Final fallback: "center".
#   bold         -- (optional) TRUE / FALSE.  Default FALSE.
#   italic       -- (optional) TRUE / FALSE.  Default FALSE.
#   underline    -- (optional) TRUE / FALSE.  Default FALSE.
#   promoted     -- (internal) TRUE on a label-row cell promoted by
#                   style_header(); it takes col_spec[[from]]$header_background
#                   and $header_color.
#
# `border_spec` is the row-level border (only top on first / bottom on
# last header row, per .header_outer_border()).  `group_bottom_side`,
# when non-NULL, adds a bottom border to every spanning cell that
# covers more than one column -- the typical "underline the group
# label" look.  Pass NULL to suppress (e.g. when this spanning row is
# itself the last header row and the row-level bottom already covers
# the whole span).
# Per-column "cell id" coverage for one header row, so adjacent columns that
# belong to the same cell share an id.  Used to decide where the column
# grouping changes between two header rows.
#   * labels row (character vector) -> every column is its own cell.
#   * spanning row (list of {from,to,...}) -> covered columns share an id;
#     any uncovered (gap) column becomes its own single-column cell.
.header_row_coverage <- function(row, kind, ncols) {
  if (!identical(kind, "spanning")) return(seq_len(ncols))
  cov <- integer(ncols)
  k   <- 0L
  for (cell in row) {
    f <- as.integer(cell$from); t <- as.integer(cell$to)
    if (is.na(f) || is.na(t)) next
    k <- k + 1L
    cov[f:t] <- k
  }
  for (j in seq_len(ncols)) if (cov[j] == 0L) { k <- k + 1L; cov[j] <- k }
  cov
}

# Internal cell-break positions of a header row: position b (1..ncols-1) is a
# boundary when columns b and b+1 belong to different cells.
.header_row_boundaries <- function(cov) {
  n <- length(cov)
  if (n < 2L) return(integer(0))
  which(cov[-n] != cov[-1L])
}

# `next_boundaries`: the cell-break positions of the FOLLOWING header row (see
# .header_row_boundaries).  A multi-column spanning cell receives the group
# underline only when its column range is broken below -- i.e. some boundary in
# the next row falls strictly inside the span.  NULL means "unknown" and keeps
# the legacy behaviour of underlining every multi-column cell.
.render_spanning_rows <- function(spanning_header, cellx, border_spec,
                                   row_height_twips, pad_l, pad_r, valign_cmd,
                                   col_spec = NULL,
                                   table_align = "left",
                                   group_bottom_side = NULL,
                                   next_boundaries = NULL,
                                   markup = "script",
                                   color_index_map = NULL, fs_cmd = "") {
  if (is.null(spanning_header) || length(spanning_header) == 0L) return(character())
  ncols <- length(cellx)

  # Determine span coverage per column (0 = not spanned, k = span group index).
  coverage <- integer(ncols)
  for (k in seq_along(spanning_header)) {
    sp <- spanning_header[[k]]
    for (j in as.integer(sp$from):as.integer(sp$to)) {
      coverage[j] <- k
    }
  }

  # -- Per-cell border resolution ------------------------------------------
  #   row's outer frame (border_spec)
  #   + multi-col group bottom (if applicable)
  #   + col_spec[[from]]$border override
  .cell_border <- function(k, single_col_idx = NULL,
                          cell_idx = 1L, n_cells = 1L) {
    eff <- .cell_edge_border(border_spec, cell_idx, n_cells)
    if (!is.null(k) && k > 0L) {
      sp        <- spanning_header[[k]]
      from_idx  <- as.integer(sp$from)
      to_idx    <- as.integer(sp$to)
      multi_col <- to_idx > from_idx
      # Underline a multi-column cell only when the grouping changes below it:
      # the next header row must break the span somewhere inside [from, to-1].
      # `next_boundaries = NULL` keeps the legacy "always underline" behaviour.
      span_broken <- is.null(next_boundaries) ||
        any(next_boundaries >= from_idx & next_boundaries <= to_idx - 1L)
      if (multi_col && !is.null(group_bottom_side) && span_broken) {
        if (is.null(eff)) eff <- rtf_border()
        eff <- .merge_rtf_border(eff, rtf_border(bottom = group_bottom_side))
      }
      if (!is.null(col_spec) && from_idx >= 1L && from_idx <= length(col_spec)) {
        cb <- col_spec[[from_idx]]$border
        if (!is.null(cb)) {
          eff <- if (is.null(eff)) cb else .merge_rtf_border(eff, cb)
        }
      }
      # A per-cell border on the header cell itself (col_cell(border = ...))
      # takes precedence over everything above -- including the automatic
      # group-underline -- so an author can fine-tune or remove individual
      # rules (see col_cell()).
      if (!is.null(sp$border)) {
        eff <- if (is.null(eff)) sp$border else .merge_rtf_border(eff, sp$border)
      }
    } else if (!is.null(single_col_idx) && !is.null(col_spec) &&
                single_col_idx <= length(col_spec)) {
      cb <- col_spec[[single_col_idx]]$border
      if (!is.null(cb)) {
        eff <- if (is.null(eff)) cb else .merge_rtf_border(eff, cb)
      }
    }
    eff
  }

  # Build cell definitions: spanned columns use merged width.
  # Count the emitted cells first -- a span counts once -- so that inside_v can
  # be placed on cell boundaries rather than column boundaries.
  n_cells <- 0L
  j <- 1L
  while (j <= ncols) {
    k <- coverage[j]
    n_cells <- n_cells + 1L
    j <- if (k > 0L) as.integer(spanning_header[[k]]$to) + 1L else j + 1L
  }

  cell_defs <- character()
  j <- 1L
  ci <- 0L
  while (j <= ncols) {
    k  <- coverage[j]
    ci <- ci + 1L
    if (k > 0L) {
      sp     <- spanning_header[[k]]
      to_idx <- as.integer(sp$to)
      bc     <- .build_border_commands(
        .cell_border(k, cell_idx = ci, n_cells = n_cells), color_index_map)
      # A label-row cell promoted by style_header(border = / underline = )
      # keeps its column's header fill, as the label row had it (#872).
      if (isTRUE(sp$promoted) && !is.null(col_spec) && j <= length(col_spec)) {
        bc <- paste0(bc, .cell_shading_cmd(col_spec[[j]]$header_background,
                                           color_index_map))
      }
      cell_defs <- c(cell_defs, paste0(bc, valign_cmd, "\\cellx", cellx[to_idx]))
      j <- to_idx + 1L
    } else {
      bc <- .build_border_commands(
        .cell_border(NULL, single_col_idx = j, cell_idx = ci, n_cells = n_cells),
        color_index_map)
      cell_defs <- c(cell_defs, paste0(bc, valign_cmd, "\\cellx", cellx[j]))
      j <- j + 1L
    }
  }

  # Resolve the alignment for a spanning cell.
  .span_align <- function(sp) {
    if (!is.null(sp$align)) return(sp$align)
    from_idx <- as.integer(sp$from)
    if (!is.null(col_spec) && from_idx >= 1L && from_idx <= length(col_spec)) {
      below <- col_spec[[from_idx]]$header_align
      if (!is.null(below) && nzchar(below)) return(below)
    }
    "center"
  }

  # Build cell contents.
  #
  # Apply decorations inside-out so the outermost wrapper closes last.
  # All of bold / italic / underline default to FALSE -- spanning labels
  # are rendered in normal weight unless explicitly opted in.
  cell_contents <- character()
  j <- 1L
  while (j <= ncols) {
    k <- coverage[j]
    if (k > 0L) {
      sp        <- spanning_header[[k]]
      label     <- .format_cell_text(sp$label %||% "", markup)
      if (isTRUE(sp$underline)) label <- paste0("\\ul ", label, "\\ulnone ")
      if (isTRUE(sp$italic))    label <- paste0("\\i ",  label, "\\i0 ")
      if (isTRUE(sp$bold))      label <- paste0("\\b ",  label, "\\b0 ")
      # A promoted label-row cell keeps its column's header text colour,
      # as the label row had it.
      hc <- if (isTRUE(sp$promoted) && !is.null(col_spec) &&
                j <= length(col_spec)) col_spec[[j]]$header_color
      if (!is.null(hc) && !is.null(color_index_map) &&
          !is.null(color_index_map[[hc]])) {
        label <- paste0("\\cf", as.integer(color_index_map[[hc]]), " ",
                        label, "\\cf1 ")
      }
      al        <- .span_align(sp)
      align_cmd <- switch(al, left = "\\ql", right = "\\qr",
                              center = "\\qc", "\\qc")
      cell_contents <- c(cell_contents,
        paste0(align_cmd, "\\li", pad_l, "\\ri", pad_r, fs_cmd, " ", label, "\\cell"))
      j <- as.integer(sp$to) + 1L
    } else {
      cell_contents <- c(cell_contents,
        paste0("\\ql\\li", pad_l, "\\ri", pad_r, fs_cmd, " \\cell"))
      j <- j + 1L
    }
  }

  .build_row(cell_defs, cell_contents, row_height_twips, table_align)
}

# Render one column-header row.
#
# Per-cell border resolution:
#   effective_border[j] = merge(zone_header_border, col_spec[[j]]$border)
# where the col_spec entry's non-NULL sides override the zone border.
# This lets users put e.g. a thicker bottom line under a single column
# without affecting the rest of the header.
.render_header_row <- function(hdr_labels, cellx, border_spec, row_height_twips,
                                pad_l, pad_r, valign_cmd, col_spec,
                                table_align = "left", markup = "script",
                                fs_cmd = "",
                                color_index_map = NULL) {
  ncols <- length(cellx)

  # Build per-cell definitions: each cell may have its own border.
  cell_defs <- vapply(seq_len(ncols), function(j) {
    eff_border <- .cell_edge_border(border_spec, j, ncols)
    col_border <- col_spec[[j]]$border
    if (!is.null(col_border)) {
      eff_border <- .effective_row_border(eff_border, col_border)
    }
    bc <- .build_border_commands(eff_border, color_index_map)
    paste0(bc, .cell_shading_cmd(col_spec[[j]]$header_background,
                                 color_index_map),
           valign_cmd, "\\cellx", cellx[j])
  }, character(1L))

  cell_contents <- vapply(seq_len(ncols), function(j) {
    spec  <- col_spec[[j]]
    text  <- .format_cell_text(if (j <= length(hdr_labels)) hdr_labels[[j]] else "", markup)
    bold  <- isTRUE(spec$header_bold)
    itl   <- isTRUE(spec$header_italic)
    align <- spec$header_align %||% "center"
    # the column's header text colour (style_cols(header_color = )); none
    # given, no colour command, as before
    color_idx <- if (!is.null(spec$header_color) && !is.null(color_index_map))
      color_index_map[[spec$header_color]] else NULL
    .build_cell_content(text, align, bold, itl, FALSE, 0L, pad_l, pad_r,
                        color_idx = color_idx, fs_cmd = fs_cmd)
  }, character(1L))
  .build_row(cell_defs, cell_contents, row_height_twips, table_align)
}

# Resolve one body cell's text and styling into an RTF cell-content string.
#
# `spec` is the column's entry from col_spec; `j` indexes the per-column
# override vectors in `row_cell_styles` (non-NA entries win over col_spec).
# `force_align`, when non-NULL, overrides both -- the decimal-split halves use
# it so a per-cell align override cannot break the point alignment.
.data_cell_content <- function(spec, raw_val, j, row_cell_styles,
                               pad_l, pad_r, markup, color_index_map,
                               force_align = NULL, fs_cmd = "") {
  text        <- .format_cell_text(if (is.na(raw_val)) "" else as.character(raw_val), markup)
  align       <- spec$align       %||% "left"
  bold        <- isTRUE(spec$bold)
  itl         <- isTRUE(spec$italic)
  ul          <- isTRUE(spec$underline)
  indent      <- as.integer(spec$indent_twips %||% 0L)
  color_hex   <- spec$color       %||% NULL          # per-column text colour
  # Per-cell style overrides: non-NA entries win over col_spec defaults.
  if (!is.null(row_cell_styles)) {
    cs <- row_cell_styles
    if (!is.null(cs$align) && j <= length(cs$align) &&
        !is.na(cs$align[j]))
      align  <- as.character(cs$align[j])
    if (!is.null(cs$bold) && j <= length(cs$bold) &&
        !is.na(cs$bold[j]))
      bold   <- isTRUE(cs$bold[j])
    if (!is.null(cs$italic) && j <= length(cs$italic) &&
        !is.na(cs$italic[j]))
      itl    <- isTRUE(cs$italic[j])
    if (!is.null(cs$underline) && j <= length(cs$underline) &&
        !is.na(cs$underline[j]))
      ul     <- isTRUE(cs$underline[j])
    if (!is.null(cs$indent_twips) && j <= length(cs$indent_twips) &&
        !is.na(cs$indent_twips[j]))
      indent <- as.integer(cs$indent_twips[j])
    if (!is.null(cs$color) && j <= length(cs$color) && !is.na(cs$color[j]))
      color_hex <- cs$color[j]
  }
  if (!is.null(force_align)) align <- force_align
  # Resolve the colour hex to a colour-table index (NULL -> default black).
  color_idx <- if (!is.null(color_hex) && !is.null(color_index_map))
                 color_index_map[[color_hex]] else NULL
  .build_cell_content(text, align, bold, itl, ul, indent, pad_l, pad_r,
                      color_idx = color_idx, fs_cmd = fs_cmd)
}

# Render one data row.
# row_cell_styles: NULL, or a list with optional per-column vectors
#   $bold, $italic, $underline (logical), $indent_twips (integer),
#   $align, $color (character), and $border (a list of rtf_border / NULL) --
#   each of length ncols.  NA / NULL entries mean "no override; fall back to
#   col_spec (or, for $border, the row's zone border)".  Non-NA values win
#   over col_spec for that column.
#
# `dsplit_row`: NULL, or the output of .decimal_split_row() -- the row's cells
#   already expanded onto the decimal-split geometry.  When supplied, `vals`,
#   `cellx` and `col_spec` are the EXPANDED ones and rendering is delegated to
#   .render_data_row_split(); when NULL every code path below is the original,
#   untouched one.
# One row rendered as a single cell spanning every column (#312).
#
# The text is the row's first non-empty value -- for a stub_cols() label row
# that is the group label, which sits in the stub column with the rest empty.
# Alignment and styling come from the first column's spec, so the heading
# inherits the stub column's look, with cell_styles able to override it.
.render_data_row_span <- function(vals, cellx, border_spec, row_height_twips,
                                  pad_l, pad_r, valign_cmd, col_spec,
                                  table_align, row_cell_styles,
                                  color_index_map, markup, fs_cmd) {
  txt <- ""
  for (v in vals) {
    if (!is.na(v) && nzchar(as.character(v))) { txt <- as.character(v); break }
  }
  right <- cellx[length(cellx)]
  # plan_empty()'s rule on a spanned sentence row that is not the page's
  # first (its own field: a label row's cell borders stay as they were)
  if (inherits(row_cell_styles$span_border, "rtf_border")) {
    border_spec <- .merge_rtf_border(border_spec, row_cell_styles$span_border)
  }
  cell_def <- paste0(.build_border_commands(border_spec, color_index_map),
                     valign_cmd, "\\cellx", right)
  content <- .data_cell_content(col_spec[[1L]], txt, 1L, row_cell_styles,
                                pad_l, pad_r, markup, color_index_map,
                                fs_cmd = fs_cmd)
  .build_row(cell_def, content, row_height_twips, table_align)
}

.render_data_row <- function(vals, cellx, border_spec, row_height_twips,
                              pad_l, pad_r, valign_cmd, col_spec,
                              table_align = "left",
                              row_cell_styles = NULL,
                              color_index_map = NULL,
                              markup = "script",
                              dsplit_row = NULL, dsplit = NULL, fs_cmd = "") {
  # A spanned label row (stub_cols(label_span = TRUE), #312) is ONE cell
  # running to the table's right edge.  It takes precedence over the decimal
  # split: a group heading is never a number to line up.  The span is
  # expressed as "to the last cellx", never as column indices, so a column
  # page produced by paginate_cols() merges exactly its own columns with no
  # re-indexing.
  if (isTRUE(row_cell_styles$span_row)) {
    return(.render_data_row_span(
      vals, cellx, border_spec, row_height_twips, pad_l, pad_r, valign_cmd,
      col_spec, table_align, row_cell_styles, color_index_map, markup,
      fs_cmd))
  }
  if (!is.null(dsplit_row)) {
    return(.render_data_row_split(
      vals, cellx, border_spec, row_height_twips, pad_l, pad_r, valign_cmd,
      col_spec, table_align, row_cell_styles, color_index_map, markup,
      dsplit_row, dsplit, fs_cmd))
  }
  ncols <- length(cellx)

  # Per-cell border overrides (cell_styles$border): each cell's rtf_border
  # merges ON TOP of the row's resolved zone border (body x first/last row),
  # per side -- the same last-writer-wins chain the header renderers use.
  # Rows without an override keep the shared fast path.
  cell_borders <- if (!is.null(row_cell_styles)) row_cell_styles$border
  # Cell fill, resolved per column the way text colour is: the column's
  # `background` is the default, a non-NA `cell_styles$background` wins.
  shade <- .row_backgrounds(col_spec, row_cell_styles, ncols)
  if (is.list(cell_borders) &&
      !all(vapply(cell_borders, is.null, logical(1L)))) {
    shade_cmds <- vapply(seq_len(ncols), function(j)
      .cell_shading_cmd(shade[[j]], color_index_map), character(1L))
    cell_defs <- vapply(seq_len(ncols), function(j) {
      b   <- if (j <= length(cell_borders)) cell_borders[[j]]
      eff <- .cell_edge_border(border_spec, j, ncols)
      if (!is.null(b)) eff <- .effective_row_border(eff, b)
      paste0(.build_border_commands(eff, color_index_map), shade_cmds[j],
             valign_cmd, "\\cellx", cellx[j])
    }, character(1L))
  } else {
    cell_defs <- .build_cell_defs(cellx, border_spec, valign_cmd,
                                  color_index_map, shade = shade)
  }
  cell_contents <- vapply(seq_len(ncols), function(j) {
    .data_cell_content(col_spec[[j]],
                       if (j <= length(vals)) vals[[j]] else NA,
                       j, row_cell_styles, pad_l, pad_r, markup,
                       color_index_map, fs_cmd = fs_cmd)
  }, character(1L))
  .build_row(cell_defs, cell_contents, row_height_twips, table_align)
}

# -- rtftable renderer ----------------------------------------------------------

# Render one data.frame section of an rtftable (headers + data rows).
# Used by both single-DF and multi-DF render paths.
# cell_styles: NULL, or a list of length nrow(df) where each element is
#   NULL (no override) or list($bold, $italic, $underline, $indent_twips).
.render_rtftable_section <- function(
    df, col_headers, cellx, border, col_spec,
    hdr_h, data_h, blank_h, blank_set,
    pad_l, pad_r, valign_cmd,
    spanning_header, table_align = "left",
    cell_styles = NULL, color_index_map = NULL,
    blank_row_normalize = character(0), markup = "script",
    dsplit = NULL, dsplit_offset = 0L, fs_cmd = "") {

  # The whole column-header block always renders over the ORIGINAL column
  # geometry -- only data rows use the decimal-split one (`dsplit$cellx`).
  ncols <- length(cellx)
  nrows <- nrow(df)
  lines <- character()

  # -- Column-header block -------------------------------------------------
  #
  # The whole header block (the legacy standalone `spanning_header`
  # argument plus every entry of `col_headers`) is treated as a single
  # outer-framed unit:
  #
  #   * `border$header$top`     is applied only to the topmost row.
  #   * `border$header$bottom`  is applied only to the bottommost row.
  #   * Intermediate rows carry no row-level top/bottom border by
  #     default (per-column overrides via `col_spec[[j]]$border`
  #     still apply, and so do explicit `border$header$left/right`).
  #
  # On any spanning row that is *not* the last header row, every cell
  # covering more than one column additionally receives a bottom border
  # -- the typical clinical TFL "underline the group label" look.
  #
  # `border$spanning`, when supplied, takes precedence over
  # `border$header` for spanning rows.
  hdr_border  <- border$header
  span_border <- border$spanning %||% border$header

  header_rows <- list()
  header_kind <- character()
  if (!is.null(spanning_header)) {
    header_rows[[length(header_rows) + 1L]] <- spanning_header
    header_kind <- c(header_kind, "spanning")
  }
  for (hdr_row in col_headers) {
    is_spanning <- is.list(hdr_row) && length(hdr_row) > 0L &&
                   is.list(hdr_row[[1L]]) && !is.null(hdr_row[[1L]]$from)
    header_rows[[length(header_rows) + 1L]] <- hdr_row
    header_kind <- c(header_kind, if (is_spanning) "spanning" else "labels")
  }
  n_hdr_rows <- length(header_rows)

  for (idx in seq_len(n_hdr_rows)) {
    hdr_row <- header_rows[[idx]]
    kind    <- header_kind[[idx]]
    zone    <- if (kind == "spanning") span_border else hdr_border
    row_b   <- .header_outer_border(idx, n_hdr_rows, zone)
    if (kind == "spanning") {
      # Boundaries of the next header row -- used to underline a spanning cell
      # only where the column grouping actually changes below it.
      nb <- if (idx < n_hdr_rows) {
        .header_row_boundaries(
          .header_row_coverage(header_rows[[idx + 1L]],
                               header_kind[[idx + 1L]], ncols))
      } else {
        integer(0)
      }
      lines <- c(lines, .render_spanning_rows(
        hdr_row, cellx, row_b, hdr_h, pad_l, pad_r, valign_cmd,
        col_spec = col_spec, table_align = table_align,
        # border = "none" (no border at all) draws no group underline either
        # (#870); an author who wants it there asks for it per cell.
        group_bottom_side = if (idx < n_hdr_rows && !is.null(border)) {
          (hdr_border$bottom %||% span_border$bottom %||% rtf_border_line())
        } else {
          NULL   # last header row's outer frame already supplies the bottom
        },
        next_boundaries = nb, fs_cmd = fs_cmd,
        markup = markup,
        color_index_map = color_index_map
      ))
    } else {
      lines <- c(lines, .render_header_row(
        hdr_row, cellx, row_b, hdr_h, pad_l, pad_r, valign_cmd,
        col_spec, table_align, markup = markup, fs_cmd = fs_cmd,
        color_index_map = color_index_map
      ))
    }
  }

  align_cmd <- switch(table_align, center = "\\trqc", right = "\\trqr", "")

  # A blank row is a body row (#869): inside a frame it carries the body
  # zone's left / right edges, its inside_v (then it is written one empty cell
  # per column, so the vertical rules run through it) and inside_h as its
  # bottom.  A leading blank row of a table with no header row takes the
  # frame's top edge off the first data row, a trailing one the frame's bottom
  # edge off the last data row -- only the edge the frame put there, never one
  # a zone set or erased itself (border$frame, .expand_table_border()).
  frame     <- border$frame
  body_zone <- if (inherits(border$body, "rtf_border")) border$body
  lead_blank  <- 0L %in% blank_set
  trail_blank <- nrows > 0L && nrows %in% blank_set
  move_top    <- lead_blank && !is.null(frame$top) &&
                 identical(border$first_row$top, frame$top)
  move_bottom <- trail_blank && !is.null(frame$bottom) &&
                 identical(border$last_row$bottom, frame$bottom)
  .has_line <- function(s) !is.null(s) && !identical(s$style, "none")

  .blank_row_rtf <- function(where = "inside") {
    b <- rtf_border()
    b$left     <- body_zone$left
    b$right    <- body_zone$right
    b$inside_v <- body_zone$inside_v
    b$top      <- if (where == "lead" && move_top) frame$top
    b$bottom   <- if (where == "trail") {
      if (move_bottom) frame$bottom
    } else {
      body_zone$inside_h
    }
    if (!any(vapply(c("top", "bottom", "left", "right", "inside_v"),
                    function(s) .has_line(b[[s]]), logical(1L)))) {
      # No rule touches it: the bare full-width spacer, as always.
      return(paste0("\\trowd\\trgaph0\\trleft0\\trrh", blank_h,
                    align_cmd, "\\clvertalb\\cellx", cellx[ncols],
                    " \\cell\\row"))
    }
    cx   <- if (.has_line(b$inside_v)) cellx else cellx[ncols]
    defs <- .build_cell_defs(cx, b, "\\clvertalb", color_index_map)
    paste0("\\trowd\\trgaph0\\trleft0\\trrh", blank_h, align_cmd,
           paste(defs, collapse = ""),
           paste(rep(" \\cell", length(cx)), collapse = ""), "\\row")
  }

  # Data rows, with blank separator rows spliced in.
  #
  # blank_row_normalize controls two render-time behaviours:
  #   "detect"   -- a data row whose every cell is NA / "" (empty or ASCII
  #                 whitespace) is emitted as a single full-width blank row
  #                 (via .blank_row_rtf()) rather than one empty cell per column.
  #   "collapse" -- a run of >= 2 consecutive blank rows (separator rows and/or
  #                 detected empty data rows) is reduced to a single blank row.
  detect_blank   <- "detect"   %in% blank_row_normalize
  collapse_blank <- "collapse" %in% blank_row_normalize

  # A cell is "empty" when NA or, after trimming ASCII whitespace, "".  NBSP
  # (U+00A0) is NOT ASCII whitespace, so an indent-only cell is not empty.
  .row_all_empty <- function(row) {
    vals <- as.character(unlist(row, use.names = FALSE))
    all(is.na(vals) | !nzchar(trimws(vals)))
  }

  out        <- character()
  prev_blank <- FALSE
  add_blank  <- function(where = "inside") {
    if (collapse_blank && prev_blank) return(invisible())
    out        <<- c(out, .blank_row_rtf(where))
    prev_blank <<- TRUE
  }
  add_data <- function(txt) {
    out        <<- c(out, txt)
    prev_blank <<- FALSE
  }

  if (0L %in% blank_set) add_blank("lead")

  for (i in seq_len(nrows)) {
    if (detect_blank && .row_all_empty(df[i, , drop = FALSE])) {
      add_blank()
    } else {
      # When nrows == 1 the only row is BOTH the first and the last row;
      # merge both overrides so e.g. the TFL "bottom on last row" still
      # applies to a single-row table.
      # `body` spans every data row, so its inside_h (when set) is the rule
      # between data rows and its top/bottom become the section's outer edges.
      row_border <- .zone_row_border(border$body, i, nrows)
      if (i == 1L && !is.null(border$first_row)) {
        row_border <- .effective_row_border(row_border, border$first_row)
      }
      if (i == nrows && !is.null(border$last_row)) {
        row_border <- .effective_row_border(row_border, border$last_row)
      }
      # The frame's edge moved onto a leading / trailing blank row (#869):
      # this row meets the blank one at an inside boundary instead.
      if (i == 1L && move_top) row_border$top <- NULL
      if (i == nrows && move_bottom) row_border$bottom <- body_zone$inside_h
      rcs <- if (!is.null(cell_styles) && i <= length(cell_styles))
               cell_styles[[i]] else NULL
      row_vals <- as.list(df[i, , drop = FALSE])
      if (is.null(dsplit)) {
        add_data(.render_data_row(
          row_vals,
          cellx, row_border, data_h, pad_l, pad_r, valign_cmd, col_spec, table_align,
          row_cell_styles = rcs,
          color_index_map = color_index_map,
          markup = markup, fs_cmd = fs_cmd
        ))
      } else {
        drow <- .decimal_split_row(dsplit, row_vals, dsplit_offset + i)
        add_data(.render_data_row(
          drow$vals,
          dsplit$cellx, row_border, data_h, pad_l, pad_r, valign_cmd,
          dsplit$col_spec, table_align,
          row_cell_styles = .decimal_split_cell_styles(dsplit, rcs),
          color_index_map = color_index_map,
          markup = markup,
          dsplit_row = drow, dsplit = dsplit, fs_cmd = fs_cmd
        ))
      }
    }
    if (i %in% blank_set) add_blank(if (i == nrows) "trail" else "inside")
  }

  c(lines, out)
}

# Render an rtftable object to a character vector of RTF row strings.
# Handles both single-DF and multi-DF modes transparently.
# font_half_points drives the default row-height lookup when the table does
# not specify an explicit row_height_twips.
.render_rtftable <- function(tbl, writable_width_twips, font_half_points = 18L,
                             font_index_map = list(),
                             color_index_map = NULL,
                             doc_row_height = NULL, doc_pad_l = 0L, doc_pad_r = 0L,
                             doc_markup = "script", doc_pad_t = 0L,
                             doc_pad_b = 0L) {
  border   <- tbl$border
  col_spec <- tbl$col_spec
  # Markup: the table's own setting wins; otherwise inherit the document default.
  eff_markup <- if (!is.null(tbl$markup)) tbl$markup else doc_markup
  # Cell padding: the table's own value wins; otherwise inherit the document
  # default (which already folds in the option / resource baseline).
  pad_l    <- tbl$cell_padding_left_twips  %||% doc_pad_l
  pad_r    <- tbl$cell_padding_right_twips %||% doc_pad_r

  # Top / bottom padding (#125) the same way, written with the vertical
  # alignment into every cell definition (blank separator rows excepted:
  # they are spacers of their own height).
  pad_t    <- tbl$cell_padding_top_twips    %||% doc_pad_t
  pad_b    <- tbl$cell_padding_bottom_twips %||% doc_pad_b

  cmds       <- .load_rtf_commands()
  valign_cmd <- paste0(cmds$cell_valign[[tbl$cell_valign]] %||% "\\clvertalb",
                       .cell_vpad_cmd(pad_t, pad_b))

  # Determine column count from whichever mode is active.
  ref_df <- if (!is.null(tbl$data_list)) tbl$data_list[[1L]] else tbl$data
  ncols  <- ncol(ref_df)

  if (ncols == 0L) return(cmds$paragraph$empty_table)

  cellx <- .compute_cellx(ncols, writable_width_twips, tbl)

  # Decimal-point alignment (set_decimal_split()): a render-time expansion of
  # the BODY geometry only.  NULL whenever the feature is off or no selected
  # column actually carries a decimal separator -- then every renderer below
  # takes its original path.
  dsplit <- .decimal_split_plan(tbl, cellx, col_spec, eff_markup)

  # Resolve the effective body row height:
  #   * explicit positive integer  -> use as given
  #   * 0L                          -> legacy "automatic" (no \trrh emitted)
  #   * NULL                        -> apply the document-wide default
  # Font size and row height resolve together (#292): a table that sets its own
  # font size gets the height that size implies, rather than inheriting a
  # document height chosen for a different one.
  metrics   <- .resolve_element_metrics(tbl$font_size_half_points,
                                        tbl$row_height_twips,
                                        font_half_points, doc_row_height)
  effective <- metrics$rh
  fs_cmd    <- paste0(.f_cmd_for(tbl$font, font_index_map),
                      .fs_cmd_for(metrics$fs, font_half_points))

  # Apply row_height_exact flag: negate twips value to signal \trrh exact height.
  .apply_exact <- function(h) {
    if (isTRUE(tbl$row_height_exact) && !is.null(h) && as.integer(h) > 0L)
      -as.integer(h)
    else
      h
  }
  hdr_h   <- .apply_exact(tbl$header_row_height_twips %||% effective)
  data_h  <- .apply_exact(effective)
  blank_h <- .apply_exact(tbl$blank_row_height_twips %||% effective)

  blank_set <- if (!is.null(tbl$blank_rows)) tbl$blank_rows else integer(0)

  table_align <- tbl$table_align %||% "left"

  if (!is.null(tbl$data_list)) {
    # -- Multi-DF mode ----------------------------------------------------------
    lines  <- character()
    cs_all <- tbl$cell_styles   # flat list covering all rows across DFs
    row_offset <- 0L
    for (df_i in seq_along(tbl$data_list)) {
      df      <- tbl$data_list[[df_i]]
      # Per-DF header (NULL -> use column names of this DF).
      hdr_spec    <- tbl$col_header_list[[df_i]]
      col_headers <- hdr_spec %||% list(names(df))
      n_this <- nrow(df)
      # -1 is after the last row of each data frame (#1196)
      blank_this <- unique(replace(blank_set, blank_set == -1L, n_this))

      # Slice the cell_styles window for this DF section.
      cs_section <- if (!is.null(cs_all) && row_offset < length(cs_all)) {
        cs_all[seq_len(n_this) + row_offset]
      } else NULL

      lines <- c(lines, .render_rtftable_section(
        df          = df,
        col_headers = col_headers,
        cellx       = cellx,
        border      = border,
        col_spec    = col_spec,
        hdr_h       = hdr_h,
        data_h      = data_h,
        blank_h     = blank_h,
        blank_set   = blank_this,
        pad_l       = pad_l,
        pad_r       = pad_r,
        valign_cmd  = valign_cmd,
        spanning_header = tbl$spanning_header,
        table_align     = table_align,
        cell_styles     = cs_section,
        color_index_map = color_index_map,
        blank_row_normalize = tbl$blank_row_normalize %||% character(0),
        markup = eff_markup, fs_cmd = fs_cmd,
        dsplit = dsplit, dsplit_offset = row_offset
      ))
      row_offset <- row_offset + n_this
    }
    return(lines)
  }

  # -- Single-DF mode ---------------------------------------------------------
  df          <- tbl$data
  col_headers <- tbl$col_header %||% list(names(df))

  .render_rtftable_section(
    df          = df,
    col_headers = col_headers,
    cellx       = cellx,
    border      = border,
    col_spec    = col_spec,
    hdr_h       = hdr_h,
    data_h      = data_h,
    blank_h     = blank_h,
    blank_set   = blank_set,
    pad_l       = pad_l,
    pad_r       = pad_r,
    valign_cmd  = valign_cmd,
    spanning_header = tbl$spanning_header,
    table_align     = table_align,
    cell_styles     = tbl$cell_styles,
    color_index_map = color_index_map,
    blank_row_normalize = tbl$blank_row_normalize %||% character(0),
    markup = eff_markup,
    dsplit = dsplit, dsplit_offset = 0L, fs_cmd = fs_cmd
  )
}

# -- rtfplot renderer -----------------------------------------------------------

.render_rtfplot <- function(plot_obj, writable_width_twips) {
  cmds <- .load_rtf_commands()

  # Display dimensions: native size at the image's DPI (100%) unless the user
  # gave an explicit width_twips / height_twips. See .rtfplot_display_twips().
  disp   <- .rtfplot_display_twips(plot_obj)
  disp_w <- disp$w
  disp_h <- disp$h

  # Read file and convert to uppercase hex.
  raw  <- readBin(plot_obj$path, "raw", n = file.info(plot_obj$path)$size)
  # Split into 126-char lines for readability (standard RTF practice).
  hex_chars <- toupper(paste(format(as.hexmode(as.integer(raw)), width = 2L), collapse = ""))
  hex_lines <- character()
  start <- 1L
  while (start <= nchar(hex_chars)) {
    hex_lines <- c(hex_lines, substr(hex_chars, start, start + 125L))
    start <- start + 126L
  }
  hex_block <- paste(hex_lines, collapse = "\n")

  align_cmd <- switch(plot_obj$align %||% "center",
    left   = "\\ql",
    right  = "\\qr",
    center = "\\qc",
    "\\qc"
  )

  template <- switch(plot_obj$img_type,
                     png = cmds$picture$png_template,
                     emf = cmds$picture$emf_template,
                     cmds$picture$jpeg_template)
  .cmd_fmt(template, list(
    align    = align_cmd,
    picw     = plot_obj$img_width,
    pich     = plot_obj$img_height,
    picwgoal = disp_w,
    pichgoal = disp_h,
    hex      = hex_block
  ))
}

# -- Header / footer renderer (unchanged from original) ------------------------

# Does any text cell of a normalised header/footer contain `{PAGE}`?
# Used to decide whether each sub-page of an rtf_section needs its own
# RTF section break so the static `{PAGE}` token can bake the actual
# sub-page number (not the section's first-page number).
#
# NB: matches *only* the literal `{PAGE}` token, not `{AUTO_PAGE}` --
#   we treat them as separate regexes by using a word-ish boundary check.
.uses_static_page_token <- function(hf) {
  if (is.null(hf) || length(hf$rows) == 0L) return(FALSE)
  for (row in hf$rows) {
    txt <- if (is.list(row) && !is.null(row$columns)) row$columns else row
    txt <- as.character(txt)
    for (cell in txt) {
      if (is.na(cell)) next
      # `{PAGE}` only -- exclude {AUTO_PAGE} via a non-A character (or BOS) before P.
      if (grepl("(?:^|[^A-Z_])\\{PAGE\\}", cell, perl = TRUE)) return(TRUE)
    }
  }
  FALSE
}

# A header/footer row left with nothing to say (rtf_header(drop_empty_rows =
# TRUE)): it has tokens of one's own, every one empty, and the rest is blanks
# and brackets ("<{POPULATION}>").  A row with no token, or one of
# rtfreporter's own ({PAGE}) or an unknown one, is never empty.
.hf_row_empty <- function(row, tokens) {
  txt <- if (is.list(row) && !is.null(row$columns)) row$columns else row
  txt <- as.character(unlist(txt))
  txt <- paste(txt[!is.na(txt)], collapse = " ")
  rx <- "\\{[A-Z][A-Z0-9_]*\\}"
  m <- regmatches(txt, gregexpr(rx, txt))[[1L]]
  if (!length(m)) return(FALSE)
  nm <- substr(m, 2L, nchar(m) - 1L)
  if (!all(nm %in% names(tokens))) return(FALSE)
  if (any(nzchar(trimws(tokens[nm])))) return(FALSE)
  !nzchar(gsub("[][[:space:]<>():;,.|/-]", "", gsub(rx, "", txt)))
}

# Normalize a section header/footer value to list(rows=list(...), width_twips=NULL).
# Accepts: NULL | plain named vector (single row) | list(rows=list(...)) | list(columns=c(...)) (legacy).
.normalize_hf <- function(hf) {
  if (is.null(hf)) return(NULL)
  # Already multi-row form
  if (is.list(hf) && !is.null(hf$rows)) return(hf)
  # Legacy single-row list(columns = c(...))
  if (is.list(hf) && !is.null(hf$columns)) return(list(rows = list(hf), width_twips = NULL))
  # Plain named vector -- single row
  list(rows = list(hf), width_twips = NULL)
}

.render_header_footer <- function(hf, writable_width_twips, is_footer = FALSE,
                                   current_page = NULL, total_pages = NULL,
                                   color_index_map = NULL,
                                   font_half_points = 18L,
                                   doc_row_height = NULL,
                                   doc_pad_l = NULL, doc_pad_r = NULL,
                                   doc_markup = character(0),
                                   font_index_map = list(),
                                   doc_pad_t = NULL, doc_pad_b = NULL,
                                   table_align = "left", band = FALSE) {
  if (is.null(hf) || length(hf$rows) == 0L) {
    return(character())
  }

  rows        <- hf$rows
  if (isTRUE(hf$drop_empty_rows)) {
    rows <- Filter(function(r) !.hf_row_empty(r, .run_ctx$tokens), rows)
    if (!length(rows)) return(character())
  }
  hf_markup   <- hf$markup %||% doc_markup
  hf_border   <- hf$border   # rtf_border or NULL
  # Width: the absolute `width_twips` wins (the legacy form), then the shared
  # `width` vocabulary, then the writable width.  A header/footer band has no
  # table body above it, so "content" resolves to the writable width too.
  # `width_twips = 0` is "not set" (a band of no width cannot be read), as
  # rtftable(table_width_twips = 0) is.
  width       <- if (!is.null(hf$width_twips) && hf$width_twips > 0L) {
    as.integer(hf$width_twips)
  } else if (!is.null(hf$width)) {
    .resolve_block_width(hf$width, writable_width_twips, writable_width_twips,
                         default = "page")
  } else {
    writable_width_twips
  }
  cmds <- .load_rtf_commands()
  table_cmd <- cmds$table
  align_cmd <- cmds$alignment

  # Row height: the band's own value wins; otherwise the document default;
  # otherwise the font-aware baseline.
  # Font size and row height resolve together (#292): a band that sets its own
  # size gets the height that size implies.
  hf_metrics <- .resolve_element_metrics(hf$font_size_half_points,
                                         hf$row_height_twips,
                                         font_half_points, doc_row_height)
  rh_full <- hf_metrics$rh
  hf_fs   <- paste0(.f_cmd_for(hf$font, font_index_map),
                    .fs_cmd_for(hf_metrics$fs, font_half_points))
  rh_str  <- .cmd_fmt(table_cmd$row_height_template,
                       list(row_height_twips = rh_full))

  # Cell padding (left/right): the band's own value wins; otherwise inherit the
  # document default (which folds in the option / resource baseline).
  defaults <- .load_rtfreporter_defaults()
  pad_l <- as.integer(hf$cell_padding_left_twips  %||% doc_pad_l %||%
                       defaults$default_cell_padding_left_twips  %||% 0L)
  pad_r <- as.integer(hf$cell_padding_right_twips %||% doc_pad_r %||%
                       defaults$default_cell_padding_right_twips %||% 0L)
  # Top / bottom (#125): the same chain, written into each cell definition.
  pad_t <- hf$cell_padding_top_twips    %||% doc_pad_t %||%
    defaults$default_cell_padding_top_twips    %||% 0L
  pad_b <- hf$cell_padding_bottom_twips %||% doc_pad_b %||%
    defaults$default_cell_padding_bottom_twips %||% 0L
  vpad_cmd <- .cell_vpad_cmd(pad_t, pad_b)
  band_rows <- list()  # per row: the band's height with and without wrapping

  # The band's border is the whole zone's, resolved over the rows written
  # (after drop_empty_rows): top above the first, bottom below the last,
  # inside_h between rows, left / right / inside_v on each row's cells.  A
  # row given as a list may carry its own `border`, whose sides win.
  row_borders <- .block_row_borders(
    hf_border, lapply(rows, function(r) if (is.list(r)) r$border))

  out_rows <- character()
  for (row_idx in seq_along(rows)) {
    row_def  <- rows[[row_idx]]
    # Accept plain vector c(l=..., r=...) directly, or legacy list(columns=c(...)).
    cols_vec <- if (is.list(row_def) && !is.null(row_def$columns)) row_def$columns else row_def
    # A row given as a list may carry its own height, over the band's (#125).
    row_rh <- if (is.list(row_def)) row_def$row_height_twips
    row_rh_str <- if (is.null(row_rh)) rh_str else
      .cmd_fmt(table_cmd$row_height_template,
               list(row_height_twips = as.integer(row_rh)))
    # the text colour: the row's (list form), else the band's (#42)
    row_color <- (if (is.list(row_def)) row_def$color) %||% hf$color
    color_idx <- if (!is.null(row_color) && !is.null(color_index_map))
                   color_index_map[[toupper(row_color)]] else NULL
    # bold / italic / underline: the row's (list form), on every cell, in
    # the words a title row uses (GAPS G14); left out, the text is plain
    row_emph <- if (is.list(row_def))
      c(bold = isTRUE(row_def$bold), italic = isTRUE(row_def$italic),
        underline = isTRUE(row_def$underline)) else c(FALSE, FALSE, FALSE)
    if (is.null(cols_vec) || length(cols_vec) == 0L) {
      cols_vec <- c("")
    }

    col_names <- names(cols_vec)
    if (is.null(col_names)) col_names <- rep("", length(cols_vec))

    has_l <- "l" %in% col_names
    has_r <- "r" %in% col_names
    has_c <- "c" %in% col_names

    # Column count rules:
    # - c present with l or r -> 3 columns (fill missing with "")
    # - l + r (no c)          -> 2 columns
    # - single key only       -> 1 column
    # - unnamed               -> count-based defaults
    if (has_c && (has_l || has_r)) {
      n_cols <- 3L
      aligns <- c("left", "center", "right")
      cols_display <- c(
        if (has_l) cols_vec[col_names == "l"][[1L]] else "",
        cols_vec[col_names == "c"][[1L]],
        if (has_r) cols_vec[col_names == "r"][[1L]] else ""
      )
    } else if (has_l && has_r) {
      n_cols <- 2L; aligns <- c("left", "right")
      cols_display <- c(cols_vec[col_names == "l"][[1L]], cols_vec[col_names == "r"][[1L]])
    } else if (has_c) {
      n_cols <- 1L; aligns <- "center"
      cols_display <- c(cols_vec[col_names == "c"][[1L]])
    } else if (has_l) {
      n_cols <- 1L; aligns <- "left"
      cols_display <- c(cols_vec[col_names == "l"][[1L]])
    } else if (has_r) {
      n_cols <- 1L; aligns <- "right"
      cols_display <- c(cols_vec[col_names == "r"][[1L]])
    } else {
      n_cols <- length(cols_vec)
      if (n_cols > 3L) stop("Header/footer supports up to 3 columns per row.", call. = FALSE)
      aligns <- if (n_cols == 1L) {
        "center"
      } else if (n_cols == 2L) c("left", "right") else c("left", "center", "right")
      cols_display <- cols_vec
    }

    cell_w <- floor(width / n_cols)
    cellx  <- cumsum(rep(cell_w, n_cols))
    # the last cell ends at the band's edge, whatever the division leaves
    cellx[n_cols] <- as.integer(width)
    cell_border_cmds <- vapply(seq_len(n_cols), function(j) {
      .build_border_commands(.cell_edge_border(row_borders[[row_idx]], j, n_cols),
                             color_index_map)
    }, character(1L))

    row <- table_cmd$row_start
    row <- paste0(row, row_rh_str)
    # the block's placement across the page (a footnote under a centred
    # content, #968); a header / footer band stays at the margin
    row <- paste0(row, switch(table_align, center = "\\trqc",
                              right = "\\trqr", ""))
    for (j in seq_len(n_cols)) {
      cx <- cellx[j]
      if (nzchar(cell_border_cmds[j]) || nzchar(vpad_cmd)) {
        row <- paste0(row, cell_border_cmds[j], vpad_cmd, "\\cellx", cx)
      } else {
        row <- paste0(row, .cmd_fmt(table_cmd$cell_boundary_template, list(cx = cx)))
      }
    }
    row_lines <- 1L
    for (i in seq_len(n_cols)) {
      at <- switch(aligns[i], left = align_cmd$left, right = align_cmd$right,
                   center = align_cmd$center, align_cmd$default)
      txt <- .render_tokens(cols_display[i], current_page = current_page,
                            total_pages = total_pages, markup = hf_markup)
      # decorations inside-out, as a title cell's (.build_cell_content())
      if (nzchar(txt)) {
        if (row_emph[[3L]]) txt <- paste0("\\ul ", txt, "\\ulnone ")
        if (row_emph[[2L]]) txt <- paste0("\\i ",  txt, "\\i0 ")
        if (row_emph[[1L]]) txt <- paste0("\\b ",  txt, "\\b0 ")
      }
      if (!is.null(color_idx) && nzchar(txt)) {
        txt <- paste0("\\cf", as.integer(color_idx), " ", txt, "\\cf1 ")
      }
      # a page band's line that wraps is noted (#1207): said after the
      # render when a page of the section is too tall for it
      # (.band_wrap_message())
      if (band && nzchar(txt)) {
        row_lines <- max(row_lines, .note_band_wrap(
          txt, cellx[i] - (if (i > 1L) cellx[i - 1L] else 0L) - pad_l - pad_r,
          hf[["font"]], hf_metrics$fs, is_footer, row_idx))
      }
      row <- paste0(row,
                    at, "\\li", pad_l, "\\ri", pad_r, hf_fs, " ", txt, "\\cell")
    }
    row <- paste0(row, table_cmd$row_end)
    out_rows <- c(out_rows, row)
    rh_row <- as.integer(row_rh %||% rh_full)
    one <- function(n) .row_twips(rh_row, n, hf_metrics$fs, pad_t + pad_b, hf[["font"]])
    bd <- .row_borders_twips(row)
    band_rows[[row_idx]] <- c(wrapped = one(row_lines), plain = one(1L),
                              lines = row_lines, top = bd[["top"]],
                              bottom = bd[["bottom"]])
  }

  if (band) {
    attr(out_rows, "band_rows") <- band_rows
  }
  out_rows
}

# -- Color table helpers --------------------------------------------------------

# Collect all unique hex color strings used in border specs across the report.
# Returns a character vector of unique "#RRGGBB" strings (may be empty).
.collect_report_colors <- function(report) {
  cols <- character(0)

  .hf_colors <- function(hf) {
    if (is.null(hf)) return(character(0))
    # the text colours: the band's and its rows' (#42)
    txt <- c(hf$color, unlist(lapply(hf$rows, function(r) if (is.list(r)) r$color),
                              use.names = FALSE))
    txt <- toupper(as.character(txt))
    # the rows' own borders, after the band's
    rb <- unlist(lapply(hf$rows, function(r) {
      if (is.list(r) && inherits(r$border, "rtf_border"))
        .collect_border_colors(r$border)
    }), use.names = FALSE)
    b <- hf$border
    if (is.null(b) || !inherits(b, "rtf_border")) return(c(txt, rb))
    c(txt, .collect_border_colors(b), rb)
  }

  # Colours of the per-cell borders inside one col_header rows list.
  .header_border_colors <- function(rows) {
    if (is.null(rows) || !is.list(rows)) return(character(0))
    unlist(lapply(rows, function(row) {
      if (!is.list(row)) return(character(0))
      unlist(lapply(row, function(cell) {
        if (is.list(cell)) .collect_border_colors(cell$border) else character(0)
      }), use.names = FALSE)
    }), use.names = FALSE)
  }

  .tbl_colors <- function(tbl) {
    if (!inherits(tbl, "rtftable")) return(character(0))
    out <- character(0)
    tb <- tbl$border
    if (!is.null(tb) && inherits(tb, "rtf_table_border")) {
      out <- c(out, .collect_table_border_colors(tb))
    }
    # Per-column text colours and border colours (col_spec[[j]]).
    if (!is.null(tbl$col_spec)) {
      out <- c(out, unlist(lapply(tbl$col_spec, function(s) s$color),
                           use.names = FALSE))
      out <- c(out, unlist(lapply(tbl$col_spec, function(s) s$background),
                           use.names = FALSE))
      out <- c(out, unlist(lapply(tbl$col_spec, function(s) s$header_background),
                           use.names = FALSE))
      out <- c(out, unlist(lapply(tbl$col_spec, function(s) s$header_color),
                           use.names = FALSE))
      out <- c(out, unlist(lapply(tbl$col_spec, function(s)
        .collect_border_colors(s$border)), use.names = FALSE))
    }
    # Header-cell borders (col_cell(border = ) / adapter-read styles).
    out <- c(out, .header_border_colors(tbl$col_header))
    if (!is.null(tbl$col_header_list)) {
      out <- c(out, unlist(lapply(tbl$col_header_list, .header_border_colors),
                           use.names = FALSE))
    }
    if (!is.null(tbl$spanning_header)) {
      out <- c(out, .header_border_colors(list(tbl$spanning_header)))
    }
    # Per-cell text and border colours (cell_styles[[i]]).
    if (!is.null(tbl$cell_styles)) {
      out <- c(out, unlist(lapply(tbl$cell_styles, function(cs) {
        if (is.list(cs)) cs$color else NULL
      }), use.names = FALSE))
      out <- c(out, unlist(lapply(tbl$cell_styles, function(cs) {
        if (is.list(cs)) cs$background else NULL
      }), use.names = FALSE))
      out <- c(out, unlist(lapply(tbl$cell_styles, function(cs) {
        if (!is.list(cs) || !is.list(cs$border)) return(character(0))
        unlist(lapply(cs$border, .collect_border_colors), use.names = FALSE)
      }), use.names = FALSE))
    }
    out[!is.na(out)]
  }

  # Document-declared palette (rtf_document(color_table = ...)): make these
  # colours available by index even if no element references them yet.
  ct_doc <- report$document$color_table
  if (!is.null(ct_doc)) cols <- c(cols, as.character(ct_doc))

  for (sec in report$sections) {
    cols <- c(cols, .hf_colors(.normalize_hf(sec$header)))
    cols <- c(cols, .hf_colors(.normalize_hf(sec$footer)))
  }
  for (pg in report$pages) {
    ct <- pg$content
    if (inherits(ct, "rtftable")) cols <- c(cols, .tbl_colors(ct))
    cols <- c(cols, .text_block_colors(pg$title,    is_footer = FALSE))
    cols <- c(cols, .text_block_colors(pg$footnote, is_footer = TRUE))
  }
  # A page's later segments go last, after everything above, for the same
  # reason as their fonts (.collect_report_fonts()): the table stays the one
  # it always was unless they add a colour, which is now declared.
  for (pg in report$pages) {
    for (sg in pg$segments[-1L]) {
      cols <- c(cols, .tbl_colors(sg[["content"]]))
      cols <- c(cols, .text_block_colors(sg[["title"]],    is_footer = FALSE))
      cols <- c(cols, .text_block_colors(sg[["footnote"]], is_footer = TRUE))
    }
  }
  # The title and footnote blocks' own borders (rtf_titles(border = ),
  # rtf_footnotes(border = )), last, so a document without them keeps its table
  cols <- c(cols, .collect_border_colors(report$document$title_style$border),
            .collect_border_colors(report$document$footnote_style$border))
  # and a content's own (plan_titles(border = ), plan_footnotes(border = ))
  for (pg in report$pages) {
    for (sg in pg$segments) {
      cols <- c(cols, .collect_border_colors(sg[["title_border"]]),
                .collect_border_colors(sg[["footnote_border"]]))
    }
  }
  cols <- cols[!is.na(cols) & nzchar(cols)]
  # Black / white already occupy the reserved colour-table slots (index 1 / 2),
  # so drop them: declaring them adds nothing, and it keeps the default
  # color_table = "#000000" a no-op (no redundant palette entry).
  cols <- cols[!toupper(cols) %in% c("#000000", "#FFFFFF")]
  unique(cols)
}

# Resolve sections to sorted list with from_page / to_page ranges.
# Returns a list of list(header, footer, from_page, to_page).
.resolve_sections <- function(report) {
  n_pages <- length(report$pages)
  if (n_pages == 0L) return(list())

  sections <- report$sections
  from_pages <- vapply(sections, function(s) {
    fp <- s$from_page
    if (is.null(fp) || is.na(fp)) NA_integer_ else as.integer(fp)
  }, integer(1L))

  # Single section with no from_page -> covers all pages
  if (length(sections) == 1L && is.na(from_pages[1L])) from_pages[1L] <- 1L

  # Sort by from_page (NAs last, assigned sequentially)
  ord        <- order(from_pages, na.last = TRUE)
  sections   <- sections[ord]
  from_pages <- from_pages[ord]
  from_pages[1L] <- 1L  # first section always starts at page 1

  n_sec    <- length(sections)
  to_pages <- c(if (n_sec > 1L) from_pages[-1L] - 1L else integer(0L), n_pages)

  lapply(seq_len(n_sec), function(i) {
    list(
      header    = sections[[i]]$header,
      footer    = sections[[i]]$footer,
      # Absent -> inherit the document setting; NA -> off for this section.
      watermark     = sections[[i]]$watermark,
      has_watermark = isTRUE(sections[[i]]$has_watermark),
      from_page = from_pages[i],
      to_page   = to_pages[i]
    )
  })
}

# -- Title / footnote: content-width tables ----------------------------------
#
# Both blocks render as a SINGLE-COLUMN table whose width equals the content's
# rendered width (see .content_width_twips()), so they line up with the content.
# Each input row becomes one table row.  A block is either:
#   * a character vector  -- each entry is a row with the block's default style, or
#   * a list of rows      -- each row a string (default style) or a named list
#     list(text=, align=, bold=, italic=, underline=, color=, border=).
# An empty string ("") yields a blank row. (Legacy "{...}" tokens are NOT
# special -- they render literally, matching the established behaviour.)
#
#   title:    default centre + bold, no border.  NULL -> one blank row (a small
#             gap between the page header and the content).  character(0) -> none.
#   footnote: default left, normal weight; no rule by default (the rendered
#             footnote goes through footnote_band.R; a rule is drawn only when
#             `border` asks for one, see ?rtf_footnotes).  NULL /
#             character(0) -> suppress entirely.

# Normalize a title/footnote block to a list of resolved row records:
#   list(text, align, bold, italic, underline, color, border, blank, half)
.normalize_text_block <- function(block, is_footer, align = NULL) {
  def_align <- align %||% (if (is_footer) "left" else "center")
  def_bold  <- !is_footer
  if (is.null(block)) {
    # Title: a single blank gap row. Footnote: nothing.
    if (is_footer) return(list())
    block <- ""
  }
  if (length(block) == 0L) return(list())
  rows <- if (is.list(block)) block else as.list(block)
  # a {PAGE_HEADING} row no heading took on the way here (a figure's titles,
  # a report built by hand): it never prints
  if (!is_footer) {
    rows <- rows[!vapply(rows, function(r) identical(.title_row_text(r), .PAGE_HEADING_TOKEN),
                         logical(1L))]
  }

  fn <- if (is_footer) "rtf_footnotes" else "rtf_titles"
  out <- lapply(seq_along(rows), function(i) {
    r <- rows[[i]]
    if (is.null(r) || (is.character(r) && length(r) == 1L)) {
      txt <- if (is.null(r)) "" else r
      rec <- list(text = txt, align = def_align, bold = def_bold,
                  italic = FALSE, underline = FALSE, color = NULL, border = NULL)
    } else if (is.list(r)) {
      rec <- list(
        text      = r$text %||% "",
        align     = r$align %||% def_align,
        bold      = if (is.null(r$bold)) def_bold else isTRUE(r$bold),
        italic    = isTRUE(r$italic),
        underline = isTRUE(r$underline),
        color     = .check_hf_color(r$color, "color"),
        border    = r$border
      )
      if (!is.null(rec$border) && !inherits(rec$border, "rtf_border")) {
        stop("A title/footnote row `border` must be NULL or an rtf_border() object.",
             call. = FALSE)
      }
      # the row's own height, over the block's (#125); NULL leaves the record
      # as it was
      rec$row_height_twips <- .check_row_height(
        r$row_height_twips, sprintf("%s()` row %d's `row_height_twips", fn, i))
    } else {
      stop("Each title/footnote row must be a string or a named list.",
           call. = FALSE)
    }
    # An empty string is a blank row; everything else is literal text.
    rec$blank <- !nzchar(rec$text)
    rec
  })

  # Footnote separator: a top rule on the first row unless it sets its own border.
  if (is_footer && length(out) >= 1L && is.null(out[[1L]]$border)) {
    out[[1L]]$border <- rtf_border(top = TRUE)
    # marked, so the text format can tell this default from a border the user
    # wrote (see .warn_text_block_border())
    out[[1L]]$border_default <- TRUE
  }
  out
}

# The text format draws no paragraph border.  A `border` the user wrote on a
# title / footnote (a row's own, or the block's) is therefore ignored there:
# say so, once per render.  The footnote's default top line (marked
# `border_default` by .normalize_text_block()) is not the user's and never
# warns.  Outside a render (.run_ctx$text_border_warned is NULL) it warns
# every call.
.warn_text_block_border <- function(rows, style) {
  user <- !is.null(style$border) ||
    any(vapply(rows, function(r) !is.null(r$border) && !isTRUE(r$border_default),
               logical(1L)))
  if (!user || isTRUE(.run_ctx$text_border_warned)) return(invisible(FALSE))
  if (!is.null(.run_ctx$text_border_warned)) .run_ctx$text_border_warned <- TRUE
  warning("A title or footnote `border` is drawn only when title_format / ",
          "footnote_format = \"table\"; it is ignored in the text format.",
          call. = FALSE)
  invisible(TRUE)
}

# Hex colours referenced by a title/footnote block (row text + row borders),
# for the document colour table.
.text_block_colors <- function(block, is_footer) {
  rows <- tryCatch(.normalize_text_block(block, is_footer), error = function(e) list())
  cols <- character(0)
  for (rec in rows) {
    if (!is.null(rec$color)) cols <- c(cols, rec$color)
    if (!is.null(rec$border)) cols <- c(cols, .collect_border_colors(rec$border))
  }
  cols
}

# Render a title/footnote block as a single-column, content-width table.
.render_text_block_table <- function(block, total_width_twips, is_footer,
                                      font_half_points, pad_l, pad_r,
                                      valign_cmd, table_align,
                                      color_index_map = NULL,
                                      doc_row_height = NULL,
                                      markup = "script", style = NULL,
                                      font_index_map = list(),
                                      current_page = NULL,
                                      total_pages = NULL) {
  rows <- .normalize_text_block(block, is_footer, style$align)
  if (length(rows) == 0L) return(character())

  # Title / footnote rows inherit the document default row height, else the
  # font-aware baseline.
  m      <- .resolve_element_metrics(style$font_size_half_points,
                                     style$row_height_twips,
                                     font_half_points, doc_row_height)
  full_h <- m$rh
  # `[["font"]]`, not `$font`: a style that sets only `font_size_half_points`
  # has no `font` entry, and `$` would partial-match the size (#496).
  fs_cmd <- paste0(.f_cmd_for(style[["font"]], font_index_map),
                   .fs_cmd_for(m$fs, font_half_points))
  if (!is.null(style$markup)) markup <- style$markup
  cellx  <- as.integer(total_width_twips)
  # The block's border (rtf_titles(border = )) is the whole block's, as a
  # band's is; each row's own border wins side by side
  # (.block_row_borders()).  One cell a row: its left / right are the row's.
  borders <- .block_row_borders(style$border,
                                lapply(rows, function(rec) rec$border))
  for (i in seq_along(rows)) rows[[i]]$border <- borders[[i]]

  vapply(rows, function(rec) {
    cell_def <- paste0(.build_border_commands(rec$border, color_index_map),
                       valign_cmd, "\\cellx", cellx)
    if (isTRUE(rec$blank)) {
      content <- .build_cell_content("", rec$align, FALSE, FALSE, FALSE,
                                     0L, pad_l, pad_r, fs_cmd = fs_cmd)
      rh <- full_h
    } else {
      color_idx <- if (!is.null(rec$color) && !is.null(color_index_map))
                     color_index_map[[rec$color]] else NULL
      txt <- .substitute_page_tokens(.format_cell_text(rec$text, markup),
                                     current_page, total_pages)
      content <- .build_cell_content(txt, rec$align, isTRUE(rec$bold),
                                     isTRUE(rec$italic), isTRUE(rec$underline),
                                     0L, pad_l, pad_r, color_idx,
                                     fs_cmd = fs_cmd)
      rh <- full_h
    }
    if (!is.null(rec$row_height_twips)) rh <- rec$row_height_twips

    .build_row(cell_def, content, rh, table_align)
  }, character(1L))
}

# Render a title/footnote block as plain paragraphs (one per line) spanning the
# writable width, honouring per-row align / bold / italic / underline / colour.
# A row `border` does NOT apply in text mode (a paragraph carries no cell rule),
# so the footnote separator is only drawn in the table form; a border the user
# wrote is warned about once per render (.warn_text_block_border()).
.render_text_block_text <- function(block, is_footer, color_index_map = NULL,
                                    markup = "script", pad_l = 0L, pad_r = 0L,
                                    style = NULL, font_half_points = 18L,
                                    font_index_map = list(),
                                    current_page = NULL, total_pages = NULL) {
  rows <- .normalize_text_block(block, is_footer, style$align)
  if (length(rows) == 0L) return(character())
  .warn_text_block_border(rows, style)
  # Honour the document-wide cell padding as left/right paragraph indent, so the
  # "every element inherits the document padding" contract still holds.
  if (!is.null(style$markup)) markup <- style$markup
  fs_cmd <- paste0(.f_cmd_for(style[["font"]], font_index_map),   # not `$font` (#496)
                   .fs_cmd_for(style$font_size_half_points %||% font_half_points,
                        font_half_points))
  indent <- paste0("\\li", as.integer(pad_l), "\\ri", as.integer(pad_r), fs_cmd)
  vapply(rows, function(rec) {
    align_cmd <- switch(rec$align, left = "\\ql", right = "\\qr",
                        center = "\\qc", "\\ql")
    if (isTRUE(rec$blank)) {
      return(paste0("\\pard", align_cmd, indent, "\\par"))
    }
    txt <- .substitute_page_tokens(.format_cell_text(rec$text, markup),
                                   current_page, total_pages)
    if (isTRUE(rec$underline)) txt <- paste0("\\ul ", txt, "\\ulnone ")
    if (isTRUE(rec$italic))    txt <- paste0("\\i ",  txt, "\\i0 ")
    if (isTRUE(rec$bold))      txt <- paste0("\\b ",  txt, "\\b0 ")
    if (!is.null(rec$color) && !is.null(color_index_map) &&
        !is.null(color_index_map[[rec$color]])) {
      txt <- paste0("\\cf", as.integer(color_index_map[[rec$color]]), " ",
                    txt, "\\cf1 ")
    }
    paste0("\\pard", align_cmd, indent, " ", txt, "\\par")
  }, character(1L))
}

# Validate a title/footnote format selector ("text" | "table"); NULL -> default.
.resolve_text_block_format <- function(x, default) {
  if (is.null(x)) return(default)
  x <- as.character(x)[1L]
  if (!x %in% c("text", "table")) {
    stop("`title_format` / `footnote_format` must be \"text\" or \"table\"; got '",
         x, "'.", call. = FALSE)
  }
  x
}

# Build the RTF color table string from a character vector of hex colors.
# Returns the RTF {\colortbl ...} string.
#
# Reserved color-table slots:
#   index 1 = black (default text color)
#   index 2 = white (used by assemble_rtf() to render the PDF-outline
#             label as white-on-white invisible text -- see
#             .insert_bookmark()).  Always present so assemble_rtf()
#             can safely emit `\cf2` regardless of the user's color use.
#
# User colors therefore start at index 3.
.build_color_table_rtf <- function(hex_colors) {
  base <- "{\\colortbl;\\red0\\green0\\blue0;\\red255\\green255\\blue255;"
  if (length(hex_colors) == 0L) return(paste0(base, "}"))
  entries <- vapply(hex_colors, function(h) {
    h <- sub("^#", "", h)
    r <- strtoi(substr(h, 1L, 2L), 16L)
    g <- strtoi(substr(h, 3L, 4L), 16L)
    b <- strtoi(substr(h, 5L, 6L), 16L)
    sprintf("\\red%d\\green%d\\blue%d;", r, g, b)
  }, character(1L))
  paste0(base, paste(entries, collapse = ""), "}")
}

# Build a named list mapping "#RRGGBB" -> integer color-table index (1-based).
# Index 1 = black, index 2 = white (reserved for invisible markers),
# so user colors start at index 3.
.build_color_index_map <- function(hex_colors) {
  if (length(hex_colors) == 0L) return(list())
  idx <- seq_along(hex_colors) + 2L   # +2 because index 1 = black, 2 = white
  stats::setNames(as.list(idx), hex_colors)
}



# ============================================================================
# Pipe API Adapter: Convert rtf_document (public S3) -> rtfreport (internal S3)
# ============================================================================

# -- auto_section helpers -------------------------------------------------------

# Build a per-section header by appending a label row to the base header
# from the "_default" section.
# default_sec : the "_default" entry from pipe_doc$sections (or NULL).
# label       : character label to append as a new row.
# label_align : "left" | "center" | "right"
.build_auto_section_header <- function(default_sec, label, label_align = "left") {
  base_hdr <- if (!is.null(default_sec)) default_sec$header else NULL
  norm     <- .normalize_hf(base_hdr)

  label_row <- switch(label_align,
    right  = c(r = label),
    center = c(c = label),
    c(l = label)   # default: left
  )

  if (is.null(norm)) {
    # No base header: create a single-row header with just the label.
    return(list(rows = list(label_row)))
  }

  # Append label row to the existing rows list.
  norm$rows <- c(norm$rows, list(label_row))
  norm
}

# Stop when the resolved page leaves nothing to write on (#847): the left +
# right margins must be narrower than the page and the top + bottom margins
# lower than it, and a header / footer distance must lie on the page.  It is
# checked here, where the document's page is resolved, because a margin can
# come from an rtf_page(), a partial `page` list or an rtfreporter.page.*
# option, and the paper size is only known once these are put together.
.check_page_writable <- function(pg) {
  inch <- function(tw) sprintf("%g", round(tw / 1440, 4))
  w <- pg$width_twips; h <- pg$height_twips
  lr <- pg$margin_left_twips + pg$margin_right_twips
  tb <- pg$margin_top_twips + pg$margin_bottom_twips
  if (lr >= w) {
    stop(sprintf(paste0("The margins (L + R = %s in) leave no writable width ",
                        "on a %s in wide page."), inch(lr), inch(w)),
         call. = FALSE)
  }
  if (tb >= h) {
    stop(sprintf(paste0("The margins (T + B = %s in) leave no writable height ",
                        "on a %s in high page."), inch(tb), inch(h)),
         call. = FALSE)
  }
  for (k in c("header_dist", "footer_dist")) {
    d <- pg[[paste0(k, "_twips")]]
    if (!is.null(d) && d >= h) {
      stop(sprintf("`%s_in` (%s in) is not on the %s in high page.",
                   k, inch(d), inch(h)), call. = FALSE)
    }
  }
  invisible(pg)
}

# Internal helper: convert S3 rtf_document (pipe API) to internal S3 rtfreport.
.pipe_doc_to_rtfreport <- function(pipe_doc) {
  if (!inherits(pipe_doc, "rtf_document")) return(NULL)

  report <- .new_rtfreport()

  # Copy document-level settings.
  if (!is.null(pipe_doc$document$font_table)) {
    report <- .rtfreport_set_font_table(report, pipe_doc$document$font_table)
  }
  report$document$font_lang <- pipe_doc$document$font_lang
  if (!is.null(pipe_doc$document$color_table)) {
    report <- .rtfreport_set_color_table(report, pipe_doc$document$color_table)
  }
  if (!is.null(pipe_doc$document$page)) {
    ps <- pipe_doc$document$page
    # Resolve paper size / orientation / dimensions consistently (see
    # .resolve_page_geometry(): explicit dimensions win and orientation is
    # inferred from them; otherwise a paper_size preset is oriented to match).
    op <- .resolve_page_geometry(ps)
    pg <- list(
      orientation         = op$orientation,
      width_twips         = op$width_twips,
      height_twips        = op$height_twips,
      margin_left_twips   = .in_to_twips(ps$margin_left_in  %||% .opt("rtfreporter.page.margin_left_in")),
      margin_right_twips  = .in_to_twips(ps$margin_right_in %||% .opt("rtfreporter.page.margin_right_in")),
      margin_top_twips    = .in_to_twips(ps$margin_top_in   %||% .opt("rtfreporter.page.margin_top_in")),
      margin_bottom_twips = .in_to_twips(ps$margin_bottom_in %||% .opt("rtfreporter.page.margin_bottom_in"))
    )
    # Explicit header/footer band distance (page key wins over option); left
    # unset here means "derive as half the margin" at the emission step below.
    hd <- ps$header_dist_in %||% getOption("rtfreporter.page.header_dist_in")
    if (!is.null(hd)) pg$header_dist_twips <- .in_to_twips(hd)
    fd <- ps$footer_dist_in %||% getOption("rtfreporter.page.footer_dist_in")
    if (!is.null(fd)) pg$footer_dist_twips <- .in_to_twips(fd)
    .check_page_writable(pg)
    report <- .rtfreport_set_default_page(report, pg)
  }
  # Per-element style for the title / footnote blocks (#292) rides on the
  # document alongside the default format.
  report$document$title_style    <- pipe_doc$title_style
  report$document$footnote_style <- pipe_doc$footnote_style
  report$document$watermark      <- pipe_doc$document$watermark

  # The blocks laid out as printed pages (rtf_layout(), R/layout.R), copied
  # as they are: the sections, then the pages, each the blocks on it.
  layout <- .rtf_layout(pipe_doc)

  # The sections: one on each page rtf_section(page = n) names, then one on
  # each page an auto_section heading opens -- the page's own explicit
  # section wins over it: two sections starting on one page leave the first
  # with no pages (#548).  An auto section's band is the "_default"
  # section's with the heading as a row more.  With neither, the
  # "_default" section (rtf_section() without `page`) covers every page.
  default_sec <- pipe_doc$sections[["_default"]]
  all_keys      <- names(pipe_doc$sections)
  explicit_keys <- sort(as.integer(all_keys[all_keys != "_default"]))
  for (key in explicit_keys) {
    si <- pipe_doc$sections[[as.character(key)]]
    report <- .rtfreport_add_section(report, header = si$header,
                                     footer = si$footer, from_page = key,
                                     watermark = si$watermark,
                                     has_watermark = "watermark" %in% names(si))
  }
  for (p in layout$pages) {
    auto <- p$auto_section
    if (is.null(auto) || p$number %in% explicit_keys) next
    sec_header <- .build_auto_section_header(default_sec, auto$label,
                                             auto$label_align %||% "left")
    report <- .rtfreport_add_section(report, header = sec_header,
                                     footer = if (!is.null(default_sec)) default_sec$footer,
                                     from_page = p$number,
                                     watermark = default_sec$watermark,
                                     has_watermark = "watermark" %in% names(default_sec))
  }
  if (length(report$sections) == 0L) {
    if (!is.null(default_sec)) {
      report <- .rtfreport_add_section(report, header = default_sec$header,
                                       footer = default_sec$footer,
                                       watermark = default_sec$watermark,
                                       has_watermark =
                                         "watermark" %in% names(default_sec))
    } else {
      report <- .rtfreport_add_section(report)  # default covering all pages
    }
  }

  for (p in layout$pages) {
    report <- .rtfreport_add_page(report, segments = p$segments)
  }

  # The document's style (#804): its rtf_style() -- the shared level as the
  # document defaults, each section into its modules where they left a key
  # unset (R/rtf_style.R).
  .apply_style_to_report(report, pipe_doc$document)
}

#' Generate an RTF file from a report object
#'
#' Renders an `rtf_document` (from the pipe API) or internal `rtfreport`
#' object to an RTF file.
#'
#' @param doc An `rtf_document` object (from [rtf_document()]) or an internal
#'   `rtfreport` object.
#' @param report *Superseded* by `doc` (the name the other document
#'   functions use); documented, still working, not warned.
#' @param file_path Output RTF file path.  `NULL` (default): the document's
#'   own, `rtf_document(file = )`; one given here wins.
#' @param overwrite Logical; whether to write over an existing file.  `TRUE`
#'   (the default): a report program is run again and again,
#'   as `write.csv()` and `ggsave()` write over theirs.  `FALSE` stops when the
#'   file is there.  Anything but `TRUE` or `FALSE` is an error.
#' @param program Overrides, for this one file, the program the document
#'   names (`rtf_document(program = )`, where a program says it once), for
#'   the `{PROGRAM}` tokens (see *Run tokens*).  `NULL` (default) uses the
#'   document's own, then `getOption("rtfreporter.program")`, then finds
#'   it (see *Run tokens*).
#' @param program_fallback Overrides, for this one file, the document's
#'   `rtf_document(program_fallback = )`: the program to name when none is
#'   said and none is found.
#'
#' @section Run tokens:
#' Beside the page tokens (`{PAGE}`, `{TOTAL_PAGES}`, ...), any header,
#' footer, title or footnote cell may say which program wrote the file and
#' when, filled **as the file is written**:
#' \describe{
#'   \item{`{PROGRAM}`}{the program path, as given;}
#'   \item{`{PROGRAM_FULL}`}{the same path made absolute
#'     ([normalizePath()]), from the working folder when the file is
#'     written, with the system's separator: `\` on Windows, `/` elsewhere;}
#'   \item{`{PROGRAM_NAME}`, `{PROGRAM_DIR}`}{its file name and its folder;}
#'   \item{`{DATETIME}`}{the time the file is written, as
#'     `getOption("rtfreporter.datetime_format", "\%d\%b\%Y  \%H:\%M")`
#'     in the C locale (`25Sep2026  10:05`);}
#'   \item{`{DATETIME:<format>}`}{the same in another [strftime()] format,
#'     e.g. `{DATETIME:\%Y-\%m-\%dT\%H:\%M}`.}
#' }
#' The time is taken once per file, so every page shows the same one;
#' `options(rtfreporter.render_time = )` fixes it, for output that has to
#' be reproducible.  A `{PROGRAM}` token with no program known is an error.
#'
#' The program is said once, where the document is made --
#' `rtf_document(program = )` -- since one program writes one file;
#' `generate_rtfreport(program = )` overrides it for a single call;
#' `options(rtfreporter.program = )` sets one for the session.  When none is
#' said and a `{PROGRAM...}` token is used, it is found, in this order: the
#' file `source()` is running (the innermost), the script `Rscript` runs,
#' the document knitr is knitting, the file open in RStudio's editor (an
#' interactive session, with rstudioapi; not an Untitled one).  `source()`
#' comes before `Rscript`, so a batch (`Rscript run_all.R` that sources each
#' table's program) names each table's own program.  A program found is
#' said in a message; one said is not.  When nothing is found,
#' `rtf_document(program_fallback = )` is used -- last, after `Rscript`, so
#' a program's own file name always wins -- and said in a message too.
#' For a production run, say
#' it with `rtf_document(program = )`: a relative path found this way is
#' joined to the working folder, which `setwd()` may have moved.
#'
#' The file can be said there too: `rtf_document(file = "output/t_dm.rtf")`,
#' and then `generate_rtfreport(doc)` writes it; a `file_path` given here
#' wins.
#'
#' Tokens of one's own -- `{STUDY}`, `{CUTOFF}` -- come from
#' `rtf_document(tokens = list(STUDY = "ABC-123"))` and
#' `options(rtfreporter.tokens = )` (the document's value wins), and are
#' filled the same way, in headers, footers, titles and footnotes.  A column
#' header takes its values from [set_col_header()]'s `values` instead.
#'
#' The file name is completed to the one on disk, for every `{PROGRAM...}`
#' token: a file that is there gets its real case (`t_dm.R` that is
#' `T_DM.r` on Windows); a name with no extension becomes the program of
#' that name in its folder (`.R`, `.r`, `.Rmd`, `.qmd`), else gets `.R`; a
#' name with an extension that is not there is kept as it is.
#'
#' ```r
#' footer <- rtf_footer(list(
#'   c(l = "SD = Standard Deviation."),
#'   c(l = "{PROGRAM_FULL}      Generated on: {DATETIME}")))
#' doc <- rtf_document(program = "programs/t_dm.R") |>
#'   rtf_section(page = 1, footer = footer) |>
#'   rtf_tables(tbl)
#' generate_rtfreport(doc, "t_dm.rtf")
#' ```
#'
#' @return Invisibly returns `file_path`.
#'
#' @seealso [rtf_document()] / [rtf_tables()] to compose the report, and
#'   [assemble_rtf()] to concatenate several rendered files into one deliverable.
#'
#' @examples
#' df  <- data.frame(Parameter = "Age, Mean (SD)", Value = "75.1 (8.2)")
#' doc <- rtf_document() |>
#'   rtf_section(page = 1, header = NULL, footer = NULL) |>
#'   rtf_tables(as_rtftables(df), titles = list("Table 14.1.1"))
#'
#' out <- tempfile(fileext = ".rtf")     # write to a temporary file
#' generate_rtfreport(doc, out)      # written over if it is there
#' file.exists(out)
#'
#' # A fuller report: a header and a footer with tokens, a title block and
#' # a footnote, then the file
#' dm <- data.frame(
#'   Parameter = c("Age (years)", "  Mean (SD)", "Sex, n (%)", "  Female", "  Male"),
#'   Placebo   = c("", "74.8 (8.1)", "", "40 (50.0)", "40 (50.0)"),
#'   Drug      = c("", "75.4 (8.3)", "", "42 (52.5)", "38 (47.5)"))
#' doc <- rtf_document(tokens = list(STUDY = "DEMO-01")) |>
#'   rtf_section(page = 1,
#'     header = rtf_header(list(c(l = "Study {STUDY}",
#'                                r = "Page {AUTO_PAGE} of {AUTO_TOTAL_PAGES}"))),
#'     footer = rtf_footer(list(c(l = "Generated on: {DATETIME}")))) |>
#'   rtf_tables(as_rtftables(dm),
#'              titles = list(c("Table 14.1.1", "Demographics")),
#'              footnotes = list("SD = Standard Deviation."))
#' generate_rtfreport(doc, out)
#' sum(grepl("DEMO-01", readLines(out, warn = FALSE))) > 0
#' @export
generate_rtfreport <- function(doc, file_path = NULL, overwrite = TRUE,
                               program = NULL, program_fallback = NULL,
                               report = NULL) {
  # `report =` is superseded by `doc` (#594); written by name with the file
  # by position, the file came in as `doc`
  if (!is.null(report)) {
    if (!missing(doc) && missing(file_path)) file_path <- doc
    doc <- report
  }
  report <- doc
  # the file: the one given, else the document's own (rtf_document(file = ))
  if (is.null(file_path) && inherits(report, "rtf_document")) {
    file_path <- report$document$file
  }
  if (is.null(file_path)) {
    stop("generate_rtfreport(): no file to write -- give `file_path`, or ",
         "the document's with `rtf_document(file = )`.", call. = FALSE)
  }
  if (!is.character(file_path) || length(file_path) != 1L || is.na(file_path) ||
      !nzchar(file_path)) {
    stop("`file_path` must be a single string: the RTF file's path.", call. = FALSE)
  }
  # "yes" or NA used to be read as FALSE without a word
  if (!is.logical(overwrite) || length(overwrite) != 1L || is.na(overwrite)) {
    stop("`overwrite` must be TRUE or FALSE.", call. = FALSE)
  }
  # the run tokens' context, for this call only
  if (is.null(program) && inherits(report, "rtf_document")) {
    program <- report$document$program
  }
  if (is.null(program_fallback) && inherits(report, "rtf_document")) {
    program_fallback <- report$document$program_fallback
  }
  .run_ctx$program <- .resolve_program(program)
  .run_ctx$program_fallback <- .check_program(program_fallback,
                                              "program_fallback")
  .run_ctx$program_done <- FALSE
  .run_ctx$text_border_warned <- FALSE
  .run_ctx$band_wraps <- list()
  .run_ctx$band_pages <- list()
  .run_ctx$band_geom <- NULL
  .run_ctx$band_box <- NULL
  .run_ctx$time <- .resolve_render_time()
  .run_ctx$tokens <- .user_tokens(
    if (inherits(report, "rtf_document")) report$document$tokens)
  on.exit({
    .run_ctx$program <- NULL
    .run_ctx$program_fallback <- NULL
    .run_ctx$program_done <- NULL
    .run_ctx$text_border_warned <- NULL
    .run_ctx$band_wraps <- NULL
    .run_ctx$band_pages <- NULL
    .run_ctx$band_geom <- NULL
    .run_ctx$band_box <- NULL
    .run_ctx$band_section <- NULL
    .run_ctx$band_font <- NULL
    .run_ctx$time <- NULL
    .run_ctx$tokens <- NULL
    .run_ctx$page_values <- NULL
  }, add = TRUE)
  if (inherits(report, "rtf_document")) {
    report <- .pipe_doc_to_rtfreport(report)
    if (is.null(report)) {
      stop("`doc` must be an rtf_document or rtfreport object.", call. = FALSE)
    }
  } else if (!inherits(report, "rtfreport")) {
    stop("`doc` must be an rtf_document (from rtf_document()) or rtfreport object.",
         call. = FALSE)
  }
  if (file.exists(file_path) && !isTRUE(overwrite)) {
    stop("`file_path` already exists and `overwrite = FALSE`.", call. = FALSE)
  }

  report <- .rtfreport_validate(report)

  doc           <- report$document
  page_defaults <- doc$default_page
  # Fonts: the declared table plus anything an element asked for (#293).
  # A font may name a family per script slot, and `font_lang` tags a slot
  # with a language; both leave an unslotted, untagged document as it was.
  font_ctx       <- .font_render_ctx(
    doc$font_table, .collect_report_fonts(report),
    .check_font_lang(doc$font_lang %||% .opt("rtfreporter.font_lang")))
  doc_fonts      <- font_ctx$fonts
  font_index_map <- font_ctx$map
  primary_font   <- font_ctx$default
  writable_w    <- page_defaults$width_twips -
                   page_defaults$margin_left_twips -
                   page_defaults$margin_right_twips

  cmds     <- .load_rtf_commands()
  doc_cmd  <- cmds$document

  # Header/footer band distance from the page edge. When set explicitly (page
  # key `header_dist_in`/`footer_dist_in` or the matching option) that value is
  # used; otherwise it is derived as the full top/bottom margin so the
  # header/footer band sits at the margin boundary, rather than the RTF/Word
  # built-in default (720 twips) which can land outside the body.
  header_dist_twips <- page_defaults$header_dist_twips %||%
    max(0L, as.integer(page_defaults$margin_top_twips    %||% 1440L))
  footer_dist_twips <- page_defaults$footer_dist_twips %||%
    max(0L, as.integer(page_defaults$margin_bottom_twips %||% 1440L))

  total_pages     <- length(report$pages)
  doc_colors      <- .collect_report_colors(report)
  color_table_str <- .build_color_table_rtf(doc_colors)
  color_index_map <- .build_color_index_map(doc_colors)

  # The document's font size: the style sheet's Normal style, the page
  # settings and every header / footer group (below) take it.
  font_half_points <- as.integer(doc$default_format$font_size_half_points %||%
                                    .opt("rtfreporter.font_size_half_points"))
  fs_cmd           <- paste0("\\fs", font_half_points)

  lines <- c(
    .font_header_rtf(doc_cmd$rtf_header_open, font_index_map),
    .build_font_table_rtf(
      doc_fonts, attr(font_index_map, "charsets", exact = TRUE)[["east_asian"]]),
    color_table_str,
    .font_stylesheet_rtf(font_index_map, fs_cmd),
    .cmd_fmt(doc_cmd$page_settings_template, list(
      width_twips           = page_defaults$width_twips,
      height_twips          = page_defaults$height_twips,
      # Document-level \landscape only when the page is landscape; otherwise
      # omit it so portrait pages are not forced wide (the section-level
      # \lndscpsxn is already orientation-aware).
      orientation_cmd       = if (isTRUE(page_defaults$orientation == "landscape"))
                                "\\landscape" else "",
      margin_left_twips     = page_defaults$margin_left_twips,
      margin_right_twips    = page_defaults$margin_right_twips,
      margin_top_twips      = page_defaults$margin_top_twips,
      margin_bottom_twips   = page_defaults$margin_bottom_twips,
      header_dist_twips     = header_dist_twips,
      footer_dist_twips     = footer_dist_twips,
      font_size_half_points = doc$default_format$font_size_half_points
    ))
  )

  # Font-size command used inside {\header} / {\footer} groups.
  # RTF header/footer groups are independent scopes and do NOT inherit the
  # document-level \fs, so the viewer falls back to its built-in default
  # (typically \fs24 = 12 pt).  Prepending the same \fs here keeps the
  # font size consistent with the body text.
  # (font_half_points / fs_cmd: set above, with the style sheet)

  # Document-wide style defaults (row height, cell padding): the layer between
  # an element's own setting and the font-aware / resource baseline.  Resolved
  # highest-wins as: per-module value (applied inside each renderer; an
  # rtf_style() section already written into it) > the document's rtf_style()
  # shared level (`default_format` here, R/rtf_style.R) > `rtfreporter.*`
  # option > resource baseline.
  # `doc_row_height = NULL` means "keep the font-aware default".
  .res_defaults  <- .load_rtfreporter_defaults()
  doc_row_height <- doc$default_format$row_height_twips %||%
                      .opt("rtfreporter.row_height_twips")
  doc_pad_l <- doc$default_format$cell_padding_left_twips %||%
                 .opt("rtfreporter.cell_padding_left_twips") %||%
                 .res_defaults$default_cell_padding_left_twips %||% 0L
  doc_pad_r <- doc$default_format$cell_padding_right_twips %||%
                 .opt("rtfreporter.cell_padding_right_twips") %||%
                 .res_defaults$default_cell_padding_right_twips %||% 0L
  # Top / bottom (#125): the same chain; 0 writes nothing.
  doc_pad_t <- doc$default_format$cell_padding_top_twips %||%
                 .opt("rtfreporter.cell_padding_top_twips") %||%
                 .res_defaults$default_cell_padding_top_twips %||% 0L
  doc_pad_b <- doc$default_format$cell_padding_bottom_twips %||%
                 .opt("rtfreporter.cell_padding_bottom_twips") %||%
                 .res_defaults$default_cell_padding_bottom_twips %||% 0L
  doc_row_height <- if (is.null(doc_row_height)) NULL else as.integer(doc_row_height)
  doc_pad_l      <- as.integer(doc_pad_l)
  doc_pad_r      <- as.integer(doc_pad_r)
  doc_pad_t      <- as.integer(doc_pad_t)
  doc_pad_b      <- as.integer(doc_pad_b)

  # Document-wide cell-text markup default (per-table `markup` overrides it).
  doc_markup <- .resolve_markup(doc$default_format$markup %||%
                                  .opt("rtfreporter.markup") %||% "script")

  # How the page title / footnote blocks render: "text" (plain paragraphs) or
  # "table" (content-width single-column table).  Title defaults to text;
  # footnote keeps the table form.
  doc_title_format <- .resolve_text_block_format(
    doc$default_format$title_format %||% .opt("rtfreporter.title_format"), "text")
  doc_footnote_format <- .resolve_text_block_format(
    doc$default_format$footnote_format %||% .opt("rtfreporter.footnote_format"),
    "table")

  # Document-wide watermark; a section may override it (see the loop below).
  doc_watermark <- .normalize_watermark(doc$watermark)

  # Per-element widths (#291).  NULL keeps each block's established default,
  # which .resolve_block_width() spells as "content".
  doc_title_width <- .check_block_width(
    doc$default_format$title_width %||% .opt("rtfreporter.title_width"),
    "title_width")
  doc_footnote_width <- .check_block_width(
    doc$default_format$footnote_width %||% .opt("rtfreporter.footnote_width"),
    "footnote_width")

  # What drawing a page needs of the document, resolved once.
  page_ctx <- list(
    doc = doc, writable_w = writable_w, total_pages = total_pages,
    font_half_points = font_half_points, font_index_map = font_index_map,
    color_index_map = color_index_map, doc_row_height = doc_row_height,
    doc_pad_l = doc_pad_l, doc_pad_r = doc_pad_r, doc_markup = doc_markup,
    doc_pad_t = doc_pad_t, doc_pad_b = doc_pad_b,
    doc_title_format = doc_title_format, doc_footnote_format = doc_footnote_format,
    doc_title_width = doc_title_width, doc_footnote_width = doc_footnote_width)

  # Resolve sections (sorted, with from_page / to_page assigned).
  resolved_sections <- .resolve_sections(report)

  prev_header_hf <- NULL
  prev_footer_hf <- NULL

  .run_ctx$band_font <- primary_font
  .run_ctx$band_box <- list(h = page_defaults$height_twips,
                            mt = page_defaults$margin_top_twips,
                            mb = page_defaults$margin_bottom_twips,
                            hy = header_dist_twips, fy = footer_dist_twips)
  for (rs_idx in seq_along(resolved_sections)) {
    rs      <- resolved_sections[[rs_idx]]
    pg_from <- rs$from_page
    pg_to   <- rs$to_page
    .run_ctx$band_section <- c(pg_from, pg_to)

    # Resolve header/footer with inheritance from previous section.
    cur_header_hf <- .normalize_hf(rs$header)
    if (is.null(cur_header_hf)) cur_header_hf <- prev_header_hf
    prev_header_hf <- cur_header_hf

    cur_footer_hf <- .normalize_hf(rs$footer)
    if (is.null(cur_footer_hf)) cur_footer_hf <- prev_footer_hf
    prev_footer_hf <- cur_footer_hf

    # The watermark rides in the header group, so it is resolved per section:
    # a section that names one (including NA for "none") wins, otherwise the
    # document setting applies.  Scoping it to the section is what keeps
    # assemble_rtf() from leaking one deliverable's watermark into the next.
    cur_watermark <- if (isTRUE(rs$has_watermark)) {
      .normalize_watermark(rs$watermark)
    } else {
      doc_watermark
    }
    watermark_rtf <- .render_watermark_rtf(
      cur_watermark, page_defaults$width_twips, page_defaults$height_twips,
      default_font = primary_font)

    # Helper: emit `\sectd` + page settings + {\header} + {\footer} with
    # the page-number tokens resolved for `pg_for_hf`.  Used either:
    #   - once per rtf_section (header text is the same across sub-pages), or
    #   - once per sub-page when a STATIC `{PAGE}` token is used so that
    #     each rendered page can carry its own baked-in page number.
    emit_section_preamble <- function(pg_for_hf) {
      lines <<- c(lines, doc_cmd$section_defaults)
      # The page's values for the {<column>} tokens its bands name: a band
      # that names one is written for each page (`band_cols`, below).
      .run_ctx$page_values <- if (length(band_cols)) {
        .page_values_of(.page_segments(report$pages[[pg_for_hf]]), band_cols, pg_for_hf)
      }
      on.exit(.run_ctx$page_values <- NULL, add = TRUE)

      # Re-emit section-level page properties after \sectd.
      #
      # \sectd resets all section formatting to RTF built-in defaults, so we must
      # explicitly re-specify:
      #   \sbkpage      - force each section to start on a new page (required for
      #                   per-section headers to work; without it sections are
      #                   "continuous" and share the first section's header).
      #   \lndscpsxn    - landscape orientation (document-level \landscape only
      #                   applies to the first section in many RTF viewers).
      #   \pgwsxn / \pghsxn         - section page dimensions.
      #   \marglsxn / \margrsxn ... - section margins.
      pg     <- page_defaults
      is_lnd <- isTRUE(pg$orientation == "landscape")
      lnd_cmd <- if (is_lnd) "\\lndscpsxn" else ""
      lines <<- c(lines, paste0(
        "\\sbkpage", lnd_cmd,
        "\\pgwsxn",   pg$width_twips,
        "\\pghsxn",   pg$height_twips,
        "\\marglsxn", pg$margin_left_twips,
        "\\margrsxn", pg$margin_right_twips,
        "\\margtsxn", pg$margin_top_twips,
        "\\margbsxn", pg$margin_bottom_twips,
        # Re-assert the header/footer band distance per section (\sectd reset
        # it); these have no ...sxn variant and apply to the current section.
        "\\headery",  header_dist_twips,
        "\\footery",  footer_dist_twips
      ))

      n_wraps <- length(.run_ctx$band_wraps)
      header_rtf <- .render_header_footer(cur_header_hf, writable_w, is_footer = FALSE, band = TRUE,
                                          current_page = pg_for_hf, total_pages = total_pages,
                                          color_index_map = color_index_map,
                                          font_half_points = font_half_points,
                                          doc_row_height = doc_row_height,
                                          doc_pad_l = doc_pad_l, doc_pad_r = doc_pad_r,
                                          doc_markup = doc_markup,
          font_index_map = font_index_map,
          doc_pad_t = doc_pad_t, doc_pad_b = doc_pad_b)
      footer_rtf <- .render_header_footer(cur_footer_hf, writable_w, is_footer = TRUE, band = TRUE,
                                          current_page = pg_for_hf, total_pages = total_pages,
                                          color_index_map = color_index_map,
                                          font_half_points = font_half_points,
                                          doc_row_height = doc_row_height,
                                          doc_pad_l = doc_pad_l, doc_pad_r = doc_pad_r,
                                          doc_markup = doc_markup,
          font_index_map = font_index_map,
          doc_pad_t = doc_pad_t, doc_pad_b = doc_pad_b)

      # what the bands take of the page, for the message on a band line that
      # wraps (.band_wrap_message()): only when one of them may
      .run_ctx$band_geom <- list(
        header = .band_height(attr(header_rtf, "band_rows"), font_half_points),
        footer = .band_height(attr(footer_rtf, "band_rows"), font_half_points),
        wraps = .run_ctx$band_wraps[seq_len(length(.run_ctx$band_wraps) - n_wraps) + n_wraps])

      # The watermark shape lives in the header group so it repeats on every
      # page of the section.  It goes in even when there is no header text --
      # then the group carries the shape and an empty paragraph, nothing else.
      # (the document's font said at the band's start: a reader may not carry
      # \deff into a header or footer -- LibreOffice draws one in its own
      # default font -- so the band's text would not be the body's; a band's
      # own font still comes after, on its cells)
      band_f <- attr(font_index_map, "default_cmd", exact = TRUE) %||% ""
      if (!nzchar(band_f)) band_f <- "\\f0"
      if (length(header_rtf) > 0L || nzchar(watermark_rtf)) {
        lines <<- c(lines, .cmd_fmt(doc_cmd$header_wrapper,
                                    list(content = paste0(watermark_rtf, band_f, fs_cmd,
                                          paste(header_rtf, collapse = "")))))
      }
      if (length(footer_rtf) > 0L) {
        lines <<- c(lines, .cmd_fmt(doc_cmd$footer_wrapper,
                                    list(content = paste0(band_f, fs_cmd,
                                          paste(footer_rtf, collapse = "")))))
      }
    }

    # Decide whether each sub-page needs its own RTF section.  The
    # static `{PAGE}` token is baked into the header text at render
    # time, so a single `\header` per RTF section cannot carry distinct
    # numbers across multiple sub-pages.  When `{PAGE}` is used (in
    # either header or footer), we promote every sub-page boundary
    # from a `\page` break to a `\sect` break and re-emit the
    # section preamble with the correct baked-in number.
    # So is a page's value: a band naming a column a page of the section
    # was cut on ({PARAM}, R/page_values.R) is written for each page.
    sec_pages <- seq(pg_from, pg_to)
    sec_cols <- unique(unlist(lapply(report$pages[sec_pages], function(pg) {
      lapply(.page_segments(pg), function(s) names(.segment_values(s)))
    }), use.names = FALSE))
    band_cols <- unique(c(.hf_column_tokens(cur_header_hf, sec_cols),
                          .hf_column_tokens(cur_footer_hf, sec_cols)))
    needs_per_page_section <- .uses_static_page_token(cur_header_hf) ||
                              .uses_static_page_token(cur_footer_hf) ||
                              length(band_cols) > 0L

    if (!needs_per_page_section) {
      emit_section_preamble(pg_from)
    }
    for (sp_idx in seq_along(sec_pages)) {
      p_idx <- sec_pages[sp_idx]
      page  <- report$pages[[p_idx]]

      if (needs_per_page_section) {
        emit_section_preamble(p_idx)
      }

      # The page's segments, top to bottom (R/render_page.R): a page of one
      # and a page of several are drawn the same way.
      page_lines <- .render_page_segments(.page_segments(page), p_idx, page_ctx)
      .note_page_geom(p_idx, page_lines, font_half_points)
      lines <- c(lines, page_lines)

      # End-of-page break.  A table must be terminated before any paragraph-level
      # break or the document close, or strict readers absorb the break into the
      # table flow (#130).
      #   * Plain page break: `page_break` is the self-terminating wrapped form
      #     {\pard\fs2\par}\page{\pard\fs2\par} -- a bare \page is dropped by Word
      #     when not flanked by real paragraphs (#138), and its leading empty
      #     paragraph already closes the table, so no separate \pard is needed.
      #   * Section break (\sect + \sectd\sbkpage starts a new page on its own)
      #     and the document close still terminate the table with \pard.
      # When per-page sections are in effect, ALL sub-page boundaries become
      # section breaks so the next sub-page can re-emit its header with a fresh
      # `{PAGE}` value.
      is_last_in_section <- (sp_idx == length(sec_pages))
      is_last_section    <- (rs_idx == length(resolved_sections))
      if (!is_last_in_section) {
        if (needs_per_page_section) {
          lines <- c(lines, doc_cmd$table_end, doc_cmd$section_break)
        } else {
          lines <- c(lines, doc_cmd$page_break)
        }
      } else if (!is_last_section) {
        lines <- c(lines, doc_cmd$table_end, doc_cmd$section_break)
      } else {
        # Last page of the document: terminate the final table before close.
        lines <- c(lines, doc_cmd$table_end)
      }
    }
  }

  lines <- c(lines, doc_cmd$document_close)
  writeLines(lines, con = file_path, useBytes = TRUE)
  .band_wrap_message()
  invisible(file_path)
}

# -- A page band line that wraps (#1207) ---------------------------------------
#
# Rows a page are a count (`max_rows`), not a height, and nothing is measured
# (rtf_layout()).  A header / footer line longer than its cell wraps, so the
# band takes more lines than one, and the body, which Word and LibreOffice
# move off a band that is taller than its margin, has less room.  A page whose
# rows (as its RTF sets them) no longer fit may push its last rows onto an
# extra, unnumbered page.  The room and the rows are worked out from what the
# RTF says (page size, margins, band distances, \trrh, font sizes); the line
# counts and heights are estimates (text_width_in(), a line's height from the
# font's own spacing, .line_factor()), so the message says "may".  Pages are still cut as before.

# While a band is written: the lines a cell's text may take, and a note of it
# when it is more than one.  The width of the text is an estimate
# (text_width_in(), the band's font).
.note_band_wrap <- function(txt, width, font, fs, is_footer, row_idx) {
  if (is.null(.run_ctx$band_wraps)) return(1L)  # outside a render
  plain <- gsub("\\\\[a-z]+-?[0-9]* ?", "", txt)
  plain <- gsub("[{}]", "", plain)
  w <- text_width_in(plain, font %||% .run_ctx$band_font, fs) * 1440
  n <- max(1L, as.integer(ceiling(w / max(1, width))))
  if (n > 1L) {
    .run_ctx$band_wraps[[length(.run_ctx$band_wraps) + 1L]] <- list(
      band = if (is_footer) "footer" else "header", row = row_idx, lines = n,
      pages = .run_ctx$band_section)
  }
  n
}

# The height of a line of text of `fs` half-points: the font's own line
# spacing times its size.  Read from the metrics of the fonts the usual three
# are metric-compatible with (ascent + descent + line gap of Liberation Mono,
# Serif and Sans, in em): Courier New 1.1328, Times New Roman 1.1499, Arial
# 1.1499, rounded up to 1.133 and 1.15.  Any other font is taken as 1.15, which
# is not below these: near the limit a message too many does less harm than
# one too few.  For a Japanese font (MS Mincho, MS Gothic) 1.15 is a guess,
# not read from the font, and so is a line in an East Asian slot of any font.
.line_factor <- function(font) {
  switch(.font_key(font %||% .run_ctx$band_font),
         courier_new = 1.133, times_new_roman = 1.15, arial = 1.15, 1.15)
}
.line_twips <- function(fs, font = NULL) as.numeric(fs) * 10 * .line_factor(font)

# A table row of \trrh `rh` (at least; negative: exactly) holding `n` lines of
# text, `pad` twips of padding above and below.
.row_twips <- function(rh, n, fs, pad = 0, font = NULL) {
  text <- n * .line_twips(fs, font) + pad
  if (is.na(rh) || rh == 0L) text else if (rh < 0L) abs(rh) else max(rh, text)
}

# The widest top and bottom border a row draws (\clbrdrt / \clbrdrb with its
# \brdrw, twips), 0 for none.
.row_borders_twips <- function(row) {
  w <- function(side) {
    m <- regmatches(row, gregexpr(paste0("\\\\", side, "\\\\brdr[a-z]+\\\\brdrw[0-9]+"),
                                  row, perl = TRUE))[[1L]]
    if (length(m)) max(as.numeric(sub("^.*brdrw", "", m))) else 0
  }
  c(top = w("clbrdrt"), bottom = w("clbrdrb"))
}

# What a page's RTF takes of the page's height, from the rows and paragraphs it
# says (\trrh, the font size, \sb / \sa, \line), and the height of its commonest
# row.  NULL when the page holds a picture (nothing is measured there).
.page_content_twips <- function(lines, fs) {
  txt <- paste(lines, collapse = "\n")
  if (grepl("\\pict", txt, fixed = TRUE)) return(NULL)
  txt <- gsub("{\\pard\\fs2\\par\\page\\pard\\fs2\\par}", "", txt, fixed = TRUE)
  last_int <- function(re, x, default) {
    m <- regmatches(x, gregexpr(re, x, perl = TRUE))[[1L]]
    if (length(m)) as.numeric(sub("^\\D*", "", m[length(m)])) else default
  }
  n_of <- function(re, x) {
    m <- gregexpr(re, x, perl = TRUE)[[1L]]
    if (m[1L] < 0L) 0L else length(m)
  }
  chunks <- strsplit(paste0(txt, "\n"), "\\row", fixed = TRUE)[[1L]]
  total <- 0
  rows <- numeric(0)
  prev_b <- NA_real_  # the bottom border of the row above, in the same table
  for (ch in chunks) {
    at <- gregexpr("\\trowd", ch, fixed = TRUE)[[1L]]
    pre <- if (at[1L] > 0L) substr(ch, 1L, at[length(at)] - 1L) else ch
    row <- if (at[1L] > 0L) substr(ch, at[length(at)], nchar(ch)) else NULL
    pieces <- strsplit(pre, "\\\\par(?![a-z])", perl = TRUE)[[1L]]
    npar <- n_of("\\\\par(?![a-z])", pre)
    for (pc in pieces[seq_len(min(npar, length(pieces)))]) {
      lh <- .line_twips(last_int("\\\\fs\\d+", pc, fs))
      total <- total + (1 + n_of("\\\\line(?![a-z])", pc)) * lh +
        last_int("\\\\sb\\d+", pc, 0) + last_int("\\\\sa\\d+", pc, 0)
    }
    # a paragraph between two rows ends the table: its last border is drawn
    if (npar > 0L && !is.na(prev_b)) {
      total <- total + prev_b
      prev_b <- NA_real_
    }
    if (!is.null(row)) {
      # the lines a table draws: a border between two rows once (the wider),
      # the first row's top and the last row's bottom
      bd <- .row_borders_twips(row)
      total <- total + if (is.na(prev_b)) bd[["top"]] else max(prev_b, bd[["top"]])
      prev_b <- bd[["bottom"]]
      rh <- last_int("\\\\trrh-?\\d+", sub("^[^\\\\]*", "", row), NA)
      rh <- if (grepl("\\trrh-", row, fixed = TRUE)) -abs(rh) else rh
      n <- 1L + n_of("\\\\line(?![a-z])", row) + n_of("\\\\par(?![a-z])", row)
      pad <- last_int("\\\\clpadt\\d+", row, 0) + last_int("\\\\clpadb\\d+", row, 0)
      h <- .row_twips(rh, n, last_int("\\\\fs\\d+", row, fs), pad)
      total <- total + h
      rows <- c(rows, h)
    }
  }
  if (!is.na(prev_b)) total <- total + prev_b
  row_h <- if (length(rows)) as.numeric(names(which.max(table(rows)))) else NA_real_
  list(height = total, row = row_h)
}

# The room a page's body has: the page less what the margins, and a band that
# is taller than its margin, take (Word and LibreOffice grow a band up from its
# distance to the page edge and move the body off it).
.page_room_twips <- function(box, header_h, footer_h) {
  top <- if (header_h > 0) max(box$mt, box$hy + header_h) else box$mt
  bot <- if (footer_h > 0) max(box$mb, box$fy + footer_h) else box$mb
  box$h - top - bot
}

# After a page's RTF is made: what it takes, against what the page has with
# the band lines as they wrap and as one line each.
.note_page_geom <- function(p_idx, lines, fs) {
  g <- .run_ctx$band_geom
  if (is.null(g) || is.null(.run_ctx$band_box)) return(invisible(NULL))
  m <- .page_content_twips(lines, fs)
  if (is.null(m) || !length(g$wraps)) return(invisible(NULL))
  box <- .run_ctx$band_box
  .run_ctx$band_pages[[as.character(p_idx)]] <- list(
    content = m$height, row = m$row,
    room = .page_room_twips(box, g$header["wrapped"], g$footer["wrapped"]),
    room_plain = .page_room_twips(box, g$header["plain"], g$footer["plain"]),
    wraps = g$wraps)
  invisible(NULL)
}

# A band's height as it wraps and as one line a row, from what
# .render_header_footer() noted of its rows: the rows (at least their \trrh),
# the lines their borders draw, and the empty paragraph that has to follow the
# band's table (the band group ends with the table), one line of the band
# group's font size.
.band_height <- function(band_rows, fs) {
  if (!length(band_rows)) return(c(wrapped = 0, plain = 0))
  top <- vapply(band_rows, `[[`, 0, "top")
  bot <- vapply(band_rows, `[[`, 0, "bottom")
  lines <- top[1L] + bot[length(bot)] + sum(pmax(bot[-length(bot)], top[-1L]))
  tail_par <- .line_twips(fs)
  c(wrapped = sum(vapply(band_rows, `[[`, 0, "wrapped")) + lines + tail_par,
    plain = sum(vapply(band_rows, `[[`, 0, "plain")) + lines + tail_par)
}

# After the render: one message for the pages that the band lines that wrap
# make too tall, with by how many rows to lower max_rows.  A page is told of
# when its content takes more than its body has with the bands as they wrap,
# and not more than it has with one line a row (a page too tall without the
# wrap is no band's doing).  The number is the rows of the page's commonest
# height that the excess takes, so with that many rows fewer the page fits.
.band_wrap_message <- function() {
  pages <- .run_ctx$band_pages
  if (!length(pages)) return(invisible(NULL))
  said <- list()
  for (nm in names(pages)) {
    pg <- pages[[nm]]
    over <- pg$content - pg$room
    if (!(over > 0) || pg$content > pg$room_plain || !is.finite(pg$row) ||
        pg$row <= 0) next
    by <- as.integer(ceiling(over / pg$row))
    what <- paste(vapply(pg$wraps, function(w) {
      sprintf("the page %s's line %d may take %d lines", w$band, w$row, w$lines)
    }, character(1L)), collapse = ", ")
    key <- paste(what, by, sep = "\r")
    said[[key]] <- list(what = what, by = by,
                        pages = c(said[[key]]$pages, as.integer(nm)))
  }
  if (!length(said)) return(invisible(NULL))
  out <- vapply(said, function(s) {
    sprintf("  %s; page%s %s: lower `max_rows` by %d", s$what,
            if (length(s$pages) > 1L) "s" else "", .page_list_text(sort(s$pages)), s$by)
  }, character(1L))
  message(paste(c(
    "A header / footer line may be longer than its cell, so it wraps, and the page may then be too tall for its rows: it spills its last rows onto an extra, unnumbered page (the widths and line heights are estimates):",
    unname(out)), collapse = "\n"))
  invisible(NULL)
}

# "1, 2, 5-9": page numbers, runs joined
.page_list_text <- function(p) {
  runs <- split(p, cumsum(c(1L, diff(p) != 1L)))
  paste(vapply(runs, function(r) if (length(r) > 2L) paste0(r[1L], "-", r[length(r)])
                                 else paste(r, collapse = ", "), character(1L)),
        collapse = ", ")
}
