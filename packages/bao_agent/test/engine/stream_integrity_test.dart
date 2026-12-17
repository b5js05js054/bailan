import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../support/harness.dart';

void main() {
  late Harness h;

  tearDown(() => h.dispose());

  for (final failure in [
    'end_turn',
    'max_tokens',
    'refusal',
    'missing stop_reason',
    'array input',
    'null input',
    'invalid JSON',
    'whitespace JSON',
    'stream error event',
    'second message_start',
    'missing message_stop',
    'open block',
    'transport failure',
  ]) {
    test(
      '$failure never commits or executes an incomplete tool call',
      () async {
        final input = switch (failure) {
          'array input' => '[]',
          'null input' => 'null',
          'invalid JSON' => '{"file_path":"partial.txt","content":"bad"',
          'whitespace JSON' => '  ',
          _ => '{"file_path":"partial.txt","content":"bad"}',
        };
        final client = _ScriptedModel([
          (cancel) async* {
            final events = [
              ..._messageStart('msg-invalid', input: 17),
              ..._textBlock(0, 'I will prepare a file.'),
              ..._toolBlock(index: 1, id: 'tool-invalid', input: input),
              if (failure == 'open block')
                {
                  'type': 'content_block_start',
                  'index': 2,
                  'content_block': {
                    'type': 'tool_use',
                    'id': 'tool-open',
                    'name': 'Write',
                    'input': <String, Object?>{},
                  },
                },
              if (failure == 'second message_start')
                ..._messageStart('msg-second', input: 1),
              if (failure == 'stream error event')
                {
                  'type': 'error',
                  'error': {'type': 'api_error', 'message': 'stream failed'},
                },
              if (failure != 'missing stop_reason')
                ..._messageDelta(
                  const {'end_turn', 'max_tokens', 'refusal'}.contains(failure)
                      ? failure
                      : 'tool_use',
                  output: 9,
                ),
              if (failure != 'missing message_stop' &&
                  failure != 'transport failure' &&
                  failure != 'stream error event')
                {'type': 'message_stop'},
            ];
            yield* Stream.fromIterable(events);
            if (failure == 'transport failure') {
              throw const ApiError('The connection broke');
            }
            if (failure == 'stream error event') {
              return;
            }
          },
          _script([
            ..._messageStart('msg-recovery', input: 11),
            ..._textBlock(0, 'recovered'),
            ..._messageDelta('end_turn', output: 3),
            {'type': 'message_stop'},
          ]),
        ]);
        h = await Harness.start(client: client);

        await h.turn('attempt an unsafe write');

        expect(File(p.join(h.cwd, 'partial.txt')).existsSync(), isFalse);
        expect(
          h
              .of('assistant')
              .expand(_content)
              .where((block) => block['type'] == 'tool_use'),
          isEmpty,
        );
        expect(h.engine.session.mainRun.toolUses, 0);
        expect(
          File(h.sessionFile).readAsStringSync(),
          isNot(contains('tool-invalid')),
        );
        final stops = h
            .of('stream_event')
            .where(
              (message) => _map(message['event'])['type'] == 'message_stop',
            );
        expect(stops, hasLength(1));
        expect(_map(stops.single['abandoned_blocks']), {
          'api_message_id': 'msg-invalid',
          'from_block_index': 1,
        });
        expect(_map(h.lastResult['usage'])['input_tokens'], 17);
        if (failure != 'missing stop_reason' &&
            failure != 'stream error event' &&
            failure != 'second message_start') {
          expect(_map(h.lastResult['usage'])['output_tokens'], 9);
        }
        expect(
          h.of('assistant').expand(_content),
          contains(containsPair('text', 'I will prepare a file.')),
        );

        await h.turn('continue');

        expect(
          jsonEncode(client.requests.last.body['messages']),
          isNot(contains('tool-invalid')),
        );
        expect(h.lastResult['result'], 'recovered');
      },
    );
  }

  test('a valid complete tool call executes and is kept', () async {
    h = await Harness.start(
      client: _ScriptedModel([
        _script([
          ..._messageStart('msg-valid', input: 13),
          ..._toolBlock(
            index: 0,
            id: 'tool-valid',
            input: '{"file_path":"complete.txt","content":"saved"}',
          ),
          ..._textBlock(1, 'I will finish after the write.'),
          ..._messageDelta('tool_use', output: 6),
          {'type': 'message_stop'},
        ]),
        _script([
          ..._messageStart('msg-finish', input: 12),
          ..._textBlock(0, 'finished'),
          ..._messageDelta('end_turn', output: 2),
          {'type': 'message_stop'},
        ]),
      ]),
    );

    await h.turn('write a file');

    expect(h.file('complete.txt'), 'saved');
    expect(
      h
          .of('assistant')
          .expand((message) => _content(message))
          .where(
            (block) =>
                block['type'] == 'tool_use' && block['id'] == 'tool-valid',
          ),
      hasLength(1),
    );
    expect(h.of('assistant').expand(_content).map((block) => block['type']), [
      'tool_use',
      'text',
      'text',
    ]);
    expect(h.lastResult['result'], 'finished');
  });

  test('stream restart abandons the entire attempt and keeps usage from both attempts', () async {
    h = await Harness.start(
      client: _ScriptedModel([
        _script([
          ..._messageStart('msg-before-retry', input: 101),
          {
            'type': 'tool_input_preview',
            'index': 4,
            'tool_use_id': 'tool-retried',
            'name': 'Write',
            'partial_json': '{"file_path":',
          },
          ..._toolBlock(
            index: 4,
            id: 'tool-retried',
            input: '{"file_path":"retried.txt","content":"bad"}',
          ),
          ..._messageDelta('tool_use', output: 7),
          {'type': 'stream_restart'},
          ..._messageStart('msg-after-retry', input: 53),
          ..._textBlock(0, 'recovered after retry'),
          ..._messageDelta('end_turn', output: 5),
          {'type': 'message_stop'},
        ]),
      ]),
    );

    await h.turn('retry safely');

    expect(File(p.join(h.cwd, 'retried.txt')).existsSync(), isFalse);
    expect(
      h
          .of('stream_event')
          .any(
            (message) =>
                _map(message['event'])['type'] == 'message_stop' &&
                _map(message['abandoned_blocks'])['api_message_id'] ==
                    'msg-before-retry' &&
                _map(message['abandoned_blocks'])['from_block_index'] == 0,
          ),
      isTrue,
    );
    expect(h.lastResult['usage'], isA<Map>());
    expect(_map(h.lastResult['usage'])['input_tokens'], 154);
    expect(_map(h.lastResult['usage'])['output_tokens'], 12);
    expect(h.lastResult['num_turns'], 2);
    expect(h.lastResult['result'], 'recovered after retry');
    expect(
      jsonEncode(
        (h.engine.session.client as _ScriptedModel)
            .requests
            .last
            .body['messages'],
      ),
      isNot(contains('tool-retried')),
    );
  });

  test(
    'stream restart tombstones text committed by the invalid attempt',
    () async {
      h = await Harness.start(
        client: _ScriptedModel([
          _script([
            ..._messageStart('msg-text-before-retry', input: 11),
            ..._textBlock(0, 'obsolete attempt text'),
            {
              'type': 'tool_input_preview',
              'index': 1,
              'tool_use_id': 'tool-retry-preview',
              'name': 'Write',
              'partial_json': '{"file_path":"obsolete.txt",',
            },
            {'type': 'stream_restart'},
            ..._messageStart('msg-text-after-retry', input: 7),
            ..._textBlock(0, 'current attempt text'),
            ..._messageDelta('end_turn', output: 3),
            {'type': 'message_stop'},
          ]),
        ]),
      );

      await h.turn('retry text safely');

      final tombstones = h.of('tombstone');
      expect(tombstones, hasLength(1));
      expect(tombstones.single['message'], containsPair('uuid', isNotNull));
      final reverted = _map(tombstones.single['message']);
      expect(_map(reverted['message'])['id'], 'msg-text-before-retry');
      expect(_content(reverted).single['text'], 'obsolete attempt text');
      expect(h.lastResult['result'], 'current attempt text');
      expect(
        jsonEncode(
          (h.engine.session.client as _ScriptedModel)
              .requests
              .last
              .body['messages'],
        ),
        isNot(contains('obsolete attempt text')),
      );
    },
  );

  test(
    'stream restart closes sideband-only previews and discards their message',
    () async {
      h = await Harness.start(
        client: _ScriptedModel([
          _script([
            ..._messageStart('msg-sideband-retry', input: 61),
            {
              'type': 'tool_input_preview',
              'index': 8,
              'tool_use_id': 'tool-sideband-only',
              'name': 'Write',
              'partial_json': '{"file_path":"sideband.txt",',
            },
            ..._messageDelta('tool_use', output: 3),
            {'type': 'stream_restart'},
            ..._messageStart('msg-after-sideband-retry', input: 31),
            ..._textBlock(0, 'retried'),
            ..._messageDelta('end_turn', output: 2),
            {'type': 'message_stop'},
          ]),
        ]),
      );

      await h.turn('retry preview');

      expect(File(p.join(h.cwd, 'sideband.txt')).existsSync(), isFalse);
      expect(
        h
            .of('stream_event')
            .any(
              (message) =>
                  _map(message['event'])['type'] == 'message_stop' &&
                  _map(message['abandoned_blocks'])['api_message_id'] ==
                      'msg-sideband-retry' &&
                  _map(message['abandoned_blocks'])['from_block_index'] == 0,
            ),
        isTrue,
      );
      expect(h.engine.session.mainRun.toolUses, 0);
      expect(
        jsonEncode(
          (h.engine.session.client as _ScriptedModel)
              .requests
              .last
              .body['messages'],
        ),
        isNot(contains('tool-sideband-only')),
      );
      expect(h.lastResult['usage'], isA<Map>());
      expect(_map(h.lastResult['usage'])['input_tokens'], 92);
      expect(_map(h.lastResult['usage'])['output_tokens'], 5);
    },
  );

  test(
    'an invalid tool in a parallel batch prevents every call from running',
    () async {
      h = await Harness.start(
        client: _ScriptedModel([
          _script([
            ..._messageStart('msg-parallel', input: 24),
            ..._toolBlock(
              index: 0,
              id: 'tool-first',
              input: '{"file_path":"first.txt","content":"must not write"}',
            ),
            ..._toolBlock(index: 1, id: 'tool-invalid', input: '[]'),
            ..._messageDelta('tool_use', output: 8),
            {'type': 'message_stop'},
          ]),
          _script([
            ..._messageStart('msg-recovery', input: 6),
            ..._textBlock(0, 'recovered'),
            ..._messageDelta('end_turn', output: 2),
            {'type': 'message_stop'},
          ]),
        ]),
      );

      await h.turn('write files in parallel');

      expect(File(p.join(h.cwd, 'first.txt')).existsSync(), isFalse);
      expect(h.engine.session.mainRun.toolUses, 0);
      expect(
        h
            .of('assistant')
            .expand(_content)
            .where((block) => block['type'] == 'tool_use'),
        isEmpty,
      );
      final lastStreamStop = h
          .of('stream_event')
          .lastWhere(
            (message) => _map(message['event'])['type'] == 'message_stop',
          );
      expect(_map(lastStreamStop['abandoned_blocks'])['from_block_index'], 0);
    },
  );

  test('tool blocks remain in canonical order around streamed text', () async {
    h = await Harness.start(
      client: _ScriptedModel([
        _script([
          ..._messageStart('msg-ordered', input: 14),
          ..._textBlock(0, 'before write'),
          ..._toolBlock(
            index: 1,
            id: 'tool-ordered',
            input: '{"file_path":"ordered.txt","content":"saved"}',
          ),
          ..._textBlock(2, 'after write'),
          ..._messageDelta('tool_use', output: 5),
          {'type': 'message_stop'},
        ]),
        _script([
          ..._messageStart('msg-final', input: 9),
          ..._textBlock(0, 'finished'),
          ..._messageDelta('end_turn', output: 2),
          {'type': 'message_stop'},
        ]),
      ]),
    );

    await h.turn('write between two answers');

    expect(h.file('ordered.txt'), 'saved');
    expect(
      [
        for (final message in h.of('assistant'))
          for (final block in _content(message))
            if (block['id'] == 'tool-ordered' || block['type'] == 'text')
              '${block['type']}:${block['text'] ?? block['id']}',
      ],
      [
        'text:before write',
        'tool_use:tool-ordered',
        'text:after write',
        'text:finished',
      ],
    );
  });

  test(
    'cancellation abandons a completed but uncommitted tool preview',
    () async {
      final waiting = Completer<void>();
      h = await Harness.start(
        client: _ScriptedModel([
          (cancel) async* {
            yield* Stream.fromIterable([
              ..._messageStart('msg-cancelled', input: 29),
              ..._toolBlock(
                index: 2,
                id: 'tool-cancelled',
                input: '{"file_path":"cancelled.txt","content":"bad"}',
              ),
              ..._messageDelta('tool_use', output: 4),
            ]);
            waiting.complete();
            await cancel!.whenCancelled;
            throw Cancelled(cancel.reason);
          },
          _script([
            ..._messageStart('msg-resumed', input: 10),
            ..._textBlock(0, 'resumed'),
            ..._messageDelta('end_turn', output: 1),
            {'type': 'message_stop'},
          ]),
        ]),
      );

      final idle = h.nextIdle();
      h.send('start writing');
      await waiting.future.timeout(const Duration(seconds: 10));
      await h.request('interrupt');
      await idle.timeout(const Duration(seconds: 10));

      expect(File(p.join(h.cwd, 'cancelled.txt')).existsSync(), isFalse);
      expect(
        h
            .of('stream_event')
            .any(
              (message) =>
                  _map(message['event'])['type'] == 'message_stop' &&
                  _map(message['abandoned_blocks'])['api_message_id'] ==
                      'msg-cancelled' &&
                  _map(message['abandoned_blocks'])['from_block_index'] == 2,
            ),
        isTrue,
      );
      expect(_map(h.lastResult['usage'])['input_tokens'], 29);
      expect(_map(h.lastResult['usage'])['output_tokens'], 4);

      await h.turn('resume');
      expect(
        jsonEncode(
          (h.engine.session.client as _ScriptedModel)
              .requests
              .last
              .body['messages'],
        ),
        isNot(contains('tool-cancelled')),
      );
    },
  );

  for (final ending in ['EOF', 'failure', 'cancel', 'end_turn']) {
    test(
      'sideband-only preview is abandoned on $ending without creating a call',
      () async {
        final waiting = Completer<void>();
        h = await Harness.start(
          client: _ScriptedModel([
            (cancel) async* {
              yield* Stream.fromIterable([
                ..._messageStart('msg-sideband-$ending', input: 21),
                {
                  'type': 'tool_input_preview',
                  'index': 6,
                  'tool_use_id': 'tool-sideband-only',
                  'name': 'Write',
                  'partial_json':
                      '{"file_path":"sideband.txt","content":"bad"}',
                },
                ..._messageDelta('end_turn', output: 5),
                if (ending == 'end_turn') {'type': 'message_stop'},
              ]);
              if (ending == 'cancel') {
                waiting.complete();
                await cancel!.whenCancelled;
                throw Cancelled(cancel.reason);
              }
              if (ending == 'failure') {
                throw const ApiError('connection failed');
              }
            },
            _script([
              ..._messageStart('msg-after-sideband', input: 10),
              ..._textBlock(0, 'recovered'),
              ..._messageDelta('end_turn', output: 2),
              {'type': 'message_stop'},
            ]),
          ]),
        );

        if (ending == 'cancel') {
          final idle = h.nextIdle();
          h.send('preview only');
          await waiting.future.timeout(const Duration(seconds: 10));
          await h.request('interrupt');
          await idle.timeout(const Duration(seconds: 10));
        } else {
          await h.turn('preview only');
        }

        expect(File(p.join(h.cwd, 'sideband.txt')).existsSync(), isFalse);
        expect(h.engine.session.mainRun.toolUses, 0);
        expect(
          h
              .of('assistant')
              .expand(_content)
              .where((block) => block['type'] == 'tool_use'),
          isEmpty,
        );
        final stops = h
            .of('stream_event')
            .where(
              (message) => _map(message['event'])['type'] == 'message_stop',
            );
        expect(stops, hasLength(1));
        expect(_map(stops.single['abandoned_blocks']), {
          'api_message_id': 'msg-sideband-$ending',
          'from_block_index': 6,
        });
        expect(_map(h.lastResult['usage'])['input_tokens'], 21);
        expect(_map(h.lastResult['usage'])['output_tokens'], 5);

        await h.turn('continue');
        expect(
          jsonEncode(
            (h.engine.session.client as _ScriptedModel)
                .requests
                .last
                .body['messages'],
          ),
          isNot(contains('tool-sideband-only')),
        );
      },
    );
  }

  test(
    'a cancelled client that closes normally cannot commit its tool call',
    () async {
      final waiting = Completer<void>();
      h = await Harness.start(
        client: _ScriptedModel([
          (cancel) async* {
            yield* Stream.fromIterable([
              ..._messageStart('msg-cancel-close', input: 19),
              ..._toolBlock(
                index: 0,
                id: 'tool-cancel-close',
                input: '{"file_path":"closed.txt","content":"bad"}',
              ),
              ..._messageDelta('tool_use', output: 4),
              {'type': 'message_stop'},
            ]);
            waiting.complete();
            await cancel!.whenCancelled;
          },
        ]),
      );

      final idle = h.nextIdle();
      h.send('cancel at the boundary');
      await waiting.future.timeout(const Duration(seconds: 10));
      await h.request('interrupt');
      await idle.timeout(const Duration(seconds: 10));

      expect(h.lastResult['subtype'], 'error_during_execution');
      expect(h.engine.session.mainRun.toolUses, 0);
      expect(File(p.join(h.cwd, 'closed.txt')).existsSync(), isFalse);
      expect(
        h
            .of('assistant')
            .expand(_content)
            .where((block) => block['type'] == 'tool_use'),
        isEmpty,
      );
      expect(_map(h.lastResult['usage'])['input_tokens'], 19);
      expect(_map(h.lastResult['usage'])['output_tokens'], 4);
    },
  );

  test('late start, delta and message_delta after cancellation never reach the host', () async {
    final waiting = Completer<void>();
    h = await Harness.start(
      client: _ScriptedModel([
        (cancel) async* {
          yield* Stream.fromIterable([
            ..._messageStart('msg-cancel-late', input: 23),
            ..._toolBlock(
              index: 1,
              id: 'tool-cancel-late',
              input: '{"file_path":"late.txt","content":"bad"}',
            ),
            ..._messageDelta('tool_use', output: 3),
          ]);
          waiting.complete();
          await cancel!.whenCancelled;
          yield* Stream.fromIterable([
            ..._messageStart('msg-late-start', input: 900),
            ..._toolBlock(index: 2, id: 'tool-late-start', input: '{}'),
            ..._messageDelta('tool_use', output: 999),
            {'type': 'message_stop'},
          ]);
        },
      ]),
    );

    final idle = h.nextIdle();
    h.send('cancel before late events');
    await waiting.future.timeout(const Duration(seconds: 10));
    await h.request('interrupt');
    await idle.timeout(const Duration(seconds: 10));

    expect(h.lastResult['subtype'], 'error_during_execution');
    expect(h.engine.session.mainRun.toolUses, 0);
    expect(File(p.join(h.cwd, 'late.txt')).existsSync(), isFalse);
    expect(jsonEncode(h.of('stream_event')), isNot(contains('msg-late-start')));
    expect(_map(h.lastResult['usage'])['input_tokens'], 23);
    expect(_map(h.lastResult['usage'])['output_tokens'], 3);
  });

  test('events after message_stop cannot turn a truncated response into an executable call', () async {
    h = await Harness.start(
      client: _ScriptedModel([
        _script([
          ..._messageStart('msg-post-stop', input: 16),
          ..._toolBlock(
            index: 0,
            id: 'tool-post-stop',
            input: '{"file_path":"post-stop.txt","content":"bad"}',
          ),
          ..._messageDelta('max_tokens', output: 3),
          {'type': 'message_stop'},
          ..._messageDelta('tool_use', output: 4),
        ]),
        _script([
          ..._messageStart('msg-recovery', input: 5),
          ..._textBlock(0, 'recovered'),
          ..._messageDelta('end_turn', output: 1),
          {'type': 'message_stop'},
        ]),
      ]),
    );

    await h.turn('reject post-stop mutation');

    expect(File(p.join(h.cwd, 'post-stop.txt')).existsSync(), isFalse);
    expect(h.engine.session.mainRun.toolUses, 0);
  });

  test(
    'tool input previews are forwarded without becoming tool arguments',
    () async {
      h = await Harness.start(
        client: _ScriptedModel([
          _script([
            ..._messageStart('msg-preview', input: 7),
            {
              'type': 'tool_input_preview',
              'index': 5,
              'tool_use_id': 'tool-preview',
              'name': 'Write',
              'partial_json': '{"file_path":"preview.txt",',
            },
            ..._toolBlock(
              index: 5,
              id: 'tool-preview',
              input: '{"file_path":"preview.txt","content":"visible"}',
            ),
            ..._messageDelta('tool_use', output: 4),
            {'type': 'message_stop'},
          ]),
          _script([
            ..._messageStart('msg-done', input: 8),
            ..._textBlock(0, 'done'),
            ..._messageDelta('end_turn', output: 2),
            {'type': 'message_stop'},
          ]),
        ]),
      );

      await h.turn('preview a write');

      expect(
        h
            .of('stream_event')
            .any(
              (message) =>
                  _map(message['event'])['type'] == 'tool_input_preview' &&
                  _map(message['event'])['partial_json'] ==
                      '{"file_path":"preview.txt",',
            ),
        isTrue,
      );
      expect(h.file('preview.txt'), 'visible');
      expect(h.lastResult['result'], 'done');
    },
  );
}

class _ScriptedModel implements ModelClient {
  _ScriptedModel(this._agentScripts);

  final List<_AgentScript> _agentScripts;
  final FakeModel _errands = FakeModel([Reply.text('')])..firstParty = false;
  final List<ModelRequest> requests = [];

  @override
  bool get firstParty => false;

  @override
  Future<List<Map<String, Object?>>?> models() async => null;

  @override
  Stream<Map<String, Object?>> stream(
    ModelRequest request, {
    CancelToken? cancel,
    void Function(RetryInfo info)? onRetry,
  }) {
    if (FakeModel.isErrand(request)) {
      return _errands.stream(request, cancel: cancel, onRetry: onRetry);
    }
    requests.add(request);
    if (_agentScripts.isEmpty) {
      throw StateError('No scripted main-agent stream remains.');
    }
    return _agentScripts.removeAt(0)(cancel);
  }
}

typedef _AgentScript = Stream<Map<String, Object?>> Function(
  CancelToken? cancel,
);

_AgentScript _script(Iterable<Map<String, Object?>> events) => (cancel) async* {
  for (final event in events) {
    if (cancel?.isCancelled ?? false) throw Cancelled(cancel!.reason);
    yield event;
  }
};

Iterable<Map<String, Object?>> _messageStart(
  String id, {
  required int input,
}) sync* {
  yield {
    'type': 'message_start',
    'message': {
      'id': id,
      'type': 'message',
      'role': 'assistant',
      'model': 'claude-sonnet-4-5',
      'content': const [],
      'usage': {
        'input_tokens': input,
        'cache_creation_input_tokens': 0,
        'cache_read_input_tokens': 0,
        'output_tokens': 0,
      },
    },
  };
}

Iterable<Map<String, Object?>> _toolBlock({
  required int index,
  required String id,
  required String input,
}) sync* {
  yield {
    'type': 'content_block_start',
    'index': index,
    'content_block': {
      'type': 'tool_use',
      'id': id,
      'name': 'Write',
      'input': const <String, Object?>{},
    },
  };
  yield {
    'type': 'content_block_delta',
    'index': index,
    'delta': {'type': 'input_json_delta', 'partial_json': input},
  };
  yield {'type': 'content_block_stop', 'index': index};
}

Iterable<Map<String, Object?>> _textBlock(int index, String text) sync* {
  yield {
    'type': 'content_block_start',
    'index': index,
    'content_block': {'type': 'text', 'text': ''},
  };
  yield {
    'type': 'content_block_delta',
    'index': index,
    'delta': {'type': 'text_delta', 'text': text},
  };
  yield {'type': 'content_block_stop', 'index': index};
}

Iterable<Map<String, Object?>> _messageDelta(
  String stopReason, {
  required int output,
}) sync* {
  yield {
    'type': 'message_delta',
    'delta': {'stop_reason': stopReason},
    'usage': {'output_tokens': output},
  };
}

List<Map<String, Object?>> _content(Map<String, Object?> message) => [
  for (final block in (_map(message['message'])['content'] as List? ?? []))
    if (block is Map) block.cast<String, Object?>(),
];

Map<String, Object?> _map(Object? value) =>
    value is Map ? value.cast<String, Object?>() : <String, Object?>{};
