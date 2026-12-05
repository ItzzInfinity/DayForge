/// FNV-1a, 32-bit. `String.hashCode` is not stable across runs, and these
/// values end up persisted (Android notification ids and channel ids), so
/// the same input must always give the same output.
int fnv1a32(String value) {
  var hash = 0x811c9dc5;
  for (final unit in value.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash;
}
