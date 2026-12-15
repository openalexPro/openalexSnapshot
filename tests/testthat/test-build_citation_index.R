# Tests for the inverted citation index.
# make_tiny_corpus() lives in helper.R.

test_that("build_citation_index() produces the documented layout and schema", {
  tmp <- withr::local_tempdir()
  corpus <- make_tiny_corpus(tmp)

  idx <- build_citation_index(corpus = corpus, verbose = FALSE)
  expect_true(dir.exists(idx))
  expect_match(idx, "works_cite_idx$")

  # a directory of hive partitions, not a single file
  parts <- list.files(idx, pattern = "part-0\\.parquet$", recursive = TRUE)
  expect_gt(length(parts), 1L)
  expect_true(all(grepl("^cited_block=[0-9]+/", parts)))

  edges <- dplyr::collect(arrow::open_dataset(
    list.files(
      idx,
      pattern = "part-0\\.parquet$",
      recursive = TRUE,
      full.names = TRUE
    )
  ))
  expect_setequal(names(edges), c("cited_id", "citing_id"))
  # long-form strings, matching works_id_idx.parquet and works_doi_idx.parquet
  expect_type(edges$cited_id, "character")
  expect_type(edges$citing_id, "character")
  expect_true(all(grepl("^https://openalex\\.org/W", edges$cited_id)))
  expect_true(all(grepl("^https://openalex\\.org/W", edges$citing_id)))
})

test_that("the edge set is exactly the unnested referenced_works", {
  tmp <- withr::local_tempdir()
  corpus <- make_tiny_corpus(tmp)
  idx <- build_citation_index(corpus = corpus, verbose = FALSE)

  src <- dplyr::collect(arrow::open_dataset(corpus))
  expected <- sum(vapply(
    src$referenced_works,
    function(x) {
      if (is.na(x) || x == "[]") {
        0L
      } else {
        lengths(regmatches(x, gregexpr("W[0-9]+", x)))
      }
    },
    integer(1)
  ))

  meta <- .oas_read_index_meta(idx)
  expect_equal(as.numeric(meta$n_edges), as.numeric(expected))

  # NULL and "[]" referenced_works contribute nothing and do not error
  expect_gt(expected, 0L)
})

test_that("_index_meta.parquet records what the query side needs", {
  tmp <- withr::local_tempdir()
  corpus <- make_tiny_corpus(tmp)
  idx <- build_citation_index(
    corpus = corpus,
    block_size = 1e7,
    verbose = FALSE
  )

  meta <- .oas_read_index_meta(idx)
  expect_false(is.null(meta))
  expect_equal(meta$index_type, "citation")
  expect_equal(as.numeric(meta$block_size), 1e7)
  # the legacy corpus encoding, which the fixture reproduces
  expect_equal(meta$ref_encoding, "json_varchar")
  expect_equal(as.numeric(meta$n_source_files), 1)
  expect_true(all(c("n_edges", "built_at", "builder_version") %in% names(meta)))
})

test_that("each partition is sorted by (cited_id, citing_id)", {
  # Not cosmetic: the fast lookup depends on row-group min/max, which only
  # hold if preserve_insertion_order was TRUE for the Stage 2 write. Getting
  # that wrong degrades every query to a scan with no visible error.
  tmp <- withr::local_tempdir()
  corpus <- make_tiny_corpus(tmp)
  idx <- build_citation_index(corpus = corpus, verbose = FALSE)

  for (f in list.files(
    idx,
    pattern = "part-0\\.parquet$",
    recursive = TRUE,
    full.names = TRUE
  )) {
    e <- as.data.frame(arrow::read_parquet(f))
    expect_false(
      is.unsorted(e$cited_id),
      label = paste("sorted:", basename(dirname(f)))
    )
  }
})

test_that("block_size controls the partition count", {
  tmp <- withr::local_tempdir()
  corpus <- make_tiny_corpus(tmp)

  fine <- build_citation_index(
    corpus = corpus,
    block_size = 1e6,
    verbose = FALSE
  )
  n_fine <- length(list.dirs(fine, recursive = FALSE))
  unlink(fine, recursive = TRUE)

  coarse <- build_citation_index(
    corpus = corpus,
    block_size = 1e8,
    verbose = FALSE
  )
  n_coarse <- length(list.dirs(coarse, recursive = FALSE))

  expect_gt(n_fine, n_coarse)
})

test_that("build_citation_index() skips a complete index unless overwritten", {
  tmp <- withr::local_tempdir()
  corpus <- make_tiny_corpus(tmp)
  idx <- build_citation_index(corpus = corpus, verbose = FALSE)
  meta_before <- .oas_read_index_meta(idx)$built_at

  expect_message(
    build_citation_index(corpus = corpus, verbose = FALSE),
    "creation skipped"
  )
  expect_equal(.oas_read_index_meta(idx)$built_at, meta_before)

  build_citation_index(corpus = corpus, overwrite = TRUE, verbose = FALSE)
  expect_true(file.exists(file.path(idx, "_index_meta.parquet")))
})

test_that("an index without _index_meta.parquet is reported as incomplete", {
  tmp <- withr::local_tempdir()
  corpus <- make_tiny_corpus(tmp)
  idx <- build_citation_index(corpus = corpus, verbose = FALSE)
  unlink(file.path(idx, "_index_meta.parquet"))

  expect_error(
    .oas_require_index(idx, "citation", "build_citation_index"),
    class = "openalexSnapshot_incomplete_index"
  )
  # and it is still a missing-index condition, so callers can catch broadly
  expect_error(
    .oas_require_index(idx, "citation", "build_citation_index"),
    class = "openalexSnapshot_missing_index"
  )
})

test_that("a native VARCHAR[] referenced_works gives the same edges as JSON", {
  # The official OpenAlex parquet uses a real list column; the legacy converted
  # corpus uses a JSON string. Both must produce an identical index.
  tmp <- withr::local_tempdir()
  corpus <- make_tiny_corpus(tmp)
  json_idx <- build_citation_index(corpus = corpus, verbose = FALSE)
  json_edges <- dplyr::collect(arrow::open_dataset(
    list.files(
      json_idx,
      pattern = "part-0\\.parquet$",
      recursive = TRUE,
      full.names = TRUE
    )
  ))

  # rewrite the same corpus with a native list column
  tmp2 <- withr::local_tempdir()
  works2 <- file.path(tmp2, "parquet", "works", "updated_date=2020-01-01")
  dir.create(works2, recursive = TRUE)
  src <- as.data.frame(dplyr::collect(arrow::open_dataset(corpus)))
  src$referenced_works <- lapply(src$referenced_works, function(x) {
    if (is.na(x) || x == "[]") {
      character(0)
    } else {
      unlist(regmatches(
        x,
        gregexpr("https://openalex\\.org/W[0-9]+", x)
      ))
    }
  })
  arrow::write_parquet(src, file.path(works2, "part_0000.parquet"))

  corpus2 <- file.path(tmp2, "parquet", "works")
  con <- eco_con()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
  expect_equal(
    .oas_refs_expr(con, .oas_corpus_files(corpus2))$enc,
    "native_list"
  )

  list_idx <- build_citation_index(corpus = corpus2, verbose = FALSE)
  list_edges <- dplyr::collect(arrow::open_dataset(
    list.files(
      list_idx,
      pattern = "part-0\\.parquet$",
      recursive = TRUE,
      full.names = TRUE
    )
  ))

  expect_equal(nrow(json_edges), nrow(list_edges))
  expect_setequal(
    paste(json_edges$cited_id, json_edges$citing_id),
    paste(list_edges$cited_id, list_edges$citing_id)
  )
})

test_that("indexing a dataset without referenced_works fails clearly", {
  tmp <- withr::local_tempdir()
  d <- file.path(tmp, "parquet", "authors", "updated_date=2020-01-01")
  dir.create(d, recursive = TRUE)
  arrow::write_parquet(
    data.frame(id = "https://openalex.org/A1", x = 1),
    file.path(d, "part_0000.parquet")
  )
  expect_error(
    build_citation_index(
      corpus = file.path(tmp, "parquet", "authors"),
      verbose = FALSE
    ),
    "referenced_works"
  )
})


test_that("a parallel multi-batch build matches a sequential one", {
  # Regression: every worker must get its OWN DuckDB spill directory. Sharing
  # one temp_directory across concurrent DuckDB instances makes them write
  # colliding duckdb_temp_storage_*.tmp files, which fails mid-build with
  # "Could not read enough bytes from file". Only reproducible with >1 worker
  # AND >1 batch, hence batch_bytes = 1.
  skip_on_cran()
  tmp <- withr::local_tempdir()
  corpus <- make_tiny_corpus(tmp)

  seq_idx <- build_citation_index(corpus = corpus, verbose = FALSE)
  seq_edges <- dplyr::collect(arrow::open_dataset(
    list.files(
      seq_idx,
      pattern = "part-0\\.parquet$",
      recursive = TRUE,
      full.names = TRUE
    )
  ))
  unlink(seq_idx, recursive = TRUE)

  par_idx <- build_citation_index(
    corpus = corpus,
    workers = 4,
    batch_bytes = 1,
    verbose = FALSE
  )
  par_edges <- dplyr::collect(arrow::open_dataset(
    list.files(
      par_idx,
      pattern = "part-0\\.parquet$",
      recursive = TRUE,
      full.names = TRUE
    )
  ))

  expect_equal(nrow(seq_edges), nrow(par_edges))
  expect_setequal(
    paste(seq_edges$cited_id, seq_edges$citing_id),
    paste(par_edges$cited_id, par_edges$citing_id)
  )
})


test_that("temp_dir defaults to local disk, not beside the index", {
  # Spilling onto the volume holding the corpus makes spill writes compete
  # with corpus reads; on an external USB SSD that measured 8.18 s/batch
  # against 0.76 s/batch. The default must not walk into that.
  tmp <- withr::local_tempdir()
  corpus <- make_tiny_corpus(tmp)
  idx <- build_citation_index(corpus = corpus, verbose = FALSE)

  # nothing left beside the index on the corpus volume
  expect_false(dir.exists(paste0(idx, "_tmp")))
  expect_setequal(
    setdiff(list.files(dirname(idx)), "works"),
    c("works_cite_idx")
  )
})

test_that("a build that cannot fit is refused before it starts", {
  tmp <- withr::local_tempdir()
  expect_error(
    .oas_check_space(tmp, need_bytes = 1e18, what = "citation index"),
    "Not enough space"
  )
  # unknown free space must not block
  expect_silent(.oas_check_space(tmp, need_bytes = 1))
})

# Number of reference edges in a corpus, counted independently of DuckDB.
n_ref_edges <- function(corpus) {
  src <- dplyr::collect(arrow::open_dataset(corpus))
  sum(vapply(
    src$referenced_works,
    function(x) {
      if (is.na(x) || x == "[]") {
        0L
      } else {
        lengths(regmatches(x, gregexpr("W[0-9]+", x)))
      }
    },
    integer(1)
  ))
}

test_that("build_citation_index() needs root_dir or corpus", {
  expect_error(
    build_citation_index(verbose = FALSE),
    "Provide either `root_dir` or `corpus`"
  )
  expect_error(
    build_citation_index(
      corpus = file.path(withr::local_tempdir(), "nope"),
      verbose = FALSE
    ),
    "corpus does not exist"
  )
})

test_that("root_dir mode builds an index per data set and returns root_dir", {
  tmp <- withr::local_tempdir()
  make_tiny_corpus(tmp)

  res <- build_citation_index(root_dir = tmp, verbose = FALSE)
  expect_equal(res, tmp)
  expect_true(file.exists(
    file.path(tmp, "parquet", "works_cite_idx", "_index_meta.parquet")
  ))
})

test_that("verbose = TRUE reports both stages and a matching edge count", {
  tmp <- withr::local_tempdir()
  corpus <- make_tiny_corpus(tmp)

  msgs <- capture_messages(
    idx <- build_citation_index(corpus = corpus, verbose = TRUE)
  )
  n_edges <- as.numeric(.oas_read_index_meta(idx)$n_edges)
  expect_match(msgs, "^Building citation index from: ", all = FALSE)
  expect_match(msgs, "referenced_works encoding: json_varchar", all = FALSE)
  expect_match(
    msgs,
    "^Stage 1: 1 files in 1 batches, block_size = 10000000",
    all = FALSE
  )
  expect_match(msgs, "^Stage 2: sorting [0-9]+ blocks", all = FALSE)
  expect_match(msgs, paste0("^Done! ", n_edges, " edges in "), all = FALSE)
  expect_match(msgs, "^Total time: ", all = FALSE)
})

test_that("an interrupted build resumes its completed Stage-1 batches", {
  tmp <- withr::local_tempdir()
  corpus <- make_tiny_corpus(tmp)
  work <- file.path(tmp, "work")

  # Interrupt after Stage 2 but before the completion marker is written.
  local({
    local_mocked_bindings(.oas_write_index_meta = function(...) {
      stop("simulated interruption")
    })
    expect_error(
      build_citation_index(corpus = corpus, temp_dir = work, verbose = FALSE),
      "simulated interruption"
    )
  })
  expect_true(file.exists(file.path(work, ".done", "b00001")))

  # On resume, a batch already marked done must not be re-extracted.
  local_mocked_bindings(.oas_stage1_sql = function(...) {
    stop("a completed batch was re-extracted")
  })
  idx <- build_citation_index(corpus = corpus, temp_dir = work, verbose = FALSE)
  expect_true(file.exists(file.path(idx, "_index_meta.parquet")))
  expect_equal(
    as.numeric(.oas_read_index_meta(idx)$n_edges),
    n_ref_edges(corpus)
  )
  expect_false(dir.exists(work)) # temp_dir is cleaned up on success
})

test_that("partial shards of an unfinished batch are cleared before re-running", {
  # An interrupted partitioned COPY leaves files but no marker. If they were
  # kept, Stage 2 would read them (here: a corrupt file, which would error).
  tmp <- withr::local_tempdir()
  corpus <- make_tiny_corpus(tmp)
  work <- file.path(tmp, "work")
  stale <- file.path(work, "shards", "cited_block=0", "b00001_99.parquet")
  dir.create(dirname(stale), recursive = TRUE)
  writeLines("not a parquet file", stale)

  idx <- build_citation_index(
    corpus = corpus,
    temp_dir = work,
    block_size = 1e7,
    verbose = FALSE
  )
  expect_equal(
    as.numeric(.oas_read_index_meta(idx)$n_edges),
    n_ref_edges(corpus)
  )
})

test_that("batches that fail in the parallel pass are retried sequentially", {
  tmp <- withr::local_tempdir()
  corpus <- make_tiny_corpus(tmp)
  real_sql <- .oas_stage1_sql
  calls <- new.env()
  calls$n <- 0L
  # The first attempt fails (as an out-of-memory batch would); the retry gets
  # the real statement.
  local_mocked_bindings(.oas_stage1_sql = function(...) {
    calls$n <- calls$n + 1L
    if (calls$n == 1L) "SELECT * FROM no_such_table" else real_sql(...)
  })

  msgs <- capture_messages(
    idx <- build_citation_index(
      corpus = corpus,
      retry_memory_limit = "1GB",
      verbose = TRUE
    )
  )
  expect_match(
    msgs,
    "1 batch\\(es\\) exceeded the per-worker memory limit",
    all = FALSE
  )
  expect_equal(calls$n, 2L)
  expect_equal(
    as.numeric(.oas_read_index_meta(idx)$n_edges),
    n_ref_edges(corpus)
  )
})

test_that("a batch that also fails its sequential retry is a clear error", {
  tmp <- withr::local_tempdir()
  corpus <- make_tiny_corpus(tmp)
  local_mocked_bindings(.oas_stage1_sql = function(...) {
    "SELECT * FROM no_such_table"
  })
  expect_error(
    build_citation_index(
      corpus = corpus,
      retry_memory_limit = "1GB",
      temp_dir = file.path(tmp, "work"),
      verbose = FALSE
    ),
    "Batch 1 failed even on a sequential retry with 1GB.*Lower `batch_bytes`"
  )
  expect_false(dir.exists(file.path(dirname(corpus), "works_cite_idx")))
})

test_that("a corpus with no references at all fails clearly", {
  tmp <- withr::local_tempdir()
  d <- file.path(tmp, "parquet", "works", "updated_date=2020-01-01")
  dir.create(d, recursive = TRUE)
  arrow::write_parquet(
    data.frame(
      id = c("https://openalex.org/W1", "https://openalex.org/W2"),
      referenced_works = c(NA, "[]")
    ),
    file.path(d, "part_0000.parquet")
  )
  expect_error(
    build_citation_index(
      corpus = file.path(tmp, "parquet", "works"),
      temp_dir = file.path(tmp, "work"),
      verbose = FALSE
    ),
    "No edges were extracted"
  )
})
