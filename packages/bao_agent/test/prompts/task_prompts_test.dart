import 'package:bao_agent/src/prompts/task_prompts.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('compaction preserves the latest TodoWrite list and statuses', () {
    expect(compactPrompt(), contains('latest complete successful TodoWrite'));
    expect(compactPrompt(), contains('Never infer that an item is complete'));
    expect(
      compactedSummary('The remaining work is to implement the change.'),
      contains(
        'restore the full list with TodoWrite before making further project changes',
      ),
    );
  });
}
