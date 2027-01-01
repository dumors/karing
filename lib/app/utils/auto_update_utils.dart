import 'package:karing/app/modules/remote_config.dart';
import 'package:karing/app/runtime/return_result.dart';

/// One downloadable build from the update feed.
class AutoupdateItem {
  String platform = '';
  String version = '';
  String url = '';
  String sha256 = '';
  List<String> updateChannel = [];
  List<String> channels = [];
  List<String> abis = [];

  static List<String> _stringList(dynamic value) {
    if (value is List) {
      return value.map((dynamic e) => e.toString()).toList();
    }
    if (value is String && value.isNotEmpty) {
      return value
          .split(',')
          .map((String e) => e.trim())
          .where((String e) => e.isNotEmpty)
          .toList();
    }
    return [];
  }

  void fromJson(Map<String, dynamic>? map) {
    if (map == null) {
      return;
    }
    platform = map['platform']?.toString() ?? '';
    version = map['version']?.toString() ?? '';
    url = map['url']?.toString() ?? '';
    sha256 = map['sha256']?.toString() ?? '';
    updateChannel = _stringList(map['update_channel'] ?? map['updateChannel']);
    channels = _stringList(map['channels'] ?? map['channel']);
    abis = _stringList(map['abis'] ?? map['abi']);
  }

  Map<String, dynamic> toJson() => {
    'platform': platform,
    'version': version,
    'url': url,
    'sha256': sha256,
    'update_channel': updateChannel,
    'channels': channels,
    'abis': abis,
  };
}

/// Update / remote-config fetching.
///
/// This fork does not talk to the upstream update or remote-config
/// servers: [getAutoupdate] reports "no updates" and
/// [getRemoteConfig] fails, which makes the managers keep their local
/// configuration and retry later. The [AutoupdateItem] model is kept so
/// a self-hosted update feed can be wired in later.
class AutoupdateUtils {
  AutoupdateUtils._();

  static Future<ReturnResult<List<AutoupdateItem>>> getAutoupdate(
    bool body,
    bool checkByProxy,
  ) async {
    return ReturnResult<List<AutoupdateItem>>(data: []);
  }

  static Future<ReturnResult<RemoteConfig>> getRemoteConfig(
    bool checkByProxy,
  ) async {
    return ReturnResult<RemoteConfig>(
      error: ReturnResultError(
        'remote config is disabled in this build',
        report: false,
      ),
    );
  }
}
