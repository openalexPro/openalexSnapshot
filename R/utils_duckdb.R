# utils_duckdb ---
# Internal helpers for the pure-R/DuckDB backend. Connections, SQL literals,
# DOI and OpenAlex id normalisation come from openalexEcosystemCore (eco_*).
#
# openalexSnapshot deliberately takes no openalexPro dependency: it is the
# offline half of the ecosystem and must not pull in httr2/curl/jqr.

# -- connections ------------------------------------------------------------

#' Normalise a path to forward slashes (DuckDB wants them on all platforms)
#' @noRd
.oas_fwd <- function(x) gsub("\\", "/", x, fixed = TRUE)

# -- identifiers ------------------------------------------------------------

#' OpenAlex IDs to the internal URL form
#'
#' The snapshot and its indexes store URL ids, so they are matched in that
#' form; everything returned or written is bare (STANDARD I1). `openalex:W…` is
#' accepted.
#' @return Character vector, `NA` where `x` is not an OpenAlex ID.
#' @noRd
.oas_url_id <- function(x) {
  eco_oa_id(x, "url")
}

#' Numeric part of an OpenAlex ID
#' @noRd
.oas_id_numeric <- function(ids) {
  as.numeric(sub(".*?(\\d+)$", "\\1", ids))
}

#' Wrap a query so every OpenAlex entity id in its result is bare (I1)
#'
#' The snapshot stores URL-form ids. This rewrites them at the output
#' boundary, for every column that can hold one: plain strings (`id`), JSON
#' text (`referenced_works` in some conversions) and nested lists/structs
#' (`authorships[].author.id`, `ids.openalex`, ...). Nested columns go through
#' `to_json()`, the same quoted-string replacement openalexPro applies, and a
#' cast back to their own type. Columns without a string in them are passed
#' through untouched.
#'
#' @param con DuckDB connection.
#' @param query A `SELECT` statement.
#' @return A `SELECT` statement with the same columns.
#' @noRd
.oas_bare_ids_sql <- function(con, query) {
  cols <- DBI::dbGetQuery(con, paste0("DESCRIBE ", query))
  pat <- "'(^|\")https?://openalex\\.org/([A-Za-z][0-9]+)(\"|$)', '\\1\\2\\3', 'gi'"
  q <- sprintf('"%s"', gsub('"', '""', cols$column_name, fixed = TRUE))
  ty <- cols$column_type
  expr <- ifelse(
    ty == "VARCHAR",
    sprintf("regexp_replace(%s, %s)", q, pat),
    ifelse(
      grepl("VARCHAR|JSON", ty),
      sprintf(
        "CAST(CAST(regexp_replace(CAST(to_json(%s) AS VARCHAR), %s) AS JSON) AS %s)",
        q,
        pat,
        ty
      ),
      q
    )
  )
  paste0(
    "SELECT ",
    paste(expr, "AS", q, collapse = ", "),
    " FROM (",
    query,
    ")"
  )
}

# -- DOIs -------------------------------------------------------------------

#' Does a string look like a DOI?
#' @noRd
.oas_is_doi <- function(x) {
  grepl("^10\\.[0-9]{4,9}/", eco_normalize_doi(x))
}

# -- corpus layout ----------------------------------------------------------

#' Resolve a snapshot path to its parquet root
#'
#' Accepts either a `root_dir` containing a `parquet/` subdirectory, or the
#' parquet directory itself. The `openalex_snapshot` symlink in the ecosystem
#' workspace points at the parquet level, so both must work.
#'
#' When the path does not exist this returns `<path>/parquet` unchanged rather
#' than erroring, preserving the historical `file.path(root_dir, "parquet")`
#' behaviour. Path derivation and existence checking are separate concerns: the
#' corpus read that follows will report a missing directory with better
#' context. Pass `must_exist = TRUE` to check here instead.
#'
#' @param path Character scalar.
#' @param must_exist Error if the path does not resolve to a real directory.
#' @return Path to the parquet root.
#' @noRd
.oas_parquet_root <- function(path, must_exist = FALSE) {
  if (is.null(path)) {
    stop("A snapshot path is required.", call. = FALSE)
  }
  nested <- file.path(path, "parquet")
  if (dir.exists(nested)) {
    return(normalizePath(nested))
  }
  if (dir.exists(path)) {
    return(normalizePath(path))
  }
  if (isTRUE(must_exist)) {
    stop("Snapshot path does not exist: ", path, call. = FALSE)
  }
  nested
}

#' List the parquet files of a corpus directory
#' @noRd
.oas_corpus_files <- function(corpus_dir) {
  f <- list.files(
    corpus_dir,
    pattern = "\\.parquet$",
    recursive = TRUE,
    full.names = TRUE
  )
  if (length(f) == 0L) {
    stop("No parquet files found under: ", corpus_dir, call. = FALSE)
  }
  sort(f)
}

#' Group files into batches of at most `batch_bytes`
#'
#' The corpus is extremely skewed - one `updated_date=` partition can hold half
#' the works while hundreds hold megabytes - so batching by directory produces
#' wildly uneven work. Batch by byte budget over the flat file list instead.
#'
#' @param files Character vector of file paths.
#' @param batch_bytes Target maximum bytes per batch.
#' @return A list of character vectors.
#' @noRd
.oas_plan_batches <- function(files, batch_bytes = 8e9) {
  sizes <- file.info(files)$size
  sizes[is.na(sizes)] <- 0
  batches <- list()
  cur <- character(0)
  cur_bytes <- 0
  for (i in seq_along(files)) {
    if (length(cur) > 0L && cur_bytes + sizes[i] > batch_bytes) {
      batches[[length(batches) + 1L]] <- cur
      cur <- character(0)
      cur_bytes <- 0
    }
    cur <- c(cur, files[i])
    cur_bytes <- cur_bytes + sizes[i]
  }
  if (length(cur) > 0L) {
    batches[[length(batches) + 1L]] <- cur
  }
  batches
}

# -- block sizing -----------------------------------------------------------

#' Derive a block width from the actual id range of a corpus
#'
#' A fixed width cannot serve every entity, because id ranges differ by orders
#' of magnitude. Works ids span nearly the whole 0-7.1e9 range, so a width of
#' 1e7 yields 351 useful blocks. Author ids cluster in 5.0-5.1e9, where the
#' same width yields **14** blocks for 113 million rows -- partitions of ~8M
#' rows that prune almost nothing.
#'
#' Sampling the extremes and dividing by a target block count adapts to both.
#' The result is approximate: ids are not uniformly distributed within their
#' range, so the realised block count differs from the target, and empty blocks
#' are simply never created.
#'
#' @param files Corpus parquet files.
#' @param target Desired number of blocks.
#' @return A numeric block width, at least 1e4.
#' @noRd
.oas_derive_block_size <- function(files, target = 300L) {
  probe <- unique(c(utils::head(files, 3L), utils::tail(files, 3L)))
  con <- eco_con()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  r <- DBI::dbGetQuery(
    con,
    paste0(
      "SELECT min(n) AS lo, max(n) AS hi FROM (SELECT TRY_CAST(",
      "regexp_extract(id, '([0-9]+)$', 1) AS UBIGINT) AS n FROM read_parquet(",
      eco_sql_list(probe, paths = TRUE),
      ", hive_partitioning = false)) WHERE n IS NOT NULL"
    )
  )
  span <- as.numeric(r$hi[[1L]]) - as.numeric(r$lo[[1L]])
  if (!is.finite(span) || span <= 0) {
    return(1e7)
  }
  max(1e4, signif(span / target, 2))
}

# -- disk space -------------------------------------------------------------

#' Free bytes on the filesystem holding `path`
#'
#' Uses `df`, so it returns `NA` on platforms without it rather than guessing.
#' Callers must treat `NA` as "unknown" and not block on it.
#' @noRd
.oas_free_bytes <- function(path) {
  while (!dir.exists(path) && dirname(path) != path) {
    path <- dirname(path)
  }
  out <- tryCatch(
    suppressWarnings(system2(
      "df",
      c("-Pk", shQuote(path)),
      stdout = TRUE,
      stderr = FALSE
    )),
    error = function(e) NULL
  )
  if (length(out) < 2L) {
    return(NA_real_)
  }
  f <- suppressWarnings(as.numeric(strsplit(trimws(out[[2L]]), "\\s+")[[1L]][
    4L
  ]))
  if (is.na(f)) NA_real_ else f * 1024
}

#' Default Stage-1 work directory for an index build
#'
#' Under [tempdir()], named after the index *and* a hash of the normalised
#' corpus path. Named after the index alone, the "batch done" markers left by a
#' failed build were reused by a later build of a different corpus with the
#' same dataset name, which then skipped those batches. The same corpus still
#' maps to the same directory, so re-running a build resumes it.
#'
#' @param corpus_dir Normalised corpus directory.
#' @param suffix Index suffix, e.g. `"_id_idx"`.
#' @noRd
.oas_default_temp_dir <- function(corpus_dir, suffix) {
  file.path(
    tempdir(),
    paste0(
      basename(corpus_dir),
      suffix,
      "_tmp_",
      substr(rlang::hash(corpus_dir), 1L, 12L)
    )
  )
}

#' Refuse to start a build that cannot fit
#'
#' The default `temp_dir` is on local disk, which is typically far smaller than
#' the volume holding the snapshot. Failing here beats failing with ENOSPC an
#' hour into a build.
#'
#' @param temp_dir Where shards and spill will go.
#' @param need_bytes Estimated peak requirement.
#' @param what Label for the message.
#' @noRd
.oas_check_space <- function(temp_dir, need_bytes, what = "index") {
  free <- .oas_free_bytes(temp_dir)
  if (is.na(free)) {
    return(invisible(NULL))
  } # unknown: do not block
  gb <- function(x) round(x / 1024^3, 1)
  if (free < need_bytes) {
    stop(
      sprintf(
        paste0(
          "Not enough space for the %s under %s: %.1f GB free, ",
          "an estimated %.1f GB needed.\n",
          "Pass temp_dir = to a disk with more room. Prefer a fast local ",
          "disk that is NOT the one holding the corpus -- spill competing ",
          "with corpus reads is itself a large slowdown."
        ),
        what,
        temp_dir,
        gb(free),
        gb(need_bytes)
      ),
      call. = FALSE
    )
  }
  if (free < need_bytes * 1.5) {
    warning(
      sprintf(
        "Only %.1f GB free under %s for the %s (estimated need %.1f GB).",
        gb(free),
        temp_dir,
        what,
        gb(need_bytes)
      ),
      call. = FALSE
    )
  }
  invisible(NULL)
}

# -- referenced_works encoding ----------------------------------------------

#' Determine how `referenced_works` is encoded, and how to unnest it
#'
#' The official OpenAlex parquet stores `referenced_works` as a native
#' `VARCHAR[]`; the legacy JSON-converted corpus stores it as a `VARCHAR`
#' holding a JSON array. Both must work.
#'
#' The sniff has to happen in R. A SQL `CASE WHEN typeof(...)` will not bind,
#' because both branches of the expression must yield the same type and the
#' native-list branch is invalid when the column is `VARCHAR`.
#'
#' @param con A DuckDB connection.
#' @param files Character vector of corpus files; the first and last are
#'   sniffed and must agree (a partially refreshed corpus could be mixed).
#' @param alias Table alias to qualify the column with.
#' @return List with `expr` (SQL yielding `VARCHAR[]`) and `enc`.
#' @noRd
#' Make DuckDB's `json` extension available on this connection
#'
#' Called only when the corpus stores `referenced_works` as JSON text, which
#' is the one thing here that needs the extension -- a native-list corpus
#' needs nothing.
#'
#' DuckDB can autoload extensions on demand, but autoinstall is not always
#' enabled and the download needs network access, so on a CI runner the first
#' `json_extract_string()` fails with "Extension Autoloading Error ... not
#' found". An explicit `INSTALL` does work there. Installing an extension that
#' is already present is a cheap no-op, so this is safe to call per
#' connection.
#'
#' @param con A DuckDB connection.
#' @return `TRUE`, invisibly; errors with an actionable message otherwise.
#' @noRd
.oas_ensure_json <- function(con) {
  status <- tryCatch(
    {
      DBI::dbExecute(con, "INSTALL json")
      DBI::dbExecute(con, "LOAD json")
      TRUE
    },
    error = function(e) conditionMessage(e)
  )
  if (!isTRUE(status)) {
    stop(
      "This corpus stores `referenced_works` as JSON text, which needs ",
      "DuckDB's `json` extension. It could not be loaded:\n  ",
      sub("\n.*", "", status),
      "\n\n",
      "Install it once on this machine, in any R session with network ",
      "access:\n",
      "  con <- DBI::dbConnect(duckdb::duckdb())\n",
      "  DBI::dbExecute(con, \"INSTALL json\")\n\n",
      "A corpus whose `referenced_works` is a native list needs no ",
      "extension at all.",
      call. = FALSE
    )
  }
  invisible(TRUE)
}

.oas_refs_expr <- function(con, files, alias = "w") {
  probe <- unique(c(files[1L], files[length(files)]))
  encs <- vapply(
    probe,
    function(f) {
      ty <- DBI::dbGetQuery(
        con,
        paste0(
          "SELECT column_type FROM (DESCRIBE SELECT referenced_works FROM read_parquet(",
          eco_sql_str(.oas_fwd(f)),
          ") LIMIT 0)"
        )
      )$column_type[[1L]]
      if (grepl("\\[\\]$", ty)) {
        "native_list"
      } else if (toupper(ty) %in% c("VARCHAR", "JSON")) {
        "json_varchar"
      } else {
        stop("Unsupported referenced_works column type: ", ty, call. = FALSE)
      }
    },
    character(1)
  )

  if (length(unique(encs)) > 1L) {
    stop(
      "referenced_works is encoded inconsistently across the corpus (",
      paste(unique(encs), collapse = " and "),
      "). Rebuild or refresh the corpus so one encoding is used throughout.",
      call. = FALSE
    )
  }

  enc <- unname(encs[[1L]])
  expr <- if (enc == "native_list") {
    paste0(alias, ".referenced_works")
  } else {
    .oas_ensure_json(con)
    paste0("json_extract_string(", alias, ".referenced_works, '$[*]')")
  }
  list(expr = expr, enc = enc)
}

# -- index metadata ---------------------------------------------------------

#' Write the one-row metadata sidecar for an index
#'
#' Written *last* by a builder: its presence is what marks the index complete.
#' @noRd
.oas_write_index_meta <- function(path, meta) {
  arrow::write_parquet(
    as.data.frame(meta),
    file.path(path, "_index_meta.parquet")
  )
  invisible(file.path(path, "_index_meta.parquet"))
}

#' Read an index metadata sidecar
#'
#' `mmap = FALSE` is load-bearing on Windows: arrow memory-maps by default and
#' holds the mapping, so a later rewrite of the same sidecar -- rebuilding an
#' index in a session that has already queried it -- fails with
#' `[Windows error 1224] ... a file with a user-mapped section open`.
#' @noRd
.oas_read_index_meta <- function(path) {
  f <- file.path(path, "_index_meta.parquet")
  if (!file.exists(f)) {
    return(NULL)
  }
  as.data.frame(arrow::read_parquet(f, mmap = FALSE))
}

#' Assert that an index exists and is complete
#'
#' Distinguishes "absent" from "present but incomplete" - the latter means an
#' interrupted build, and the message says so.
#' @noRd
.oas_require_index <- function(
  path,
  kind,
  builder,
  hint_arg = "root_dir",
  hint_val = NULL
) {
  cls <- c(
    paste0("openalexSnapshot_missing_", kind, "_index"),
    "openalexSnapshot_missing_index"
  )
  call_hint <- sprintf(
    "%s(%s = \"%s\")",
    builder,
    hint_arg,
    hint_val %||% "<snapshot>"
  )

  if (kind %in% c("citation", "id")) {
    if (!dir.exists(path)) {
      rlang::abort(
        c(
          x = sprintf("No %s index at %s.", kind, path),
          i = sprintf("Build it with %s.", call_hint)
        ),
        class = cls,
        index_path = path,
        builder = builder
      )
    }
    if (!file.exists(file.path(path, "_index_meta.parquet"))) {
      rlang::abort(
        c(
          x = sprintf("The %s index at %s appears incomplete.", kind, path),
          i = "_index_meta.parquet is missing, which means an interrupted build.",
          i = sprintf("Re-run %s with overwrite = TRUE.", builder)
        ),
        class = c("openalexSnapshot_incomplete_index", cls),
        index_path = path,
        builder = builder
      )
    }
  } else if (!file.exists(path)) {
    rlang::abort(
      c(
        x = sprintf("No %s index at %s.", kind, path),
        i = sprintf("Build it with %s.", call_hint)
      ),
      class = cls,
      index_path = path,
      builder = builder
    )
  }
  invisible(path)
}

# -- backend selection ------------------------------------------------------

#' Resolve the `backend` argument
#'
#' The compiled Rust backend was removed in 0.1.0. The argument is retained so
#' that existing calls passing `backend = "rust"` get an explanatory error
#' rather than an opaque "unused argument", and so `backend = "r"` keeps
#' working unchanged.
#' @noRd
.oas_backend <- function(backend = c("auto", "r", "rust")) {
  backend <- match.arg(backend)
  if (backend == "rust") {
    stop(
      "backend = \"rust\" was removed in openalexSnapshot 0.1.0.\n",
      "The package is now pure R: there is no compiled code and no Rust ",
      "toolchain is required to install it. The R implementation is also the ",
      "better one -- it writes a sorted index, which lets lookup_by_id() prune ",
      "row groups instead of scanning the whole file, and it supports ",
      "`columns` and `add_columns`.\n",
      "Drop the argument, or pass backend = \"r\".",
      call. = FALSE
    )
  }
  "r"
}

#' Release of a snapshot dataset: its newest `updated_date=` partition
#'
#' Deterministic, unlike the index build time, and it names the state of the
#' data. `NULL` when the folder has no such partitions.
#' @noRd
.oas_snapshot_release <- function(corpus_dir) {
  d <- list.dirs(corpus_dir, full.names = FALSE, recursive = FALSE)
  d <- sub("^updated_date=", "", grepv("^updated_date=", d))
  if (length(d)) max(d)
}

#' Write `_dataset.json` for a works extract (STANDARD D1, T2)
#'
#' Only works extracts are corpora; extracts of other entities get none.
#' @noRd
.oas_write_dataset_json <- function(output, index_file) {
  if (
    !dir.exists(output) || sub("_id_idx$", "", basename(index_file)) != "works"
  ) {
    return(invisible(NULL))
  }
  meta <- .oas_read_index_meta(index_file)
  release <- if (!is.null(meta$corpus_dir)) {
    .oas_snapshot_release(meta$corpus_dir[[1L]])
  }
  openalexEcosystemCore::write_dataset_json(
    output,
    "openalexSnapshot",
    utils::packageVersion("openalexSnapshot"),
    "snapshot",
    id_format = "<id>",
    partition_keys = "query",
    derived_from = list(c(
      list(source = "openalex-snapshot"),
      if (!is.null(release)) list(release = release)
    ))
  )
}

#' The partition folder of an extract (STANDARD L2)
#' @noRd
.oas_query_dir <- function(output, name) {
  file.path(output, paste0("query=", name))
}

#' Write `_query.json` of an extract (STANDARD Q1)
#'
#' Records what was looked up, so the extract can be repeated: the index, the
#' snapshot release, the ids, and the projection.
#' @noRd
.oas_write_query_json <- function(
  output,
  name,
  index_file,
  ids,
  columns,
  add_columns
) {
  dir <- .oas_query_dir(output, name)
  if (!dir.exists(dir)) {
    return(invisible(NULL))
  }
  meta <- .oas_read_index_meta(index_file)
  release <- if (!is.null(meta$corpus_dir)) {
    .oas_snapshot_release(meta$corpus_dir[[1L]])
  }
  openalexEcosystemCore::eco_write_query_json(
    list(
      source = "openalex-snapshot",
      release = release,
      index = normalizePath(index_file, winslash = "/", mustWork = FALSE),
      ids = I(unique(as.character(ids))),
      columns = if (!is.null(columns)) I(columns),
      add_columns = add_columns
    ),
    dir,
    package = "openalexSnapshot"
  )
}
