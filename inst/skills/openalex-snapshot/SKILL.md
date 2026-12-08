---
name: openalex-snapshot
description: Work offline on a local copy of the full OpenAlex snapshot with openalexSnapshot — build the ID, citation and DOI indexes (build_corpus_index, build_citation_index, build_doi_index), extract works by OpenAlex ID or DOI (lookup_by_id, lookup_by_doi, doi_to_id), and find citing or cited works (get_citing, get_cited) without the API, an API key or rate limits. Use when the user has downloaded (or wants to download) the OpenAlex snapshot, asks to "use the snapshot", "work offline", "look up millions of works locally", "index the snapshot", or wants citation chasing against a local snapshot.
---

# openalexSnapshot: the OpenAlex snapshot on local disk

OpenAlex publishes its whole database as a Parquet snapshot on S3 (roughly 1 TB,
works alone ~500 million records). openalexSnapshot indexes that copy once and then
extracts records and citation edges from it quickly, offline, with DuckDB. It does not
search by keyword; for searches use the API (`openalex-build-corpus`).

Needs: 2.5 TB+ disk, 16 GB+ RAM. The package is pure R (DuckDB + arrow).

## 1. Download

```bash
aws s3 sync s3://openalex /Volumes/openalex/parquet --no-sign-request
```

Every function takes `root_dir`, the folder that holds `parquet/` (or the `parquet/`
folder itself). Datasets are `parquet/works/`, `parquet/authors/`, … hive-partitioned
by `updated_date=`. Re-running `aws s3 sync` updates the copy; rebuild the indexes
afterwards (`overwrite = TRUE`).

## 2. Build the indexes (once per snapshot)

```r
library(openalexSnapshot)
root <- "/Volumes/openalex"
build_corpus_index(root_dir = root, data_sets = "works", workers = 4)  # ID index, required
build_citation_index(root_dir = root, workers = 4)  # needed by get_citing()
build_doi_index(root_dir = root)                    # needed for DOI input
```

They are written next to the dataset in `parquet/`:
`works_id_idx/` and `works_cite_idx/` (hive-partitioned folders) and
`works_doi_idx.parquet` (one file). `data_sets = NULL` indexes every dataset;
`corpus = "<root>/parquet/works"` indexes one dataset folder directly.
Existing indexes are skipped unless `overwrite = TRUE`. `build_citation_index()`
(about three billion edges) is the slow one; it resumes an interrupted run.

Build options: `workers`, `memory_limit` (DuckDB, e.g. `"8GB"`), `temp_dir` (spill
and shards; the default under `tempdir()` is on local disk and was ~10x faster than
spilling onto the external drive that holds the snapshot — change it only to another
fast disk), `batch_bytes`, `block_size`, `verbose`.

## 3. Extract works

```r
# Into a data frame (keep `columns` small: works have ~51 nested columns)
works <- lookup_by_id(root_dir = root, ids = c("W2741809807", "W2100837269"),
                      data_sets = "works",
                      columns = c("id", "doi", "title", "publication_year"))

# Into Parquet files: <project_folder>/snapshot_extract_works/query=<name>/
lookup_by_id(root_dir = root, ids = ids, data_sets = "works",
             project_folder = "my_review", name = "seeds", workers = 4)

lookup_by_doi(c("10.7717/peerj.4375"), root_dir = root, columns = c("id", "title"))
doi_to_id(c("10.7717/peerj.4375", "https://doi.org/10.1016/j.joi.2017.08.007"),
          root_dir = root)   # data frame doi_input, doi, id (NA if not found)
```

IDs may be bare (`W…`), `openalex:` or URL form; DOIs with or without
`https://doi.org/`. Everything returned uses **bare** IDs (`W2741809807`). Duplicate
IDs are returned once; `add_columns = list(relation = "citing")` adds constant
(string) columns. `lookup_by_id(index_file = …, output = …)` reads one index directly
and writes Parquet to `output`.

## 4. Citations (one hop)

```r
edges  <- get_citing(c("W2741809807", "10.7717/peerj.4375"), root_dir = root)
cited  <- get_cited("W2741809807", root_dir = root, return = "ids")
recs   <- get_citing("W2741809807", root_dir = root, return = "records",
                     columns = c("id", "title"), output = "citing_records")
```

`return = "edges"` (default) gives `from`/`to`, where a row `A, B` means A cites B;
`"ids"` the neighbour IDs; `"records"` their records via `lookup_by_id()` (to `output`
if given). `get_cited()` needs only the ID index; `get_citing()` needs the citation
index; DOI keypapers need the DOI index. `max_results = 100000` stops on very highly
cited works (`Inf` lifts it); `depth` only supports `1`.

## Settings

One setting, managed with openalexEcosystemCore (no API key, no keyring entry):

```r
openalexEcosystemCore::eco_set("openalexSnapshot", check_index_staleness = FALSE)
```

`check_index_staleness` (default `TRUE`): `get_citing()` warns when the citation index
was built from a different number of files than the snapshot now has (e.g. after a
sync). Also settable as `OPENALEXSNAPSHOT_CHECK_INDEX_STALENESS`.

## Pitfalls

- Always pass `columns` unless you need full records; `SELECT *` over nested
  columns dominates run time.
- Set `memory_limit` with `workers`: DuckDB's default is ~80% of RAM *per worker*.
- After updating the snapshot, rebuild the indexes; a stale index points to rows
  that moved.
- A works extract written to disk (`snapshot_extract_works/`, or `output =`) is a
  corpus: its files are in `query=<name>/` (`name`, default `"snapshot"`) with a
  `_query.json`, and the folder has a `_dataset.json` naming the snapshot release
  (newest `updated_date=`). It has no link table. Several names can share one
  folder; an existing `query=<name>/` is refused. Extracts of other entities get
  no `_dataset.json`.
- The snapshot is only as current as its download; recent works may be missing.
- `backend = "rust"` is gone (errors); the package is pure R.

## Related skills

- `openalex-build-corpus` — building a corpus, from the API or from the snapshot.
- `openalex-snowball-search` — snowballing, which can use a local snapshot.
- `openalex-ecosystemcore` — settings.
- `openalex-start` — overview of the ecosystem.
