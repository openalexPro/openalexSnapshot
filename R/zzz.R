.onLoad <- function(libname, pkgname) {
  openalexEcosystemCore::eco_register(
    "openalexSnapshot",
    check_index_staleness = openalexEcosystemCore::eco_setting(
      TRUE,
      openalexEcosystemCore::eco_is_flag,
      "Warn when a citation index looks out of step with its corpus"
    )
  )
}
