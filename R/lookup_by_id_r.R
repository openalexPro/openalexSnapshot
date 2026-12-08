# lookup_by_id_r ---
# Pure-R/DuckDB implementation behind lookup_by_id(backend = "r").
#
# Recovered from openalexPro 70539a0:R/lookup_by_id.R (.lookup_one_index).
# Changes from that version:
#   * `columns` - project a subset of columns instead of always SELECT *.
#     Reading 2 of 51 columns from a corpus of deeply nested structs is the
#     difference between seconds and minutes; the Rust path cannot do this.
#   * `add_columns` - inject constant columns, emitted as single-quoted SQL
#     string literals to match openalexPro::pro_request_parquet(). That is what
#     lets openalexSnowball run one shared node-assembly step across the API
#     and snapshot paths.

#' Look up records by ID in pure R
#'
#' @inheritParams lookup_by_id
#' @return A data frame, or invisibly `output` when writing to disk.
#' @noRd
.oas_lookup_one_index <- function(
  index_file,
  ids,
  columns = NULL,
  add_columns = NULL,
  workers = NULL,
  memory_limit = NULL,
  temp_dir = NULL,
  output = NULL,
  verbose = TRUE
) {
  index_file <- normalizePath(index_file, mustWork = FALSE)
  .oas_require_index(index_file, "id", "build_corpus_index")
  snapshot_path <- dirname(index_file)
  meta <- .oas_read_index_meta(index_file)

  if (!is.null(output) && dir.exists(output)) {
    stop("Output directory already exists: ", output, call. = FALSE)
  }

  ids <- .oas_url_id(ids)
  ids <- unique(ids[!is.na(ids)]) # non-ids cannot match anything
  # The index holds the corpus' own id form: URLs for the snapshot, bare for
  # a corpus written under standard 0.2. Match both.
  keys <- c(ids, eco_oa_id(ids))
  if (isTRUE(verbose)) {
    message("Looking up ", length(ids), " ids ...")
  }

  # Build the partition file list in R rather than globbing the whole index.
  # Globbing opens every partition footer, which is exactly the cost the
  # partitioned layout exists to avoid: the old single-file index carried 3,992
  # row groups and cost 0.192 s just to parse before reading anything.
  block_size <- if (is.null(meta)) 1e7 else as.numeric(meta$block_size[[1L]])
  blocks <- unique(floor(.oas_id_numeric(ids) / block_size))
  parts <- file.path(
    index_file,
    sprintf("id_block=%d", blocks),
    "part-0.parquet"
  )
  parts <- parts[file.exists(parts)]
  if (length(parts) == 0L) {
    if (isTRUE(verbose)) {
      message("No matching records found in index")
    }
    if (!is.null(output)) {
      return(invisible(output))
    }
    return(data.frame())
  }

  matches <- arrow::open_dataset(parts, format = "parquet") |>
    dplyr::filter(.data$id %in% keys) |>
    dplyr::collect()

  if (is.null(matches) || nrow(matches) == 0L) {
    if (isTRUE(verbose)) {
      message("No matching records found in index")
    }
    if (!is.null(output)) {
      return(invisible(output))
    }
    return(data.frame())
  }
  # One record per id. If the index holds an id in several source files
  # (e.g. a work present in more than one updated_date=... partition), keep
  # the one from the latest partition: ISO dates sort as strings.
  matches <- matches[order(matches$parquet_file, decreasing = TRUE), ]
  dup <- duplicated(matches$id)
  if (any(dup)) {
    if (isTRUE(verbose)) {
      message("Dropping ", sum(dup), " duplicate index entries (kept latest)")
    }
    matches <- matches[!dup, ]
  }
  if (isTRUE(verbose)) {
    message("Found ", nrow(matches), " matching records in index")
  }

  # SELECT list: projection + constant columns --------------------------------
  # `file_row_number = true` adds a synthetic column that `*` would pick up.
  # It is an index artefact: the in-memory path stripped it afterwards, but
  # the COPY path wrote it into the parquet, so `output=` and the returned
  # data frame had different schemas -- and a downstream reader that also
  # asks for file_row_number then fails outright ("Using file_row_number
  # option on file with column named file_row_number is not supported").
  sel <- if (is.null(columns)) {
    "* EXCLUDE (file_row_number)"
  } else {
    paste(
      sprintf('"%s"', gsub('"', '""', columns, fixed = TRUE)),
      collapse = ", "
    )
  }
  if (!is.null(add_columns)) {
    if (is.null(names(add_columns)) || !all(nzchar(names(add_columns)))) {
      stop("`add_columns` must be a named list.", call. = FALSE)
    }
    extras <- sprintf(
      "%s AS \"%s\"",
      eco_sql_str(unlist(add_columns, use.names = FALSE)),
      names(add_columns)
    )
    sel <- paste(c(sel, extras), collapse = ", ")
  }

  if (!is.null(workers) && workers > 1L) {
    old_plan <- future::plan(future::multisession, workers = workers)
    on.exit(future::plan(old_plan), add = TRUE)
  }

  file_chunks <- split(matches$file_row_number, matches$parquet_file)
  # One name per source file for its output part and spill dir. basename()
  # is not unique: every updated_date=... folder reuses part_0000.parquet,
  # part_0001.parquet, ..., so 1,835 works files collapsed onto 160 names and
  # the writers overwrote (or lock-blocked) each other. The path relative to
  # the parquet root is unique.
  file_keys <- gsub("[^A-Za-z0-9._-]", "_", names(file_chunks))
  names(file_chunks) <- .oas_fwd(file.path(snapshot_path, names(file_chunks)))

  if (isTRUE(verbose)) {
    message("Reading from ", length(file_chunks), " parquet file(s) ...")
  }

  # The worker closure below is serialised together with this function's
  # environment, so anything large left in it ships to every worker even though
  # the closure never names it. `matches` (one row per hit) and `ids` made the
  # closure ~1 GiB for a big id set and tripped future.globals.maxSize.
  rm(matches, ids, keys, parts)

  oopts <- options(future.globals.maxSize = 1e9)
  on.exit(options(oopts), add = TRUE)
  if (!is.null(output)) {
    dir.create(output, recursive = TRUE, showWarnings = FALSE)
  }

  progressr::with_progress(
    {
      p <- progressr::progressor(along = file_chunks)
      results <- future.apply::future_lapply(
        seq_along(file_chunks),
        function(i) {
          pq <- names(file_chunks)[[i]]
          key <- file_keys[[i]]
          rows <- paste(file_chunks[[pq]], collapse = ", ")
          # Each worker needs its OWN spill directory. DuckDB's default is
          # `.tmp` relative to the working directory, which every worker in the
          # pool inherits -- they then write colliding duckdb_temp_storage_*.tmp
          # files and corrupt each other's spill. This is the same hazard
          # build_citation_index() documents; it was missing here.
          wtmp <- file.path(
            temp_dir %||% file.path(tempdir(), "oas_lookup"),
            key
          )
          wcon <- eco_con(
            memory_limit = memory_limit,
            temp_dir = wtmp,
            threads = 1L
          )
          on.exit(DBI::dbDisconnect(wcon, shutdown = TRUE), add = TRUE)
          on.exit(unlink(wtmp, recursive = TRUE, force = TRUE), add = TRUE)

          body <- paste0(
            "SELECT ",
            sel,
            " FROM read_parquet(",
            eco_sql_str(pq),
            ", file_row_number = true, hive_partitioning = false) ",
            "WHERE file_row_number IN (",
            rows,
            ")"
          )
          # A failed file is an error, not a warning: an extract missing whole
          # source files is not a result, and a warning let callers (e.g. a
          # targets pipeline) record it as complete.
          out <- tryCatch(
            {
              # Bare OpenAlex ids in what we return or write (STANDARD I1).
              body <- .oas_bare_ids_sql(wcon, body)
              if (!is.null(output)) {
                of <- file.path(output, paste0("part_", key))
                DBI::dbExecute(
                  wcon,
                  paste0(
                    "COPY (",
                    body,
                    ") TO ",
                    eco_sql_str(.oas_fwd(of)),
                    " (FORMAT PARQUET, COMPRESSION SNAPPY)"
                  )
                )
                length(file_chunks[[i]])
              } else {
                DBI::dbGetQuery(wcon, body)
              }
            },
            error = function(e) {
              stop(
                "Failed to read from ",
                pq,
                ": ",
                conditionMessage(e),
                call. = FALSE
              )
            }
          )
          p()
          out
        },
        future.seed = TRUE
      )
    },
    handlers = progressr::handler_cli()
  )

  if (!is.null(output)) {
    if (isTRUE(verbose)) {
      message("Written ", sum(unlist(results)), " records to ", output)
    }
    return(invisible(output))
  }

  result <- do.call(rbind, results)
  # Defensive: the SELECT list already excludes it.
  if ("file_row_number" %in% names(result)) {
    result$file_row_number <- NULL
  }
  if (isTRUE(verbose)) {
    message("Retrieved ", nrow(result), " records")
  }
  result
}
