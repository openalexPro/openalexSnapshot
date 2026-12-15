# Changelog

## openalexSnapshot 0.4.0

- **Breaking:** a works extract written by
  [`lookup_by_id()`](https://openalexpro.github.io/openalexSnapshot/reference/lookup_by_id.md)
  (and so by
  [`lookup_by_doi()`](https://openalexpro.github.io/openalexSnapshot/reference/lookup_by_doi.md),
  [`get_cited()`](https://openalexpro.github.io/openalexSnapshot/reference/get_citing.md)
  and
  [`get_citing()`](https://openalexpro.github.io/openalexSnapshot/reference/get_citing.md)
  with `output`) is a corpus that follows STANDARD L2 and Q1: its
  records are in the partition `query=<name>/` of the output folder,
  with a `_query.json` recording the lookup (snapshot release, index,
  ids, columns). New argument `lookup_by_id(name = "snapshot")`. Several
  extracts with different names can share one output folder; an existing
  `query=<name>/` is still refused.
- A works extract written by
  [`lookup_by_id()`](https://openalexpro.github.io/openalexSnapshot/reference/lookup_by_id.md)
  (and so
  [`get_cited()`](https://openalexpro.github.io/openalexSnapshot/reference/get_citing.md)/[`get_citing()`](https://openalexpro.github.io/openalexSnapshot/reference/get_citing.md)
  with `return = "records"` and `output`) carries a `_dataset.json`
  (STANDARD D1, T2), recording the snapshot release (its newest
  `updated_date=` partition) in `derived_from`.
- Agent skill `openalex-snapshot` in `inst/skills` (STANDARD P11,
  openalexPro/openalexPro_Ecosystem#7); install it with
  `openalexEcosystemCore::skill_install(which = "packages")`.
- **Breaking:** argument names follow STANDARD P10
  (openalexPro/openalexPro_Ecosystem#8): `build_citation_index(corpus)`,
  `build_corpus_index(corpus)` and `build_doi_index(corpus)` (was
  `corpus_dir`); `lookup_by_id(project_folder)` (was `project_dir`).
- Uses the shared helpers of openalexEcosystemCore
  (openalexPro/openalexPro_Ecosystem#8). Visible changes: an `NA` in
  `add_columns` becomes SQL `NULL` instead of the string `"NA"`; an
  empty DOI passed to
  [`doi_to_id()`](https://openalexpro.github.io/openalexSnapshot/reference/doi_to_id.md)
  gives `doi = NA` instead of `""`; and
  [`lookup_by_id()`](https://openalexpro.github.io/openalexSnapshot/reference/lookup_by_id.md)
  drops values that are not OpenAlex IDs before the lookup (they matched
  nothing before either, but were counted in the message).
- **Breaking:** OpenAlex IDs in everything returned or written are now
  bare (`W2741809807`, ecosystem standard 0.2, rule I1), not
  `https://openalex.org/W2741809807`: records from
  [`lookup_by_id()`](https://openalexpro.github.io/openalexSnapshot/reference/lookup_by_id.md)
  /
  [`lookup_by_doi()`](https://openalexpro.github.io/openalexSnapshot/reference/lookup_by_doi.md)
  (`id`, `referenced_works`, `related_works`, nested ids such as
  `authorships[].author.id`, in returned data frames and written
  Parquet),
  [`get_citing()`](https://openalexpro.github.io/openalexSnapshot/reference/get_citing.md)
  /
  [`get_cited()`](https://openalexpro.github.io/openalexSnapshot/reference/get_citing.md)
  edges and ids, and
  [`doi_to_id()`](https://openalexpro.github.io/openalexSnapshot/reference/doi_to_id.md).
  Path-like ids (`https://openalex.org/domains/2`) are unchanged. Inputs
  may be bare, `openalex:` or URL form. The snapshot and existing
  indexes keep URL ids and need no rebuild; the conversion happens on
  output (openalexPro/openalexPro_Ecosystem#8).
- Requires R \>= 4.5, the ecosystem minimum
  (openalexPro/openalexPro_Ecosystem#8).
- Breaking: the option `openalexSnapshot.check_index_staleness` is
  replaced by the openalexEcosystemCore setting `check_index_staleness`;
  set it with
  `openalexEcosystemCore::eco_set("openalexSnapshot", check_index_staleness = FALSE)`
  (saved across sessions; `.save = FALSE` for this session only) or the
  environment variable `OPENALEXSNAPSHOT_CHECK_INDEX_STALENESS`. The
  package now imports openalexEcosystemCore
  (openalexPro/openalexPro_Ecosystem#8).

## openalexSnapshot 0.3.6

- DuckDB connections no longer print duckdb 2.0’s “storing downloaded
  extensions and secrets under ~/.duckdb” message (up to 60 times per
  run), and no longer ask to create `~/.duckdb` in interactive sessions.
  The location duckdb would choose itself is passed explicitly
  (`~/.duckdb` if it exists, a temporary directory otherwise); a
  `duckdb.home` option or `DUCKDB_R_HOME` you set is still respected
  (openalexPro/openalexPro#88).

## openalexSnapshot 0.3.5

- Citation: `citation("openalexSnapshot")` now cites the package with
  its Zenodo DOI and, separately, the openalexPro ecosystem. Added
  `CITATION.cff` (GitHub “Cite this repository”) and `.zenodo.json`
  (Zenodo metadata, linking the related ecosystem packages). The
  author’s ORCID is in `DESCRIPTION`.

## openalexSnapshot 0.3.4

- License changed from GPL (\>= 2) to MIT.
- Lifecycle: maturing (was experimental).
- [`lookup_by_id()`](https://openalexpro.github.io/openalexSnapshot/reference/lookup_by_id.md)
  loses its `selected` argument. It was documented as a column selection
  but wrote the matching index entries to the given path, and nothing
  used it. Use `columns` to choose the returned columns.

### Bug fix: a failed index build no longer poisons a later build of another corpus

The default `temp_dir` of
[`build_corpus_index()`](https://openalexpro.github.io/openalexSnapshot/reference/build_corpus_index.md),
[`build_citation_index()`](https://openalexpro.github.io/openalexSnapshot/reference/build_citation_index.md)
and
[`build_doi_index()`](https://openalexpro.github.io/openalexSnapshot/reference/build_doi_index.md)
was named after the dataset only (e.g. `tempdir()/works_id_idx_tmp`).
The “batch done” markers left there by a failed build were picked up by
a later build, in the same R session, of a different corpus with the
same dataset name, which then skipped those batches and built an
incomplete index or failed. The default now also carries a hash of the
corpus path, so only a re-run of the same build resumes from it.

### Bug fix: re-running `build_corpus_index(root_dir = , data_sets = NULL)` failed

Every folder under `parquet/` was treated as a dataset, including the
`<dataset>_id_idx/` and `<dataset>_cite_idx/` index folders, so a second
run tried to index the index and failed. Folders whose name ends in
`_idx` are now skipped.

### Bug fix: `lookup_by_id(root_dir = , data_sets = NULL)` found no index

Dataset discovery looked for `<dataset>_id_idx.parquet` files, but the
ID index is a `<dataset>_id_idx/` directory, so every call failed with
“No index files found”. It now discovers the index directories.

## openalexSnapshot 0.3.3

### Bug fix: `lookup_by_id(output = )` lost most records

Output parts were named after the source file’s basename, but every
`updated_date=...` folder reuses `part_0000.parquet`,
`part_0001.parquet`, … A works extract from 1,835 source files therefore
had only 160 output names: parallel writers overwrote or lock-blocked
each other, and an extract of about 7.4 million works kept 1.4 million.
Parts (and worker spill directories) are now named by the path relative
to the parquet root.

Failed reads and writes were turned into warnings, so the call still
reported success. They are now errors.

### `lookup_by_id()` returns each id once

Input `ids` are de-duplicated, and if the index holds an id in several
source files, only the record from the latest `updated_date=` partition
is kept.

### Bug fix: parallel lookup of a large id set exceeded `future.globals.maxSize`

The worker closure carried the full set of index matches with it (about
1 GiB for 7.4 million ids). It now carries only what the workers need.

### Source comments are ASCII-only

Three em dashes in `R/` comments caused
[`getSrcLines()`](https://rdrr.io/r/base/srcfile.html) translation
warnings in a US-ASCII locale.

## openalexSnapshot 0.3.2

### Bug fix: rewriting an index sidecar no longer fails on Windows

`.oas_read_index_meta()` read `_index_meta.parquet` with arrow’s default
`mmap = TRUE`, which keeps the file memory-mapped for the rest of the
session. Windows then refuses any write to that path:

    IOError: Failed to open local file '.../works_cite_idx/_index_meta.parquet'.
    Detail: [Windows error 1224] The requested operation cannot be performed on
    a file with a user-mapped section open.

So rebuilding a citation or corpus index in an R session that had
already queried it –
[`get_citing()`](https://openalexpro.github.io/openalexSnapshot/reference/get_citing.md)
or
[`lookup_by_id()`](https://openalexpro.github.io/openalexSnapshot/reference/lookup_by_id.md)
read the sidecar – failed on Windows and worked everywhere else. The
sidecar is now read with `mmap = FALSE`. This is the same defect, and
the same fix, as the `_snowball_run.parquet` manifest in
openalexSnowball 0.15.0.

## openalexSnapshot 0.3.1

### Bug fix: the `json` extension is now installed explicitly

Every CI job failed – and would fail on any machine that had not already
used DuckDB’s `json` extension – with

    Extension Autoloading Error: An error occurred while trying to
    automatically install the required extension 'json'

`referenced_works` is stored as JSON text in some corpora, and reading
it uses `json_extract_string()`. The package relied on DuckDB
autoloading the extension on demand, but `autoinstall_known_extensions`
defaults to **FALSE**, so autoloading can only succeed where the
extension happens to already be installed. It is, on a developer machine
that has used it before; it is not, on a fresh runner. That is why the
suite passed locally and failed everywhere else. (openalexPro has always
run `INSTALL json` explicitly, which is why its CI was unaffected.)

New internal `.oas_ensure_json()` runs `INSTALL json; LOAD json;` and is
called from the two places that decide JSON text is in play –
`.oas_refs_expr()` and
[`get_cited()`](https://openalexpro.github.io/openalexSnapshot/reference/get_citing.md)’s
reference unnesting – so a corpus whose `referenced_works` is a native
list still needs no extension at all. If the install fails, the error
now says what is missing and how to install it, rather than surfacing
DuckDB’s autoload message.

## openalexSnapshot 0.3.0

### Bug fix: parallel lookup workers shared one spill directory

`.oas_lookup_one_index()` opened each worker’s DuckDB connection with no
`temp_dir`, so every worker in the pool inherited DuckDB’s default –
`.tmp`, *relative to the working directory*. Concurrent instances then
wrote colliding `duckdb_temp_storage_*.tmp` files into one place and
corrupted each other’s spill. This is exactly the hazard
[`build_citation_index()`](https://openalexpro.github.io/openalexSnapshot/reference/build_citation_index.md)
documents and guards against; the lookup path, which
`pro_snowball(snapshot = )` drives in parallel, did not.

Each worker now gets a private directory under
[`tempdir()`](https://rdrr.io/r/base/tempfile.html), removed on exit.
[`get_citing()`](https://openalexpro.github.io/openalexSnapshot/reference/get_citing.md)
and
[`get_cited()`](https://openalexpro.github.io/openalexSnapshot/reference/get_citing.md)
get the same treatment for their own connections, which matters when
several callers run at once.

### `lookup_by_id()` can be given a memory budget

`.oas_lookup_one_index()` has always accepted `memory_limit`, but the
exported
[`lookup_by_id()`](https://openalexpro.github.io/openalexSnapshot/reference/lookup_by_id.md)
had no such argument and never passed one, so it was unreachable – every
worker ran at DuckDB’s default of ~80% of system RAM, *each*.
[`lookup_by_id()`](https://openalexpro.github.io/openalexSnapshot/reference/lookup_by_id.md)
now takes `memory_limit` and `temp_dir` and forwards both;
[`get_citing()`](https://openalexpro.github.io/openalexSnapshot/reference/get_citing.md)
/
[`get_cited()`](https://openalexpro.github.io/openalexSnapshot/reference/get_citing.md)
gain `temp_dir` alongside the `memory_limit` they already had.

## openalexSnapshot 0.2.0

### New: offline citation graph

The snapshot can now answer “which works cite this one?” without network
access. `cited_by_api_url` is a URL and useless offline, but the citing
direction is recoverable by inverting the `referenced_works` every work
already carries.

- **[`build_citation_index()`](https://openalexpro.github.io/openalexSnapshot/reference/build_citation_index.md)**
  inverts `referenced_works` into an edge set keyed by the cited work.
  Unlike the `_id_idx` and `_doi_idx` files this is a hive-partitioned
  **directory** (`works_cite_idx/cited_block=N/`), because the full
  corpus holds roughly three billion edges: a single sorted file would
  need a global sort of that many rows and a footer costing tens of MB
  to parse per query. Measured on the real corpus this costs about 5
  bytes per edge (~15 GB total) and turns a 20-second scan into a
  5-millisecond lookup.

- **[`build_doi_index()`](https://openalexpro.github.io/openalexSnapshot/reference/build_doi_index.md)**
  builds `works_doi_idx.parquet`, so DOIs resolve offline. DOIs are
  accepted with or without a resolver prefix – bare, `https://doi.org/`,
  `http://dx.doi.org/`, `doi:` and mixed case all normalise to the same
  key.

- **[`get_citing()`](https://openalexpro.github.io/openalexSnapshot/reference/get_citing.md)**
  and
  **[`get_cited()`](https://openalexpro.github.io/openalexSnapshot/reference/get_citing.md)**
  query the above. `keypaper` is a vector and may mix short IDs, long
  IDs, bare DOIs and resolver DOIs in one call; all are resolved and
  queried in a single pass. The default return is an edge list (`from`,
  `to`, where a row `A, B` means A cites B) rather than a flat ID
  vector, which keeps the mapping between each keypaper and its
  neighbours. `return = "ids"` and `return = "records"` are also
  available.

  [`get_cited()`](https://openalexpro.github.io/openalexSnapshot/reference/get_citing.md)
  deliberately needs **no** citation index: the works a paper references
  are simply its own `referenced_works`.

- **[`doi_to_id()`](https://openalexpro.github.io/openalexSnapshot/reference/doi_to_id.md)**
  and
  **[`lookup_by_doi()`](https://openalexpro.github.io/openalexSnapshot/reference/lookup_by_doi.md)**
  resolve and extract by DOI. Unresolved DOIs are returned as `NA` in
  input order and warned about, never silently dropped.

- Missing indexes raise typed conditions
  (`openalexSnapshot_missing_citation_index` and friends) naming the
  builder that creates them, and distinguish an absent index from an
  interrupted build. An index that looks out of step with the corpus
  **warns rather than errors** – a deliberately frozen snapshot must
  stay usable.

### The package is now pure R

- **All compiled code is removed.** No `src/`, no `configure`, no
  `SystemRequirements`, no Rust toolchain to install the package. The
  `openalex-core` git dependency – pinned at `v0.5.0`, a major version
  behind – is gone with it.

- **`snapshot_to_parquet()` is removed.** OpenAlex publishes the
  snapshot natively in parquet, so converting from JSON is a dead path.
  It was also the only function with no R implementation.

- **`oa_snapshot_to_parquet()`, `oa_build_corpus_index()` and
  `oa_lookup_by_id()` are removed** – the direct wrappers around the
  compiled functions.

- **`backend = "rust"` now raises an explanatory error** rather than
  being silently ignored, so existing calls say why. `backend = "auto"`
  and `"r"` both use the R implementation, which is what they already
  did in practice.

  The R implementation is not a fallback; it is the better one. It
  writes a sorted index and supports `columns`/`add_columns`, neither of
  which the compiled path could do.

### The ID index is now a partitioned directory

- **`<dataset>_id_idx.parquet` becomes `<dataset>_id_idx/`**,
  hive-partitioned by `id_block = floor(numeric_id / 1e7)` with each
  block sorted by `id` — the same shape as `<dataset>_cite_idx/`. Over
  the full works corpus that is 351 non-empty blocks for 492,361,307
  rows.

  A single file cost on both sides. Reading: 3,992 row groups whose
  footer had to be parsed on **every** query, measured at 0.192 s before
  touching any data. Building: a global sort of 492 M rows. Partitioning
  removes both — blocks sort independently in memory, and a lookup opens
  only the blocks its ids fall in, never parsing the others’ footers.

- [`lookup_by_id()`](https://openalexpro.github.io/openalexSnapshot/reference/lookup_by_id.md)
  builds its partition file list in R from the ids rather than globbing
  the index, for the same reason
  [`get_citing()`](https://openalexpro.github.io/openalexSnapshot/reference/get_citing.md)
  does.

- The `id_block` column at `floor(n / 1e4)` granularity is **gone** from
  the index rows. It was documented from the start as the mechanism for
  avoiding a full index scan, and nothing ever used it; at 1e4 it would
  have produced 714,000 partitions, which is unusable. The partition key
  reuses the name at the `1e7` granularity that works, and `block_size`
  is recorded in `_index_meta.parquet` for the query side to recompute
  with.

### Indexes are written sorted

- **[`build_corpus_index()`](https://openalexpro.github.io/openalexSnapshot/reference/build_corpus_index.md)
  now sorts `<dataset>_id_idx.parquet` by `(id_block, id)`**, and
  [`lookup_by_id()`](https://openalexpro.github.io/openalexSnapshot/reference/lookup_by_id.md)
  filters on `id_block` before `id`. Previously the index was unsorted,
  so every lookup scanned the whole file – 1.87 s per call on the real
  7.29 GB works index, four calls per snowball. The `id_block` column
  existed and was documented for precisely this purpose but nothing ever
  used it.

  Existing indexes are not sorted; rebuild with `overwrite = TRUE` to
  benefit. An unsorted index still returns correct results, just slowly.

- **`backend = "auto"` resolves to `"r"`, and `backend = "rust"` is
  deprecated** (warning once per session, removal in a future release).
  The R builder writes a sorted index and supports
  `columns`/`add_columns`; the Rust builder does neither, so preferring
  it whenever the compiled library happened to be loaded silently
  produced a worse index.

  `snapshot_to_parquet()` is unaffected and remains Rust-only – there is
  no R implementation of it to fall back to.

### Design change: pure R by default, Rust as an optional accelerator

- **The “Rust-only, no pure-R fallback” decision recorded in 0.0.0.9000
  is retracted.** Part 4 of the ecosystem `compatibility_report.md`
  measured the actual benefit: for `index` and `extract` the work is
  parquet decode and write rather than computation, a single DuckDB
  thread already saturates the pipeline, and the corpus lives on an
  external volume where cold I/O dominates and is language-neutral. The
  expected Rust advantage is ~1.0-1.5x. `enrich` was the one genuine win
  (~10x), and moving enrichment from download-time to extract-time
  removes that step in batch form entirely.

- [`build_corpus_index()`](https://openalexpro.github.io/openalexSnapshot/reference/build_corpus_index.md)
  and
  [`lookup_by_id()`](https://openalexpro.github.io/openalexSnapshot/reference/lookup_by_id.md)
  gain `backend = c("auto", "r", "rust")`. `"auto"` (the default) uses
  the compiled library when it is loaded and pure R otherwise, so
  **existing behaviour is unchanged**. `"r"` is always available and is
  what CI exercises.

- [`lookup_by_id()`](https://openalexpro.github.io/openalexSnapshot/reference/lookup_by_id.md)
  gains `columns =` (column projection) and `add_columns =` (inject
  constant columns). Both were impossible on the Rust path, which does
  `SELECT *`; projection matters when reading 2 of 51 columns from a
  corpus of nested structs.

- `snapshot_to_parquet()` remains **Rust-only**. It is the hardest to
  port, it is not on the critical path, and the official OpenAlex
  snapshot is now published natively in parquet, making JSON conversion
  a legacy path.

- `DESCRIPTION` previously claimed “a pure-R/DuckDB fallback is included
  for environments without a Rust toolchain”, which was not true of the
  shipped code. It is now accurate. `SystemRequirements` records that
  Rust is needed only for `snapshot_to_parquet()`.

- Added the missing `VignetteBuilder: quarto` — the two `.qmd` vignettes
  could not previously be built.

## openalexSnapshot 0.0.0.9000

- Package created. Snapshot conversion (`snapshot_to_parquet()`), corpus
  indexing
  ([`build_corpus_index()`](https://openalexpro.github.io/openalexSnapshot/reference/build_corpus_index.md)),
  and ID-based record extraction
  ([`lookup_by_id()`](https://openalexpro.github.io/openalexSnapshot/reference/lookup_by_id.md))
  have been split out of **openalexPro** into this dedicated package.
  Function signatures are preserved from the original openalexPro
  versions.
- **Rust-only design**: no pure-R fallback is planned. Installation
  friction is addressed by pre-compiled r-universe binaries rather than
  a second implementation. Only package developers need a Rust
  toolchain. **Retracted in 0.1.0** — see below.
- Rust back-end (`openalex-core` via extendr) wired up; all three
  functions delegate to compiled Rust code.
