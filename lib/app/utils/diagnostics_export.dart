// One-tap redacted diagnostics export.
//
// Why: connection failures on the user's device kept coming back as
// screenshots of a generic error — the core log tail was cut off by
// the alert dialog's 1024-char truncation and never reached us, so
// every round was a guess. This builds a clipboard-ready report the
// user can paste back: version/state, a WHITELIST summary of the
// generated core config (outbound/transport counts, route final,
// DNS structure — never uuid/password/token/secret values), the
// core log tail and the app log tail, all redacted.
import 'dart:convert';
import 'dart:io';

import 'package:karing/app/local_services/vpn_service.dart';
import 'package:karing/app/modules/service_group_engine.dart';
import 'package:karing/app/modules/usque_manager.dart';
import 'package:karing/app/modules/setting_manager.dart';
import 'package:karing/app/utils/service_groups.dart';
import 'package:karing/app/utils/app_utils.dart';
import 'package:karing/app/utils/path_utils.dart';
import 'package:vpn_service/vpn_service.dart';

class DiagnosticsExport {
  static final RegExp _uuid = RegExp(
    r'[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}',
  );
  static final RegExp _longToken = RegExp(r'[A-Za-z0-9_\-]{32,}');
  static final RegExp _urlQuery = RegExp(r'(https?://[^\s?]+)\?[^\s]*');
  static final RegExp _kvSecret = RegExp(
    r'(password|passwd|secret|token|access_token|uuid|private_key|pre_shared_key|authorization|cookie|client_key|certificate|jwt)(\s*[:=]\s*)\S+',
    caseSensitive: false,
  );

  /// Redact one log line / free text. Keeps structure readable:
  /// UUIDs, long token runs, URL queries and key=value secrets go.
  static String redact(String text) {
    var out = text.replaceAll(_uuid, '<uuid>');
    out = out.replaceAllMapped(
      _kvSecret,
      (m) => '${m.group(1)}${m.group(2)}<redacted>',
    );
    out = out.replaceAllMapped(_urlQuery, (m) => '${m.group(1)}?<redacted>');
    out = out.replaceAllMapped(_longToken, (m) {
      final s = m.group(0)!;
      // Keep plain words / hostnames readable; only mask runs that
      // mix letters and digits like a token.
      final hasDigit = s.contains(RegExp(r'[0-9]'));
      final hasLetter = s.contains(RegExp(r'[A-Za-z]'));
      return (hasDigit && hasLetter) ? '<token>' : s;
    });
    return out;
  }

  static String _hostOnly(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return '<invalid-url>';
    return uri.host;
  }

  /// Whitelist summary of the generated sing-box config. Pure
  /// function of the decoded JSON so it is unit-testable with a
  /// synthetic config carrying fake secrets.
  static String summarizeConfig(Map<String, dynamic> config) {
    final lines = <String>[];
    final outbounds = (config['outbounds'] as List?) ?? const [];
    final typeCounts = <String, int>{};
    final transportCounts = <String, int>{};
    var tlsCount = 0;
    var realityCount = 0;
    var flowCount = 0;
    var detourCount = 0;
    final servers = <String>{};
    final ports = <String, int>{};
    for (final entry in outbounds) {
      if (entry is! Map) continue;
      final type = entry['type']?.toString() ?? '?';
      typeCounts[type] = (typeCounts[type] ?? 0) + 1;
      if (type == 'urltest' || type == 'selector') {
        final members = (entry['outbounds'] as List?)?.length ?? 0;
        lines.add(
          'group ${entry['tag']}: type=$type members=$members '
          'url_host=${_hostOnly(entry['url']?.toString() ?? '')} '
          'interval=${entry['interval']}',
        );
        continue;
      }
      final transport = entry['transport'];
      final transportType = transport is Map
          ? (transport['type']?.toString() ?? '?')
          : 'tcp(none)';
      transportCounts[transportType] =
          (transportCounts[transportType] ?? 0) + 1;
      final tls = entry['tls'];
      if (tls is Map && tls['enabled'] == true) {
        tlsCount++;
        if (tls['reality'] is Map) realityCount++;
      }
      if ((entry['flow']?.toString() ?? '').isNotEmpty) flowCount++;
      if ((entry['detour']?.toString() ?? '').isNotEmpty) detourCount++;
      final server = entry['server']?.toString() ?? '';
      if (server.isNotEmpty) servers.add(server);
      final port = entry['server_port']?.toString() ?? '';
      if (port.isNotEmpty) ports[port] = (ports[port] ?? 0) + 1;
    }
    String counts(Map<String, int> m) {
      final keys = m.keys.toList()..sort();
      return keys.map((k) => '$k=${m[k]}').join(' ');
    }

    lines.add(
      'outbounds total=${outbounds.length} types: ${counts(typeCounts)}',
    );
    lines.add('transports: ${counts(transportCounts)}');
    lines.add(
      'tls=$tlsCount reality=$realityCount flow=$flowCount '
      'detour=$detourCount distinct_servers=${servers.length} '
      'ports: ${counts(ports)}',
    );
    final endpoints = (config['endpoints'] as List?) ?? const [];
    if (endpoints.isNotEmpty) {
      final epTypes = <String, int>{};
      for (final entry in endpoints) {
        if (entry is Map) {
          final t = entry['type']?.toString() ?? '?';
          epTypes[t] = (epTypes[t] ?? 0) + 1;
        }
      }
      // Tags/kinds only: endpoint credentials never leave the device.
      lines.add(
        'endpoints total=${endpoints.length} types: ${counts(epTypes)} '
        'tags: ${endpoints.whereType<Map>().map((e) => e['tag']).join(' ')}',
      );
    }
    final route = config['route'];
    if (route is Map) {
      final rules = (route['rules'] as List?) ?? const [];
      final ruleSets = (route['rule_set'] as List?) ?? const [];
      final rsTypes = <String, int>{};
      for (final rs in ruleSets) {
        if (rs is Map) {
          final t = rs['type']?.toString() ?? '?';
          rsTypes[t] = (rsTypes[t] ?? 0) + 1;
        }
      }
      lines.add(
        'route.final=${route['final']} rules=${rules.length} '
        'rule_set=${ruleSets.length} (${counts(rsTypes)}) '
        'default_domain_resolver=${route['default_domain_resolver']} '
        'auto_detect_interface=${route['auto_detect_interface']}',
      );
      // First matching rule for a probe domain is what decides the
      // exit; list rule outbound sequence (tags only, no domains
      // beyond rule kinds) so routing can be checked from the paste.
      final seq = <String>[];
      for (final rule in rules) {
        if (rule is! Map) continue;
        final action = rule['action']?.toString();
        final outbound = rule['outbound']?.toString();
        final kinds = rule.keys
            .where((k) => k != 'outbound' && k != 'action')
            .join('+');
        seq.add('${action ?? outbound ?? '?'}[$kinds]');
      }
      lines.add('route.rules sequence: ${seq.join(' -> ')}');
    }
    final dns = config['dns'];
    if (dns is Map) {
      final serversList = (dns['servers'] as List?) ?? const [];
      final desc = <String>[];
      for (final s in serversList) {
        if (s is! Map) continue;
        final addr = s['server']?.toString() ?? '';
        desc.add(
          '${s['tag']}:${s['type']}'
          '${addr.isEmpty ? '' : '@${_hostOnly(addr.contains('://') ? addr : 'udp://$addr')}'}'
          '${(s['detour']?.toString() ?? '').isEmpty ? '' : ' via ${s['detour']}'}',
        );
      }
      lines.add(
        'dns.final=${dns['final']} strategy=${dns['strategy']} '
        'rules=${(dns['rules'] as List?)?.length ?? 0} '
        'servers=[${desc.join(', ')}]',
      );
      final dnsRules = (dns['rules'] as List?) ?? const [];
      lines.add(
        'dns.rules: ${dnsRules.map((r) => r is Map ? '${r.keys.where((k) => k != 'server').join('+')}->${r['server']}' : '?').join(' | ')}',
      );
    }
    final inbounds = (config['inbounds'] as List?) ?? const [];
    lines.add(
      'inbounds: ${inbounds.whereType<Map>().map((i) => '${i['type']}:${i['tag']}:${i['listen_port'] ?? ''}').join(' ')}',
    );
    final experimental = config['experimental'];
    if (experimental is Map && experimental['clash_api'] is Map) {
      final clash = experimental['clash_api'] as Map;
      lines.add(
        'clash_api external_controller=${clash['external_controller']} '
        'secret_present=${(clash['secret']?.toString() ?? '').isNotEmpty}',
      );
    }
    final log = config['log'];
    if (log is Map) lines.add('log.level=${log['level']}');
    return lines.join('\n');
  }

  static Future<String> build() async {
    final buf = StringBuffer();
    buf.writeln('=== EasyLink diagnostics ===');
    buf.writeln(
      'version=${AppUtils.getDisplayVersion()} build=${AppUtils.getBuildinVersion()} os=${Platform.operatingSystem} '
      '${Platform.operatingSystemVersion} time=${DateTime.now().toIso8601String()}',
    );
    try {
      final state = await VPNService.getState();
      buf.writeln('vpn_state=$state');
    } catch (e) {
      buf.writeln('vpn_state=<error: $e>');
    }
    final outcome = VPNService.lastValidationOutcome;
    if (outcome != null) {
      buf.writeln(
        'last_validation ok=${outcome.ok} category=${outcome.category} '
        'message=${redact(outcome.message)}',
      );
      for (final attempt in outcome.attempts) {
        buf.writeln('validation_attempt ${redact(attempt.toString())}');
      }
    }
    if (VPNService.selectorSwitchLog.isNotEmpty) {
      buf.writeln('--- selector switches (no core restart) ---');
      for (final entry in VPNService.selectorSwitchLog) {
        buf.writeln(redact(entry));
      }
    }
    try {
      final setting = SettingManager.getConfig();
      final pool = setting.exitPool;
      buf.writeln('--- service groups / exit pool (no credentials) ---');
      buf.writeln(
        'exit_pool home_enabled=${pool.homeEnabled} home_slots=${pool.homeSlots.length} '
        'warp_free=${pool.warpFree != null}/${pool.warpFreeEnabled} '
        'warp_team=${pool.warpTeam != null}/${pool.warpTeamEnabled} '
        'proton=${pool.protonExits.map((p) => '${p.label}:${p.enabled}').join(',')}',
      );
      final usque = UsqueManager.instance;
      buf.writeln(
        'masque enabled=${pool.masqueEnabled} use_team=${pool.masqueUseTeam} '
        'free_registered=${pool.masqueFreeRegistered} '
        'team_registered=${pool.masqueTeamRegistered} '
        'running=${usque.running} port=${usque.port} '
        'restarts=${usque.consecutiveRestarts} '
        'last_error=${redact(usque.lastError)}',
      );
      if (usque.logTail.isNotEmpty) {
        buf.writeln('--- usque log tail (redacted) ---');
        for (final line in usque.logTail) {
          buf.writeln(redact(line));
        }
      }
      for (final status in await ServiceGroupEngine.statuses()) {
        buf.writeln(
          'group ${status.group.id} enabled=${status.group.enabled} '
          'streaming=${status.group.streaming} region=${status.group.region} '
          'current=${status.currentLabel} kind=${status.currentKind?.key} '
          'latency=${status.latencyMs} bw=${status.bandwidthMbps} '
          'note=${status.note} '
          'last_switch=${ServiceGroupEngine.lastSwitchReason(status.group.id) ?? ''}',
        );
      }
    } catch (e) {
      buf.writeln('service groups summary failed: $e');
    }
    buf.writeln('--- generated config summary (whitelist) ---');
    try {
      final path = await PathUtils.serviceCoreConfigFilePath();
      final file = File(path);
      if (await file.exists()) {
        final stat = await file.stat();
        buf.writeln('config_file_modified=${stat.modified.toIso8601String()}');
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map<String, dynamic>) {
          buf.writeln(summarizeConfig(decoded));
        } else {
          buf.writeln('config file is not a JSON object');
        }
      } else {
        buf.writeln('config file does not exist yet (never connected)');
      }
    } catch (e) {
      buf.writeln('config summary failed: $e');
    }
    buf.writeln('--- core log tail ---');
    try {
      final tail = await FlutterVpnService.getCoreLogTail(maxLines: 300);
      buf.writeln(
        tail.trim().isEmpty
            ? '(empty: core not started or process restarted)'
            : redact(tail),
      );
    } catch (e) {
      buf.writeln('(core log unavailable: $e)');
    }
    buf.writeln('--- app log tail ---');
    try {
      final path = await PathUtils.logFilePath();
      final file = File(path);
      if (await file.exists()) {
        final lines = await file.readAsLines();
        final shown = lines.length > 100
            ? lines.sublist(lines.length - 100)
            : lines;
        buf.writeln(redact(shown.join('\n')));
      } else {
        buf.writeln('(no app log file)');
      }
    } catch (e) {
      buf.writeln('(app log unavailable: $e)');
    }
    return buf.toString();
  }
}
