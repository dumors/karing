import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:karing/app/modules/server_manager.dart';
import 'package:karing/app/runtime/return_result.dart';
import 'package:karing/app/utils/log.dart';
import 'package:karing/app/utils/proxy_conf_utils.dart';

/// Custom diversion (routing) rules in the import/export/preset shape:
/// a list of rule groups, each with a preset outbound choice
/// ([kDirect] / [kBlock] / [kUrltest] / [kCurrentSelected] / [kNone])
/// and an on/off switch. This is the format of
/// `assets/datas/preset/*.json` and of exported
/// `diversion_rules_custom.json` files.
class DiversionCustomRules {
  static const String kDirect = 'direct';
  static const String kBlock = 'block';
  static const String kUrltest = 'urltest';
  static const String kCurrentSelected = 'currentSelected';
  static const String kNone = '';

  List<DiversionRulesGroup> rules = [];

  DiversionCustomRules();

  Map<String, dynamic> toJson() => {
    'rules': rules.map((DiversionRulesGroup e) => e.toJson()).toList(),
  };

  void fromJson(Map<String, dynamic>? map) {
    rules = [];
    if (map == null) {
      return;
    }
    final dynamic list = map['rules'];
    if (list is List) {
      for (final dynamic item in list) {
        if (item is Map) {
          final DiversionRulesGroup rule = DiversionRulesGroup();
          rule.fromJson(Map<String, dynamic>.from(item));
          rules.add(rule);
        }
      }
    }
  }

  static DiversionCustomRules fromJsonStatic(Map<String, dynamic>? map) {
    final DiversionCustomRules result = DiversionCustomRules();
    result.fromJson(map);
    return result;
  }

  /// Load rules from an exported JSON file.
  static Future<ReturnResult<DiversionCustomRules>> getFromFile(
    String filePath,
  ) async {
    try {
      final String content = await File(filePath).readAsString();
      final dynamic decoded = jsonDecode(content);
      if (decoded is Map) {
        return ReturnResult<DiversionCustomRules>(
          data: fromJsonStatic(Map<String, dynamic>.from(decoded)),
        );
      }
      if (decoded is List) {
        return ReturnResult<DiversionCustomRules>(
          data: fromJsonStatic({'rules': decoded}),
        );
      }
      return ReturnResult<DiversionCustomRules>(
        error: ReturnResultError('invalid rules file', report: false),
      );
    } catch (err, stacktrace) {
      return ReturnResult<DiversionCustomRules>(
        error: ReturnResultError(
          err.toString(),
          report: false,
          stacktrace: stacktrace,
        ),
      );
    }
  }

  static String _outboundOf(DiversionGroupSetting setting) {
    if (setting.serverGroupId == ServerManager.getDirectGroupId()) {
      return kDirect;
    }
    if (setting.serverGroupId == ServerManager.getBlockGroupId()) {
      return kBlock;
    }
    if (setting.serverGroupId == ServerManager.getUrltestGroupId()) {
      return kUrltest;
    }
    if (setting.serverGroupId == ServerManager.getCurrentSelectedGroupId()) {
      return kCurrentSelected;
    }
    return kNone;
  }

  /// Snapshot the current custom diversion groups for export. A group
  /// counts as enabled when it has a diversion setting pointing at an
  /// outbound.
  static DiversionCustomRules exportRules() {
    final DiversionCustomRules result = DiversionCustomRules();
    final ServerDiversionGroupItem custom =
        ServerManager.getDiversionCustomGroup();
    final List<DiversionGroupSetting> settings =
        ServerManager.getUse().diversionGroup;
    for (final DiversionRulesGroup group in custom.groups) {
      final DiversionRulesGroup rule = group.clone();
      rule.enable = false;
      rule.outbound = kNone;
      for (final DiversionGroupSetting setting in settings) {
        if (setting.diversionGroupId == ServerManager.getCustomGroupId() &&
            setting.diversionName == group.name) {
          rule.outbound = _outboundOf(setting);
          rule.enable = rule.outbound != kNone;
          break;
        }
      }
      result.rules.add(rule);
    }
    return result;
  }

  /// Apply imported / preset rules: enabled rules become custom
  /// diversion groups with a setting that routes them to the chosen
  /// outbound. With [removeOld] the previous custom groups and their
  /// settings are dropped first; otherwise same-named groups are
  /// replaced in place.
  static Future<void> importRules(
    DiversionCustomRules rules, {
    required bool removeOld,
  }) async {
    final ServerDiversionGroupItem custom =
        ServerManager.getDiversionCustomGroup();
    final ServerUse use = ServerManager.getUse();
    if (removeOld) {
      custom.groups.clear();
      use.diversionGroup.removeWhere(
        (DiversionGroupSetting e) =>
            e.diversionGroupId == ServerManager.getCustomGroupId(),
      );
    }
    for (final DiversionRulesGroup rule in rules.rules) {
      if (!rule.enable || rule.outbound == kNone || rule.name.isEmpty) {
        continue;
      }
      final DiversionRulesGroup group = rule.clone();
      final int existing = custom.groups.indexWhere(
        (DiversionRulesGroup e) => e.name == group.name,
      );
      if (existing >= 0) {
        group.index = custom.groups[existing].index;
        custom.groups[existing] = group;
      } else {
        group.index = custom.groups.length;
        custom.groups.add(group);
      }

      DiversionGroupSetting? setting;
      for (final DiversionGroupSetting item in use.diversionGroup) {
        if (item.diversionGroupId == ServerManager.getCustomGroupId() &&
            item.diversionName == group.name) {
          setting = item;
          break;
        }
      }
      setting ??= DiversionGroupSetting()
        ..diversionGroupId = ServerManager.getCustomGroupId()
        ..diversionName = group.name;
      switch (rule.outbound) {
        case kDirect:
          setting.serverGroupId = ServerManager.getDirect().groupid;
          setting.serverName = ServerManager.getDirect().tag;
          break;
        case kBlock:
          setting.serverGroupId = ServerManager.getBlock().groupid;
          setting.serverName = ServerManager.getBlock().tag;
          break;
        case kUrltest:
          setting.serverGroupId = ServerManager.getUrltest().groupid;
          setting.serverName = ServerManager.getUrltest().tag;
          break;
        case kCurrentSelected:
        default:
          setting.serverGroupId = ServerManager.getByCurrentSelected().groupid;
          setting.serverName = ServerManager.getByCurrentSelected().tag;
          break;
      }
      if (!use.diversionGroup.contains(setting)) {
        use.diversionGroup.add(setting);
      }
    }
    await ServerManager.saveDiversionGroupConfig();
    await ServerManager.saveUse();
  }
}

/// Region presets shipped in `assets/datas/preset/`.
class DiversionCustomRulesPreset {
  DiversionCustomRulesPreset._();

  static Future<DiversionCustomRules?> getPreset(String regionCode) async {
    final String region = regionCode.trim().toLowerCase();
    for (final String name in [region, 'default']) {
      if (name.isEmpty) {
        continue;
      }
      try {
        final String content = await rootBundle.loadString(
          'assets/datas/preset/$name.json',
        );
        final dynamic decoded = jsonDecode(content);
        if (decoded is Map) {
          return DiversionCustomRules.fromJsonStatic(
            Map<String, dynamic>.from(decoded),
          );
        }
      } catch (err) {
        Log.w('DiversionCustomRulesPreset $name exception: $err');
      }
    }
    return null;
  }
}
