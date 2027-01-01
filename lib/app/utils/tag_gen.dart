/// Generates unique tags/names against a set of already-used ones.
///
/// Seed it with the existing names (`tags: {name: count}`); [gen] returns
/// the requested name unchanged when free, otherwise appends ` 1`, ` 2`,
/// ... until it is unique, and remembers every name it hands out. Used
/// when merging subscription groups (node tags must stay unique) and when
/// creating a new group with a default name.
class TagGen {
  TagGen({Map<String, int>? tags}) : _tags = Map.of(tags ?? const {});

  final Map<String, int> _tags;

  String gen(String tag) {
    final base = tag.isEmpty ? 'tag' : tag;
    if (!_tags.containsKey(base)) {
      _tags[base] = 1;
      return base;
    }
    var index = _tags[base]! + 1;
    var candidate = '$base $index';
    while (_tags.containsKey(candidate)) {
      index++;
      candidate = '$base $index';
    }
    _tags[base] = index;
    _tags[candidate] = 1;
    return candidate;
  }

  /// Whether [tag] is already taken.
  bool contains(String tag) => _tags.containsKey(tag);
}
