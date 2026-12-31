enum FileSortOrder {
  newestFirst,
  oldestFirst,
  filenameAscending,
  filenameDescending;

  bool get ascending => this == oldestFirst || this == filenameAscending;

  bool get isFilename =>
      this == filenameAscending || this == filenameDescending;
}
