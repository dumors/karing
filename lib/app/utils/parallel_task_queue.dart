import 'dart:async';
import 'dart:collection';

/// Runs asynchronous tasks over a list of items with bounded concurrency.
///
/// Construct with the worker, a progress callback, the maximum number of
/// parallel workers and an initial task list; then [addTasks] + [run].
/// The progress callback receives `(item, left, total, start, finish)`:
/// `start` is true when an item begins, and a final call with
/// `finish == true` (item == null) fires once the queue drains.
/// [cancel] drops queued items; running ones finish but no further items
/// start and no finish callback fires.
class ParallelTaskQueue<T> {
  ParallelTaskQueue(
    this._worker,
    this._onProgress,
    this._maxParallel,
    List<T> tasks,
  ) : _queue = Queue.of(tasks),
      _total = tasks.length;

  final Future<T> Function(T item) _worker;
  final void Function(T? item, int left, int total, bool start, bool finish)
  _onProgress;
  final int _maxParallel;

  final Queue<T> _queue;
  final Set<T> _running = {};
  int _total;
  bool _started = false;
  bool _cancelled = false;
  bool _finished = false;

  void addTasks(List<T> tasks) {
    _queue.addAll(tasks);
    _total += tasks.length;
  }

  /// Whether [item] is currently being processed.
  bool running(T item) => _running.contains(item);

  bool hasTask(T item) => _running.contains(item) || _queue.contains(item);

  int get left => _queue.length + _running.length;
  int get total => _total;

  void cancel() {
    _cancelled = true;
    _queue.clear();
  }

  void run() {
    if (_started) {
      // Already running: newly added tasks are picked up by the pump.
      _pump();
      return;
    }
    _started = true;
    _pump();
  }

  void _pump() {
    if (_cancelled || _finished) {
      return;
    }
    while (_running.length < _maxParallel && _queue.isNotEmpty) {
      final item = _queue.removeFirst();
      _running.add(item);
      _onProgress(item, left, _total, true, false);
      _runOne(item);
    }
    if (_queue.isEmpty && _running.isEmpty && !_finished) {
      _finished = true;
      _onProgress(null, 0, _total, false, true);
    }
  }

  Future<void> _runOne(T item) async {
    try {
      await _worker(item);
    } catch (_) {
      // A failing item must not stall the queue; workers report their own
      // errors through the maps they close over.
    }
    _running.remove(item);
    if (_cancelled) {
      return;
    }
    _onProgress(item, left, _total, false, false);
    _pump();
  }
}
