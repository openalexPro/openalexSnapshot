# STANDARD I1: everything returned or written carries bare OpenAlex ids, even
# though the snapshot and its indexes hold URLs.

url_re <- "https?://openalex\\.org/[A-Za-z][0-9]+"

test_that("no output carries a URL-form OpenAlex id (I1)", {
  tmp <- withr::local_tempdir()
  corpus <- make_tiny_corpus(tmp)
  f <- file.path(corpus, "updated_date=2020-01-01", "part_0000.parquet")
  src <- as.data.frame(arrow::read_parquet(f, mmap = FALSE))
  # nested ids, a list column, and a path-like id that must stay a URL
  src$authorships <- lapply(seq_len(nrow(src)), function(i) {
    data.frame(
      author = I(data.frame(id = paste0("https://openalex.org/A", i))),
      domain = "https://openalex.org/domains/2"
    )
  })
  src$related_works <- lapply(src$id, function(x) x)
  src$ids <- data.frame(openalex = src$id)
  arrow::write_parquet(src, f)
  root <- file.path(tmp, "parquet")
  build_corpus_index(corpus = corpus, verbose = FALSE)
  build_doi_index(corpus = corpus, verbose = FALSE)
  build_citation_index(corpus = corpus, verbose = FALSE)
  idx <- file.path(root, "works_id_idx")

  no_url <- function(x) {
    v <- unlist(x, use.names = FALSE)
    expect_false(any(grepl(url_re, v)), info = paste(v, collapse = " "))
  }

  rec <- lookup_by_id(ids = tiny_ids()[5], index_file = idx, verbose = FALSE)
  expect_equal(rec$id, tiny_ids()[5])
  expect_equal(rec$authorships[[1]]$author$id, "A5")
  expect_equal(rec$authorships[[1]]$domain, "https://openalex.org/domains/2")
  expect_true(inherits(rec$authorships[[1]], "data.frame")) # type kept
  no_url(rec)

  out <- file.path(tmp, "out")
  lookup_by_id(
    ids = tiny_ids()[1:6],
    index_file = idx,
    output = out,
    verbose = FALSE
  )
  no_url(as.data.frame(dplyr::collect(arrow::open_dataset(out))))

  no_url(get_citing(tiny_ids()[1], root_dir = root, verbose = FALSE))
  no_url(get_cited(tiny_ids()[5], root_dir = root, verbose = FALSE))
  no_url(get_cited(
    tiny_ids()[5],
    root_dir = root,
    return = "records",
    verbose = FALSE
  ))
  no_url(doi_to_id("10.1234/test.5", root_dir = root, verbose = FALSE))
})
