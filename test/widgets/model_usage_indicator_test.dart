import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:exam_corrector/ai/ai_settings.dart';
import 'package:exam_corrector/ai/model_roles.dart';
import 'package:exam_corrector/ai/providers.dart';
import 'package:exam_corrector/ai/usage.dart';
import 'package:exam_corrector/core/errors/app_exception.dart';
import 'package:exam_corrector/features/marking_run/ui/model_usage_indicator.dart';

AiSettings _ai({String markers = 'groq/flash, groq/lite', String? key = 'k'}) => AiSettings.fromMap(<String, String>{
      Providers.groqKeyName: ?key,
      ModelRole.marker.settingName: markers,
    });

void main() {
  Future<void> pump(WidgetTester tester, UsageMonitor usage, {AiSettings? ai}) => tester.pumpWidget(MaterialApp(
        home: Scaffold(body: Center(child: ModelUsageIndicator(ai: ai ?? _ai(), usage: usage))),
      ));

  String text(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const Key('model-usage-text'))).textSpan!.toPlainText();

  testWidgets('idle, working, waiting, then the backup marker, then out of allowance', (WidgetTester tester) async {
    DateTime now = DateTime(2026, 9, 26, 16);
    final UsageMonitor usage = UsageMonitor(clock: () => now, dailyAllowance: (String m) => m.startsWith('groq/'));
    await pump(tester, usage);
    expect(text(tester), 'flash · 0 requests today');

    final ModelCall call = usage.started('groq/flash', 'syllabus reading');
    usage.attempted(call);
    now = now.add(const Duration(seconds: 75));
    await tester.pump(const Duration(seconds: 1));
    expect(text(tester), 'AI: syllabus reading · 1m 15s');

    usage.waiting(call, const Duration(seconds: 30),
        const CorrectionException('Too many requests.', transient: true, retryAfter: Duration(seconds: 29)));
    await tester.pump(const Duration(seconds: 1));
    expect(text(tester), 'Rate limited · retrying in 30s');

    usage.failed(call, const CorrectionException('out', quotaExhausted: true, dailyQuota: true));
    await tester.pump();
    expect(text(tester), 'flash out of allowance · using lite');

    usage.failed(usage.started('groq/lite', 'marking'),
        const CorrectionException('out', quotaExhausted: true, dailyQuota: true));
    await tester.pump();
    expect(text(tester), startsWith('Out of allowance · back at '));

    await tester.tap(find.byKey(const Key('model-usage')));
    await tester.pumpAndSettle();
    expect(find.text('Model usage'), findsOneWidget);
    expect(find.textContaining('Out of allowance until'), findsWidgets);
    await tester.scrollUntilVisible(find.byKey(const ValueKey<String>('usage-model-groq/lite')), 80);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('usage-model-groq/lite')),
        matching: find.textContaining('Out of allowance until'),
      ),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(find.byKey(const ValueKey<String>('usage-model-groq/flash')), -80);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('usage-model-groq/flash')),
        matching: find.text('Requests today: 1 sent by this app'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('groq/lite  (marking, backup)'), findsOneWidget);
  });

  test('the bar shortens a model name to the model itself', () {
    expect(ModelStatus.shortName('groq/openai/gpt-oss-120b'), 'gpt-oss-120b');
    expect(ModelStatus.shortName('groq/qwen/qwen3.8-27b'), 'qwen3.8-27b');
    expect(ModelStatus.shortName('groq/meta/llama-5-70b-instruct'), 'llama-5-70b');
  });

  testWidgets('the full name stays on hover', (WidgetTester tester) async {
    await pump(tester, UsageMonitor(), ai: _ai(markers: 'groq/openai/gpt-oss-120b'));
    expect(text(tester), startsWith('gpt-oss-120b · '));
    expect(find.byTooltip('groq/openai/gpt-oss-120b is idle. 0 requests have been sent today.\nClick for model usage.'),
        findsOneWidget);
  });

  testWidgets("Groq's stated limits show as the share left today, by the tighter limit",
      (WidgetTester tester) async {
    final UsageMonitor usage = UsageMonitor();
    usage.sawLimits('groq/flash', const <String, String>{
      'x-ratelimit-limit-requests': '1000',
      'x-ratelimit-remaining-requests': '900',
      'x-ratelimit-reset-requests': '2m59.56s',
      'x-ratelimit-limit-tokens': '8000',
      'x-ratelimit-remaining-tokens': '6500',
      'x-ratelimit-reset-tokens': '7.66s',
    });
    await pump(tester, usage, ai: _ai(markers: 'groq/flash'));
    expect(text(tester), 'flash · 90% left today', reason: 'by requests while the token allowance is not known');

    usage.learnedTokensPerDay('groq/flash', 200000, used: 150000);
    await tester.pump();
    expect(text(tester), 'flash · 25% left today', reason: 'tokens are now the tighter limit');

    await tester.tap(find.byKey(const Key('model-usage')));
    await tester.pumpAndSettle();
    expect(find.text('Requests today: 100 of 1000 used (Groq)'), findsOneWidget);
    expect(find.text('Tokens today: 150k of 200k used'), findsOneWidget);
    expect(find.text('This minute: 6500 of 8000 tokens left'), findsOneWidget);
    expect(find.text('25% left today'), findsOneWidget);
  });

  testWidgets('without a key it says so', (WidgetTester tester) async {
    await pump(tester, UsageMonitor(), ai: _ai(key: null));
    expect(text(tester), 'AI not set up');
  });
}
