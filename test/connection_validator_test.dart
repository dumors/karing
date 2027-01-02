// Real-site validation orchestration tests. Probe/pin are mocked;
// no live core, no real subscription.
import 'package:flutter_test/flutter_test.dart';
import 'package:karing/app/local_services/connection_validator.dart';

const target = 'https://www.youtube.com/';

/// Scripted probe: tag -> queue of results (last one repeats).
class FakeProbe {
  FakeProbe(this.script);
  final Map<String, List<ProbeResult>> script;
  final List<String> probedTags = [];
  final List<String> probedTargets = [];

  Future<ProbeResult> call(String tag, String url, Duration timeout) async {
    probedTags.add(tag);
    probedTargets.add(url);
    final queue = script[tag] ?? script['*'];
    if (queue == null || queue.isEmpty) {
      return ProbeResult.failure(tag, url, 'i/o timeout');
    }
    final result = queue.length == 1 ? queue.first : queue.removeAt(0);
    // Re-stamp with the actual tag/url probed.
    return ProbeResult(
      tag: tag,
      targetUrl: url,
      ok: result.ok,
      delayMs: result.delayMs,
      category: result.category,
      detail: result.detail,
    );
  }
}

ProbeResult ok([int ms = 120]) => ProbeResult.success('x', target, ms);
ProbeResult fail(String detail) => ProbeResult.failure('x', target, detail);

ConnectionValidator validator(
  FakeProbe probe, {
  PinCandidate? pin,
  List<String>? pinned,
}) => ConnectionValidator(
  probe: probe.call,
  pin:
      pin ??
      (pinned == null
          ? null
          : (tag) async {
              pinned.add(tag);
              return null;
            }),
  sleep: (_) async {},
);

ValidationRequest autoRequest(
  List<String> candidates, {
  String? currentPick,
  String? classifyTargetUrl,
  ValidationOptions options = const ValidationOptions(),
}) => ValidationRequest(
  mode: ValidationMode.auto,
  candidates: candidates,
  targetUrl: target,
  currentPick: currentPick,
  classifyTargetUrl: classifyTargetUrl,
  options: options,
);

void main() {
  group('classifyProbeError', () {
    test('core not running from clash_api transport failure', () {
      expect(
        classifyProbeError(
          'clash_api GET /proxies/a/delay failed (core not running?): '
          'SocketException: Connection refused',
        ),
        ConnectionFailureCategory.coreNotRunning,
      );
    });
    test('dns', () {
      expect(
        classifyProbeError('dial tcp: lookup www.youtube.com: no such host'),
        ConnectionFailureCategory.dns,
      );
      expect(
        classifyProbeError('dns query timeout'),
        ConnectionFailureCategory.dns,
      );
    });
    test('timeout', () {
      expect(
        classifyProbeError('context deadline exceeded'),
        ConnectionFailureCategory.timeout,
      );
    });
    test('exit blocked', () {
      expect(
        classifyProbeError('unexpected status: 403 Forbidden'),
        ConnectionFailureCategory.exitBlocked,
      );
      expect(
        classifyProbeError('tls handshake failure'),
        ConnectionFailureCategory.exitBlocked,
      );
    });
    test('node unreachable', () {
      expect(
        classifyProbeError('dial tcp 203.0.113.1:443: connection refused'),
        ConnectionFailureCategory.nodeUnreachable,
      );
    });
  });

  group('orderCandidates', () {
    test('fastest known first, unknown after, current pick first', () {
      final ordered = orderCandidates([
        const CandidateNode('slow', latencyMs: 900),
        const CandidateNode('unknown'),
        const CandidateNode('fast', latencyMs: 100),
        const CandidateNode('fast'), // duplicate dropped
      ], currentPick: 'slow');
      expect(ordered, ['slow', 'fast', 'unknown']);
    });
  });

  test('auto: current pick passes, no pin/reload needed', () async {
    final probe = FakeProbe({
      'a': [ok()],
    });
    final pinned = <String>[];
    final outcome = await validator(
      probe,
      pinned: pinned,
    ).validate(autoRequest(['a', 'b'], currentPick: 'a'));
    expect(outcome.ok, isTrue);
    expect(outcome.validatedTag, 'a');
    expect(outcome.pinned, isFalse);
    expect(pinned, isEmpty);
    expect(probe.probedTags, ['a']);
  });

  test('auto: failing candidate switches to next and pins it', () async {
    final probe = FakeProbe({
      'a': [fail('i/o timeout')],
      'b': [ok(200)],
    });
    final pinned = <String>[];
    final outcome = await validator(
      probe,
      pinned: pinned,
    ).validate(autoRequest(['a', 'b'], currentPick: 'a'));
    expect(outcome.ok, isTrue);
    expect(outcome.validatedTag, 'b');
    expect(outcome.pinned, isTrue);
    expect(pinned, ['b']);
    // b probed once to qualify, once more after pin/reload to confirm.
    expect(probe.probedTags, ['a', 'b', 'b']);
  });

  test('auto: unknown current pick pins the first passing candidate', () async {
    final probe = FakeProbe({
      'a': [ok()],
    });
    final pinned = <String>[];
    final outcome = await validator(
      probe,
      pinned: pinned,
    ).validate(autoRequest(['a', 'b']));
    expect(outcome.ok, isTrue);
    expect(outcome.pinned, isTrue);
    expect(pinned, ['a']);
  });

  test('auto: pinned candidate dying on reload moves to next', () async {
    final probe = FakeProbe({
      'a': [ok(), fail('i/o timeout')],
      'b': [ok()],
    });
    final pinned = <String>[];
    final outcome = await validator(
      probe,
      pinned: pinned,
    ).validate(autoRequest(['a', 'b']));
    expect(outcome.ok, isTrue);
    expect(outcome.validatedTag, 'b');
    expect(pinned, ['a', 'b']);
  });

  test('manual dead: falls back to auto candidate and says so', () async {
    final probe = FakeProbe({
      'a': [fail('i/o timeout')],
      'b': [ok()],
    });
    final pinned = <String>[];
    final outcome = await validator(probe, pinned: pinned).validate(
      const ValidationRequest(
        mode: ValidationMode.manual,
        candidates: ['a', 'b'],
        targetUrl: target,
      ),
    );
    expect(outcome.ok, isTrue);
    expect(outcome.fellBack, isTrue);
    expect(outcome.validatedTag, 'b');
    expect(outcome.message, contains('手动选择的节点已失效'));
    expect(pinned, ['b']);
  });

  test('manual alive: no fallback, no switch', () async {
    final probe = FakeProbe({
      'a': [ok()],
      'b': [ok()],
    });
    final pinned = <String>[];
    final outcome = await validator(probe, pinned: pinned).validate(
      const ValidationRequest(
        mode: ValidationMode.manual,
        candidates: ['a', 'b'],
        targetUrl: target,
      ),
    );
    expect(outcome.ok, isTrue);
    expect(outcome.fellBack, isFalse);
    expect(outcome.validatedTag, 'a');
    expect(pinned, isEmpty);
  });

  test(
    'manual + all fallbacks dead: classified failure, no fake green',
    () async {
      final probe = FakeProbe({
        'a': [fail('lookup www.youtube.com: no such host')],
        'b': [fail('lookup www.youtube.com: no such host')],
      });
      final outcome = await validator(probe, pinned: <String>[]).validate(
        const ValidationRequest(
          mode: ValidationMode.manual,
          candidates: ['a', 'b'],
          targetUrl: target,
        ),
      );
      expect(outcome.ok, isFalse);
      expect(outcome.category, ConnectionFailureCategory.dns);
      expect(outcome.message, contains('自动候选也全部未通过'));
    },
  );

  test('auto: all candidates fail, classified, no fake success', () async {
    final probe = FakeProbe({
      'a': [fail('i/o timeout')],
      'b': [fail('context deadline exceeded')],
    });
    final outcome = await validator(
      probe,
      pinned: <String>[],
    ).validate(autoRequest(['a', 'b'], currentPick: 'a'));
    expect(outcome.ok, isFalse);
    expect(outcome.category, ConnectionFailureCategory.timeout);
    expect(outcome.message, contains('连接超时'));
    expect(outcome.message, contains('a'));
    expect(outcome.message, contains('b'));
  });

  test('exit blocked: target fails everywhere, classify site opens', () async {
    final probe = FakeProbe({
      'a': [fail('unexpected status: 403'), ok()],
    });
    final outcome = await validator(probe, pinned: <String>[]).validate(
      autoRequest(
        ['a'],
        currentPick: 'a',
        classifyTargetUrl: 'https://www.google.com/',
      ),
    );
    expect(outcome.ok, isFalse);
    expect(outcome.category, ConnectionFailureCategory.exitBlocked);
    expect(probe.probedTargets, [target, 'https://www.google.com/']);
  });

  test('core not running: retried, then aborts without switching', () async {
    final probe = FakeProbe({
      '*': [
        fail(
          'clash_api GET /proxies/a/delay failed (core not running?): '
          'Connection refused',
        ),
      ],
    });
    final outcome = await validator(probe, pinned: <String>[]).validate(
      autoRequest(
        ['a', 'b'],
        currentPick: 'a',
        options: const ValidationOptions(coreReadyRetries: 2),
      ),
    );
    expect(outcome.ok, isFalse);
    expect(outcome.category, ConnectionFailureCategory.coreNotRunning);
    // 1 initial + 2 retries on 'a'; never tries 'b'.
    expect(probe.probedTags, ['a', 'a', 'a']);
  });

  test('core comes up during retries and validation passes', () async {
    final probe = FakeProbe({
      'a': [fail('clash_api GET x failed (core not running?): refused'), ok()],
    });
    final outcome = await validator(
      probe,
      pinned: <String>[],
    ).validate(autoRequest(['a'], currentPick: 'a'));
    expect(outcome.ok, isTrue);
  });

  test('maxCandidates bounds auto switching', () async {
    final probe = FakeProbe({
      '*': [fail('i/o timeout')],
    });
    final outcome = await validator(probe, pinned: <String>[]).validate(
      autoRequest(
        ['a', 'b', 'c', 'd'],
        currentPick: 'a',
        options: const ValidationOptions(maxCandidates: 2),
      ),
    );
    expect(outcome.ok, isFalse);
    expect(probe.probedTags, ['a', 'b']);
  });

  test('block mode skips validation explicitly', () async {
    final probe = FakeProbe({});
    final outcome = await validator(probe).validate(
      const ValidationRequest(
        mode: ValidationMode.block,
        candidates: [],
        targetUrl: target,
      ),
    );
    expect(outcome.ok, isTrue);
    expect(outcome.skipped, isTrue);
    expect(probe.probedTags, isEmpty);
  });

  test('no candidates is a failure, not connected', () async {
    final outcome = await validator(
      FakeProbe({}),
    ).validate(autoRequest(const []));
    expect(outcome.ok, isFalse);
    expect(outcome.category, ConnectionFailureCategory.nodeUnreachable);
  });

  test('cancellation stops validation without success', () async {
    final probe = FakeProbe({
      'a': [fail('i/o timeout')],
      'b': [ok()],
    });
    var calls = 0;
    final outcome = await validator(probe, pinned: <String>[]).validate(
      autoRequest(['a', 'b'], currentPick: 'a'),
      isCancelled: () => ++calls > 1,
    );
    expect(outcome.ok, isFalse);
    expect(outcome.cancelled, isTrue);
  });
}
