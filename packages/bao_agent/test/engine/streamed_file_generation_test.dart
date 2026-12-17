import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/bao_agent.dart';
import 'package:bao_agent/src/config/extensions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../support/harness.dart';

void main() {
  test(
    'read-only and restricted agents cannot gain streamed edit tools',
    () async {
      final h = await Harness.start(permissionMode: 'acceptEdits');
      addTearDown(h.dispose);
      await h.request('initialize');
      for (final definition in [
        ...builtInAgents.where((a) => a.name == 'Explore' || a.name == 'Plan'),
        const AgentDefinition(
          name: 'limited',
          description: '',
          prompt: '',
          source: 'test',
          tools: ['Read', 'Edit'],
        ),
        const AgentDefinition(
          name: 'denied',
          description: '',
          prompt: '',
          source: 'test',
          disallowedTools: ['Write'],
        ),
      ]) {
        final names = h.engine.session.toolbox
            .forAgent(definition)
            .tools
            .map((t) => t.name);
        expect(
          names,
          isNot(contains('BeginFileEdit')),
          reason: definition.name,
        );
        expect(
          names,
          isNot(contains('StreamFileContent')),
          reason: definition.name,
        );
      }
    },
  );

  test('the prepared path approval is reused at final authorization', () async {
    final h = await Harness.start(
      client: _FileModel([
        (_) => _reply('begin', 'BeginFileEdit', {
          'file_path': 'once.dart',
          'mode': 'create',
        }),
        (_) => _reply('stream', 'StreamFileContent', {'content': 'saved'}),
      ]),
    );
    addTearDown(h.dispose);
    await h.turn('write');
    expect(h.file('once.dart'), 'saved');
    expect(h.permissionRequests, hasLength(1));
    expect(h.permissionRequests.single['tool_name'], 'BeginFileEdit');
  });

  test('legacy PermissionRequest hooks can deny the full file body', () async {
    final consumed = Completer<void>();
    final resume = Completer<void>();
    final h = await Harness.start(
      client: _FileModel([
        (_) => _reply('begin', 'BeginFileEdit', {
          'file_path': 'guarded.dart',
          'mode': 'create',
        }),
        (cancel) async* {
          yield _start();
          yield _toolStart('stream', 'StreamFileContent');
          yield _delta(r'{"content":"proposed');
          consumed.complete();
          await cancel!.guard(resume.future);
          yield _delta(r' body"}');
          yield* Stream.fromIterable(_end());
        },
      ]),
    );
    addTearDown(() async {
      if (!resume.isCompleted) resume.complete();
      await h.dispose();
    });
    var called = false;
    h.onRequest = (request) async {
      if (request['subtype'] != 'hook_callback') return {};
      called = true;
      final input = request['input'] as Map;
      expect(input['tool_name'], 'Write');
      expect((input['tool_input'] as Map)['content'], 'proposed body');
      return {
        'hookSpecificOutput': {
          'hookEventName': 'PermissionRequest',
          'decision': {'behavior': 'deny', 'message': 'blocked body'},
        },
      };
    };
    await h.request('initialize', {
      'hooks': {
        'PermissionRequest': [
          {
            'matcher': 'Write',
            'hookCallbackIds': ['body-policy'],
          },
        ],
      },
    });
    final done = h.turn('write');
    await consumed.future.timeout(const Duration(seconds: 15));
    expect(File(p.join(h.cwd, 'guarded.dart')).existsSync(), isFalse);
    resume.complete();
    await done;
    expect(called, isTrue);
    expect(File(p.join(h.cwd, 'guarded.dart')).existsSync(), isFalse);
  });

  for (final mode in ['create', 'replace_once']) {
    test(
      '$mode writes each fragment before the model response finishes',
      () async {
        final gate = Completer<void>();
        final firstConsumed = Completer<void>();
        final secondConsumed = Completer<void>();
        final secondGate = Completer<void>();
        final client = _FileModel([
          if (mode != 'create')
            (_) => _reply('read', 'Read', {'file_path': 'live.dart'}),
          (_) => _reply('begin', 'BeginFileEdit', {
            'file_path': 'live.dart',
            'mode': mode,
            if (mode == 'replace_once') 'old_string': 'OLD',
          }),
          (cancel) async* {
            yield _start();
            yield _toolStart('stream', 'StreamFileContent');
            yield _delta(r'{"content":"hello');
            firstConsumed.complete();
            await cancel!.guard(gate.future);
            yield _delta(r'\nworld');
            secondConsumed.complete();
            await cancel.guard(secondGate.future);
            yield _delta(r'"}');
            yield* Stream.fromIterable(_end());
          },
        ]);
        final h = await Harness.start(
          client: client,
          permissionMode: 'acceptEdits',
          files: {if (mode == 'replace_once') 'live.dart': 'before OLD after'},
        );
        addTearDown(() async {
          if (!gate.isCompleted) gate.complete();
          if (!secondGate.isCompleted) secondGate.complete();
          await h.dispose();
        });
        final done = h.turn('write code');
        await firstConsumed.future.timeout(const Duration(seconds: 15));
        expect(
          h.file('live.dart'),
          mode == 'create' ? 'hello' : 'before hello after',
        );
        expect(h.of('result'), isEmpty, reason: 'the model is still paused');
        expect(
          h.of('file_edit_stream').where((e) => e['phase'] == 'delta'),
          isNotEmpty,
        );
        gate.complete();
        await secondConsumed.future.timeout(const Duration(seconds: 15));
        expect(
          h.file('live.dart'),
          mode == 'create' ? 'hello\nworld' : 'before hello\nworld after',
        );
        secondGate.complete();
        await done;
        expect(
          h.of('file_edit_stream').where((e) => e['phase'] == 'commit'),
          hasLength(1),
        );
        expect(h.lastResult['is_error'], isFalse);
      },
    );
  }

  test('cancellation removes the partial new file before returning', () async {
    final received = Completer<void>();
    final h = await Harness.start(
      permissionMode: 'acceptEdits',
      client: _FileModel([
        (_) => _reply('begin', 'BeginFileEdit', {
          'file_path': 'partial.dart',
          'mode': 'create',
        }),
        (cancel) async* {
          yield _start();
          yield _toolStart('stream', 'StreamFileContent');
          yield _delta(r'{"content":"partial');
          received.complete();
          await cancel!.guard(Completer<void>().future);
        },
      ]),
    );
    addTearDown(h.dispose);
    final done = h.turn('write code');
    await received.future.timeout(const Duration(seconds: 15));
    expect(h.file('partial.dart'), 'partial');
    await h.request('interrupt');
    await done;
    expect(File(p.join(h.cwd, 'partial.dart')).existsSync(), isFalse);
    expect(
      h.of('file_edit_stream').where((e) => e['phase'] == 'abort'),
      isNotEmpty,
    );
  });

  for (final outcome in ['allow', 'deny', 'rewrite']) {
    test('legacy Write hooks receive final content: $outcome', () async {
      final consumed = Completer<void>();
      final resume = Completer<void>();
      final h = await Harness.start(
        permissionMode: 'acceptEdits',
        client: _FileModel([
          (_) => _reply('begin', 'BeginFileEdit', {
            'file_path': 'hooked.dart',
            'mode': 'create',
          }),
          (cancel) async* {
            yield _start();
            yield _toolStart('stream', 'StreamFileContent');
            yield _delta(r'{"content":"hello');
            consumed.complete();
            await cancel!.guard(resume.future);
            yield _delta(r' world"}');
            yield* Stream.fromIterable(_end());
          },
        ]),
      );
      addTearDown(() async {
        if (!resume.isCompleted) resume.complete();
        await h.dispose();
      });
      final seen = <String>[];
      h.onRequest = (request) async {
        if (request['subtype'] != 'hook_callback') return {};
        final input = request['input'] as Map;
        final args = input['tool_input'] as Map;
        expect(input['tool_name'], 'Write');
        expect(args['content'], 'hello world');
        if (request['callback_id'] == 'before') {
          seen.add('before');
          expect(File(p.join(h.cwd, 'hooked.dart')).existsSync(), isFalse);
          return {
            'hookSpecificOutput': {
              'hookEventName': 'PreToolUse',
              'permissionDecision': outcome == 'deny' ? 'deny' : 'allow',
              if (outcome == 'rewrite')
                'updatedInput': {
                  'file_path': p.join(h.cwd, 'other.dart'),
                  'content': 'changed',
                },
            },
          };
        }
        seen.add('after');
        expect(h.file('hooked.dart'), 'hello world');
        return {};
      };
      await h.request('initialize', {
        'hooks': {
          'PreToolUse': [
            {
              'matcher': 'Write',
              'hookCallbackIds': ['before'],
            },
          ],
          'PostToolUse': [
            {
              'matcher': 'Write',
              'hookCallbackIds': ['after'],
            },
          ],
        },
      });
      final done = h.turn('write');
      await consumed.future.timeout(const Duration(seconds: 15));
      expect(
        File(p.join(h.cwd, 'hooked.dart')).existsSync(),
        isFalse,
        reason: 'full-body user hooks must authorize before the first write',
      );
      resume.complete();
      await done;
      expect(seen, outcome == 'allow' ? ['before', 'after'] : ['before']);
      expect(
        File(p.join(h.cwd, 'hooked.dart')).existsSync(),
        outcome == 'allow',
      );
      expect(File(p.join(h.cwd, 'other.dart')).existsSync(), isFalse);
    });
  }

  for (final failure in [
    'invalid JSON',
    'max_tokens',
    'extra tool',
    'external change',
    'restart',
  ]) {
    test('$failure never commits provisional content', () async {
      late Harness h;
      h = await Harness.start(
        permissionMode: 'acceptEdits',
        files: {'live.dart': 'before OLD after'},
        client: _FileModel([
          (_) => _reply('read', 'Read', {'file_path': 'live.dart'}),
          (_) => _reply('begin', 'BeginFileEdit', {
            'file_path': 'live.dart',
            'mode': 'replace_once',
            'old_string': 'OLD',
          }),
          (_) async* {
            yield _start();
            yield _toolStart('stream', 'StreamFileContent');
            yield _delta(r'{"content":"partial');
            expect(h.file('live.dart'), 'before partial after');
            if (failure == 'external change') {
              File(p.join(h.cwd, 'live.dart')).writeAsStringSync('user change');
            }
            if (failure == 'restart') {
              yield {'type': 'stream_restart'};
              yield* _textReply();
              return;
            }
            yield _delta(
              failure == 'invalid JSON' ? r'", "extra":true}' : r'"}',
            );
            if (failure == 'extra tool') {
              yield {..._toolStart('second', 'Write'), 'index': 1};
            }
            for (final event in _end()) {
              yield failure == 'max_tokens' && event['type'] == 'message_delta'
                  ? {
                      ...event,
                      'delta': {'stop_reason': 'max_tokens'},
                    }
                  : event;
            }
          },
        ]),
      );
      addTearDown(h.dispose);
      await h.turn('edit');
      expect(
        h.file('live.dart'),
        failure == 'external change' ? 'user change' : 'before OLD after',
      );
      expect(
        h.of('file_edit_stream').where((e) => e['phase'] == 'commit'),
        isEmpty,
      );
      expect(
        h.engine.session.streamedEdits.hasPending(h.engine.session.mainRun),
        isFalse,
      );
    });
  }
}

typedef _Script = Stream<Map<String, Object?>> Function(CancelToken? cancel);

class _FileModel implements ModelClient {
  _FileModel(this.scripts);
  final List<_Script> scripts;
  final FakeModel errands = FakeModel([Reply.text('')])..firstParty = false;

  @override
  bool get firstParty => false;
  @override
  Future<List<Map<String, Object?>>?> models() async => null;
  @override
  Stream<Map<String, Object?>> stream(
    ModelRequest request, {
    CancelToken? cancel,
    void Function(RetryInfo)? onRetry,
  }) {
    if (FakeModel.isErrand(request)) {
      return errands.stream(request, cancel: cancel, onRetry: onRetry);
    }
    if (scripts.isEmpty) return _textReply();
    return scripts.removeAt(0)(cancel);
  }
}

Map<String, Object?> _start() => {
  'type': 'message_start',
  'message': {
    'id': 'm',
    'role': 'assistant',
    'model': 'test',
    'content': [],
    'usage': {'input_tokens': 1, 'output_tokens': 0},
  },
};
Map<String, Object?> _toolStart(String id, String name) => {
  'type': 'content_block_start',
  'index': 0,
  'content_block': {
    'type': 'tool_use',
    'id': id,
    'name': name,
    'input': <String, Object?>{},
  },
};
Map<String, Object?> _delta(String text) => {
  'type': 'content_block_delta',
  'index': 0,
  'delta': {'type': 'input_json_delta', 'partial_json': text},
};
Iterable<Map<String, Object?>> _end() sync* {
  yield {'type': 'content_block_stop', 'index': 0};
  yield {
    'type': 'message_delta',
    'delta': {'stop_reason': 'tool_use'},
    'usage': {'output_tokens': 1},
  };
  yield {'type': 'message_stop'};
}

Stream<Map<String, Object?>> _reply(
  String id,
  String name,
  Map<String, Object?> input,
) async* {
  yield _start();
  yield _toolStart(id, name);
  yield _delta(jsonEncode(input));
  yield* Stream.fromIterable(_end());
}

Stream<Map<String, Object?>> _textReply() async* {
  yield _start();
  yield {
    'type': 'content_block_start',
    'index': 0,
    'content_block': {'type': 'text', 'text': ''},
  };
  yield {
    'type': 'content_block_delta',
    'index': 0,
    'delta': {'type': 'text_delta', 'text': 'done'},
  };
  yield {'type': 'content_block_stop', 'index': 0};
  yield {
    'type': 'message_delta',
    'delta': {'stop_reason': 'end_turn'},
    'usage': {'output_tokens': 1},
  };
  yield {'type': 'message_stop'};
}
