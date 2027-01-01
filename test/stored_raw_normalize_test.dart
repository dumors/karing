// Stored-raw re-normalization at config generation.
//
// Subscriptions imported by an older build keep their old parsed
// raw across upgrades — parser fixes never re-run on them. The
// user's real-device failure (all CF-style vless+ws nodes failing
// delay after the parser fix shipped) is exactly that shape:
// stored raw with only WS Host (no SNI), h2 ALPN, ?ed= in path.
// buildOutbound must normalize whatever raw it is handed.
import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/local_services/connection_validator.dart';
import 'package:karing/app/utils/proxy_conf_utils.dart';
import 'package:karing/app/utils/singbox_config_builder.dart';

ProxyConfig storedNode(Map<String, dynamic> raw) {
  final node = ProxyConfig();
  node.tag = 'stored-cf-node';
  node.type = 'vless';
  node.groupid = 'group-1';
  node.server = 'preferred.example.net';
  node.serverport = 443;
  node.raw = raw;
  return node;
}

void main() {
  trafficProbeTests();
  test('stored raw with only WS Host gains SNI at generation', () {
    final node = storedNode({
      'type': 'vless',
      'tag': 'stored-cf-node',
      'server': 'preferred.example.net',
      'server_port': 443,
      'uuid': '00000000-0000-4000-8000-000000000001',
      'tls': {
        'enabled': true,
        // Old parse: no server_name at all, h2 ALPN left in.
        'alpn': ['h2', 'http/1.1'],
      },
      'transport': {
        'type': 'ws',
        'path': '/?ed=2048',
        'headers': {'Host': 'worker.example.com'},
      },
    });
    final outbound =
        SingboxConfigBuilder.buildOutbound(node) as Map<String, dynamic>;
    final tls = outbound['tls'] as Map;
    final transport = outbound['transport'] as Map;
    expect(tls['server_name'], 'worker.example.com');
    expect(tls['alpn'], ['http/1.1']);
    expect(transport['path'], '/');
    expect(transport['max_early_data'], 2048);
    // Persisted raw must not be mutated in place.
    expect((node.raw['tls'] as Map).containsKey('server_name'), isFalse);
    expect((node.raw['transport'] as Map)['path'], '/?ed=2048');
  });

  test('stored raw with only SNI gains WS Host at generation', () {
    final node = storedNode({
      'type': 'vless',
      'server': 'preferred.example.net',
      'server_port': 443,
      'uuid': '00000000-0000-4000-8000-000000000001',
      'tls': {'enabled': true, 'server_name': 'worker.example.com'},
      'transport': {'type': 'ws', 'path': '/ws'},
    });
    final outbound =
        SingboxConfigBuilder.buildOutbound(node) as Map<String, dynamic>;
    final transport = outbound['transport'] as Map;
    expect((transport['headers'] as Map)['Host'], 'worker.example.com');
  });

  test('failure message truncates candidate list for screenshots', () async {
    final validator = ConnectionValidator(
      probe: (tag, url, timeout) async => ProbeResult(
        tag: tag,
        targetUrl: url,
        ok: false,
        category: ConnectionFailureCategory.unknown,
        detail: 'x' * 400,
      ),
      pin: (_) async => null,
    );
    final outcome = await validator.validate(
      const ValidationRequest(
        mode: ValidationMode.auto,
        candidates: ['n1', 'n2', 'n3', 'n4', 'n5', 'n6'],
        targetUrl: 'https://www.youtube.com/',
        classifyTargetUrl: null,
      ),
    );
    expect(outcome.ok, isFalse);
    expect(outcome.message, contains('等共 6 个候选节点'));
    expect(outcome.message, isNot(contains('n5:')));
    // Detail clipped: no 400-char run survives.
    expect(outcome.message.contains('x' * 200), isFalse);
  });
}

void trafficProbeTests() {
  test('traffic probe pass wins even when every delay fails', () async {
    var delayCalls = 0;
    final validator = ConnectionValidator(
      probe: (tag, url, timeout) async {
        delayCalls++;
        return ProbeResult.failure(tag, url, 'An error occurred in the delay test');
      },
      trafficProbe: (url, timeout) async =>
          ProbeResult.success('实际流量', url, 742),
      pin: (_) async => null,
    );
    final outcome = await validator.validate(
      const ValidationRequest(
        mode: ValidationMode.auto,
        candidates: ['n1', 'n2'],
        currentPick: 'n1',
        targetUrl: 'https://www.youtube.com/',
        classifyTargetUrl: null,
      ),
    );
    expect(outcome.ok, isTrue);
    expect(outcome.validatedTag, 'n1');
    expect(delayCalls, 0);
  });
}
