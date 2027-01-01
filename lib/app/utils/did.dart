import 'package:karing/app/utils/local_storage.dart';
import 'package:uuid/uuid.dart';

/// Anonymous device id: a random UUID generated once and kept in secure
/// storage. It identifies this install to provider/remote-config
/// endpoints; it is not derived from any hardware identifier.
class Did {
  Did._();

  static const String _kDidKey = 'did';
  static const Uuid _uuid = Uuid();

  static String? _did;
  static bool? _firstTime;

  static String newUUID() => _uuid.v4();

  static Future<void> _ensure() async {
    if (_did != null) {
      return;
    }
    final stored = await LocalStorage.read(_kDidKey);
    if (stored != null && stored.isNotEmpty) {
      _did = stored;
      _firstTime = false;
    } else {
      _did = newUUID();
      _firstTime = true;
      await LocalStorage.write(_kDidKey, _did!);
    }
  }

  static Future<String> getDid() async {
    await _ensure();
    return _did!;
  }

  /// True only on the first launch after install (the launch that created
  /// the device id), and only for the first caller that asks.
  static Future<bool> getFirstTime() async {
    await _ensure();
    final first = _firstTime ?? false;
    _firstTime = false;
    return first;
  }
}
