/// Local editor buffers that must be saved before an agent edits their files.
/// Workspaces register live queries so edits, saves and closed tabs cannot
/// leave stale dirty flags behind.
class UnsavedFiles {
  static final Set<bool Function(String)> _queries = {};
  static void register(bool Function(String) query) => _queries.add(query);
  static void unregister(bool Function(String) query) => _queries.remove(query);
  static bool contains(String path) => _queries.any((query) => query(path));
}
