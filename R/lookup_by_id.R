#' Look up records by OpenAlex ID
#'
#' Uses a pre-built index (created by [build_corpus_index()]) to locate records
#' efficiently and extract them from the Parquet corpus.
#'
#' Paths can be supplied as a `root_dir` + `data_sets` pair (which
#' automatically locates the correct index files and writes output into
#' `project_folder`) or as an explicit `index_file` for direct use.
#'
#' @param root_dir Root directory containing `parquet/` and the dataset indexes
#'   produced by [build_corpus_index()]. Index files are expected at
#'   `<root_dir>/parquet/<dataset>_id_idx/`.
#' @param ids Character vector of OpenAlex IDs to retrieve. Can be bare
#'   (e.g. `"W2741809807"`) or long form
#'   (e.g. `"https://openalex.org/W2741809807"`). Duplicates are dropped: each id is returned at
#'   most once. If the index holds an id in more than one source file, the
#'   record from the latest `updated_date=` partition is kept.
#' @param project_folder Project output directory. Extracted Parquet files are
#'   written to `<project_folder>/snapshot_extract_<dataset>/query=<name>/`.
#'   Only used when `root_dir` is provided.
#' @param data_sets Character vector of dataset names to search (e.g.
#'   `c("works", "authors")`). `NULL` searches all indexed datasets under
#'   `<root_dir>/parquet/`. Ignored when `index_file` is provided.
#' @param workers Number of parallel workers for reading corpus files. Default
#'   is `NULL` (sequential).
#' @param progress Ignored (kept for backward compatibility).
#' @param verbose Print progress messages. Default is `TRUE`.
#' @param index_file Explicit path to an ID index directory (`<dataset>_id_idx/`) created by
#'   [build_corpus_index()]. When provided, `root_dir`, `data_sets`, and
#'   `project_folder` are ignored.
#' @param backend Retained only so that existing calls passing
#'   `backend = "rust"` get an explanatory error: the compiled backend was
#'   removed in 0.1.0 and the package is pure R. `"auto"` (the default) and
#'   `"r"` both use the R/DuckDB implementation.
#' @param memory_limit DuckDB `memory_limit` for each worker. `NULL` (default)
#'   leaves DuckDB's own, which is ~80% of system RAM *per worker*.
#' @param temp_dir Root for DuckDB's spill files. `NULL` (default) uses a
#'   private per-worker directory under [tempdir()]. Workers must not share
#'   one: concurrent DuckDB instances write colliding
#'   `duckdb_temp_storage_*.tmp` files and corrupt each other's spill.
#' @param columns Character vector of columns to return. `NULL` (default)
#'   returns all. Projection matters: reading 2 of 51 columns from a corpus of
#'   nested structs is far cheaper than `SELECT *`. Requires
#'   `backend = "r"` - the compiled path always reads every column.
#' @param add_columns Named list of constant columns to add to every returned
#'   row, e.g. `list(relation = "citing")`. Values are embedded as **SQL string
#'   literals**, matching `openalexPro::pro_request_parquet()`, so a logical
#'   must be passed as `"TRUE"` and cast by the caller. Requires
#'   `backend = "r"`.
#' @param name Name of the extract: the records are written to the partition
#'   `query=<name>/` of the output folder (STANDARD L2), with a `_query.json`
#'   recording the lookup (Q1). A valid folder name; default `"snapshot"`.
#' @param output Path to an output directory for writing results as Parquet
#'   files (below `query=<name>/`) when using `index_file` mode. If `NULL` (default), results are
#'   returned as a data frame. Ignored when `root_dir` is used (use
#'   `project_folder` instead). Each source file is written to its own part,
#'   and a file that fails to read or write is an error, not a warning.
#'
#' A works extract written to disk is a corpus: it gets a `_dataset.json`
#' (STANDARD D1) naming the snapshot release (its newest `updated_date=`) in
#' `derived_from`, and its files are in the partition `query=<name>/` (L2)
#' with a `_query.json` (Q1).
#'
#' @return
#' * `index_file` mode, `output` not `NULL`: invisibly returns `output`.
#' * `index_file` mode, `output` is `NULL`: returns a data frame of matching
#'   records.
#' * `root_dir` mode: invisibly returns `project_folder`.
#'
#' OpenAlex entity IDs in the returned or written records are bare
#' (`"W2741809807"`, ecosystem standard I1): `id`, `referenced_works`,
#' `related_works` and nested ids. The snapshot itself and its indexes keep
#' the URL form; the conversion happens on the way out. Path-like ids
#' (`https://openalex.org/domains/2`) are left as they are.
#'
#' @seealso [build_corpus_index()] for building the required index.
#'
#' @importFrom arrow open_dataset
#' @importFrom dplyr collect
#'
#' @examples
#' \dontrun{
#' # root_dir mode (searches multiple datasets)
#' lookup_by_id(
#'   root_dir    = "/Volumes/openalex",
#'   ids         = c("W2741809807", "W1234567890"),
#'   project_folder = "my_project",
#'   data_sets   = "works"
#' )
#'
#' # index_file mode (direct access, returns data frame)
#' records <- lookup_by_id(
#'   index_file = "works_id_index.parquet",
#'   ids        = c("W2741809807", "W1234567890")
#' )
#'
#' # index_file mode (write to parquet)
#' lookup_by_id(
#'   index_file = "works_id_index.parquet",
#'   ids        = large_id_vector,
#'   output     = "filtered_works",
#'   workers    = 3
#' )
#' }
#'
#' @export
lookup_by_id <- function(
  root_dir = NULL,
  ids,
  project_folder = NULL,
  data_sets = NULL,
  workers = NULL,
  progress = TRUE,
  verbose = TRUE,
  index_file = NULL,
  output = NULL,
  backend = c("auto", "r", "rust"),
  columns = NULL,
  add_columns = NULL,
  memory_limit = NULL,
  temp_dir = NULL,
  name = "snapshot"
) {
  if (missing(ids) || length(ids) == 0L) {
    stop("'ids' must be provided and non-empty.", call. = FALSE)
  }
  openalexEcosystemCore::eco_check_name(name)

  backend <- .oas_backend(backend)

  lookup_one <- function(idx, out) {
    .oas_lookup_one_index(
      index_file = idx,
      ids = as.character(ids),
      columns = columns,
      add_columns = add_columns,
      workers = workers,
      output = out,
      memory_limit = memory_limit,
      temp_dir = temp_dir,
      verbose = isTRUE(verbose)
    )
  }

  # index_file mode ------------------------------------------------------------
  if (!is.null(index_file)) {
    # The R implementation returns a data frame directly. The compiled backend
    # could only write to disk, so this used to detour through a temp
    # directory and read the parquet back; that is gone with it.
    if (is.null(output)) {
      return(lookup_one(index_file, NULL))
    }
    lookup_one(index_file, .oas_query_dir(output, name))
    .oas_write_query_json(output, name, index_file, ids, columns, add_columns)
    .oas_write_dataset_json(output, index_file)
    return(invisible(output))
  }

  # root_dir mode --------------------------------------------------------------
  if (is.null(root_dir)) {
    stop(
      "Provide either `root_dir` or `index_file`.",
      call. = FALSE
    )
  }

  parquet_root <- .oas_parquet_root(root_dir)

  if (is.null(data_sets)) {
    idx_dirs <- list.dirs(parquet_root, full.names = FALSE, recursive = FALSE)
    data_sets <- sub("_id_idx$", "", grepv("_id_idx$", idx_dirs))
  }

  if (length(data_sets) == 0L) {
    stop(
      "No index files found under ",
      parquet_root,
      ". Run build_corpus_index() first.",
      call. = FALSE
    )
  }

  if (!is.null(project_folder)) {
    dir.create(project_folder, recursive = TRUE, showWarnings = FALSE)
  }

  for (ds in data_sets) {
    idx_path <- file.path(parquet_root, paste0(ds, "_id_idx"))
    if (!file.exists(idx_path)) {
      if (isTRUE(verbose)) {
        message("No index for dataset '", ds, "', skipping.")
      }
      next
    }

    ds_output <- if (!is.null(project_folder)) {
      file.path(project_folder, paste0("snapshot_extract_", ds))
    } else {
      stop("project_folder must be provided in root_dir mode.", call. = FALSE)
    }

    lookup_one(idx_path, .oas_query_dir(ds_output, name))
    .oas_write_query_json(ds_output, name, idx_path, ids, columns, add_columns)
    .oas_write_dataset_json(ds_output, idx_path)
  }

  invisible(project_folder)
}
