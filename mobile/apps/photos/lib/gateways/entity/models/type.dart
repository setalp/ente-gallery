enum EntityType { location, cgroup, unknown }

EntityType entityTypeFromString(String type) {
  return EntityType.values.firstWhere(
    (e) => e.name == type,
    orElse: () => EntityType.unknown,
  );
}
