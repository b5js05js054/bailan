import 'dart:convert';

import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/kernel/claude_code/claude_code_translator.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/transcript.dart';
import 'package:flutter_test/flutter_test.dart';

class _Feed {
  final transcript = Transcript();
  final events = <KernelEvent>[];
  late final translator = ClaudeTranslator(
    emit: (event) {
      events.add(event);
      transcript.apply(event);
    },
    nextSeq: () => ++_seq,
  );
  var _seq = 0;

  void stream(Map<String, Object?> event, {Map<String, Object?>? abandoned}) =>
      translator.translate({
        'type': 'stream_event',
        'event': event,
        'abandoned_blocks': ?abandoned,
      });

  void message([String id = 'msg-write']) => stream({
    'type': 'message_start',
    'message': {'id': id},
  });

  void start(
    String name, {
    int index = 0,
    String id = 'write-1',
    Map<String, Object?> input = const {},
  }) => stream({
    'type': 'content_block_start',
    'index': index,
    'content_block': {
      'type': 'tool_use',
      'id': id,
      'name': name,
      'input': input,
    },
  });

  void delta(String text, {int index = 0}) => stream({
    'type': 'content_block_delta',
    'index': index,
    'delta': {'type': 'input_json_delta', 'partial_json': text},
  });

  void preview(
    String text, {
    int index = 0,
    String id = 'write-1',
    String name = 'Write',
  }) => stream({
    'type': 'tool_input_preview',
    'index': index,
    'tool_use_id': id,
    'name': name,
    'partial_json': text,
  });

  void stop([int index = 0]) =>
      stream({'type': 'content_block_stop', 'index': index});

  void whole(
    String name,
    Map<String, Object?> input, {
    String id = 'write-1',
    String messageId = 'msg-write',
  }) => translator.translate({
    'type': 'assistant',
    'message': {
      'id': messageId,
      'content': [
        {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
      ],
    },
  });

  void result({
    String id = 'write-1',
    bool error = false,
    Map<String, Object?>? structured,
  }) => translator.translate({
    'type': 'user',
    'tool_use_result': ?structured,
    'message': {
      'content': [
        {
          'type': 'tool_result',
          'tool_use_id': id,
          'content': error ? 'write failed' : 'done',
          'is_error': error,
        },
      ],
    },
  });

  ToolCallItem item([int index = 0]) =>
      transcript.itemAt(index) as ToolCallItem;
}

void main() {
  test('actual file streams carry lifecycle without recording every delta', () {
    final feed = _Feed()
      ..message()
      ..start('StreamFileContent');
    void send(int seq, String phase, String content) =>
        feed.translator.translate({
          'type': 'file_edit_stream',
          'edit_id': 'edit',
          'tool_use_id': 'write-1',
          'file_path': 'live.dart',
          'original': null,
          'content': content,
          'seq': seq,
          'phase': phase,
        });
    send(1, 'begin', '');
    send(2, 'delta', 'hello');
    send(2, 'delta', 'duplicate');
    expect(feed.item().path, 'live.dart');
    expect(feed.item().previewCode, 'hello');
    expect(feed.events.whereType<FileEditStreaming>(), hasLength(2));
    expect(feed.transcript.edits, isEmpty);
    feed.delta(r'{"content":"replacement');
    expect(feed.item().previewCode, 'hello');
    send(3, 'abort', '');
    send(4, 'delta', 'late');
    expect(feed.events.whereType<FileEditStreaming>(), hasLength(3));
    expect(feed.events.whereType<FileEditStreaming>().last.active, isFalse);
  });

  test('file lifecycle before the tool block retains its path and parent', () {
    final feed = _Feed();
    feed.translator.translate({
      'type': 'file_edit_stream',
      'edit_id': 'prepared',
      'tool_use_id': 'write-1',
      'parent_tool_use_id': 'agent-1',
      'file_path': 'live.dart',
      'original': 'before',
      'content': 'before',
      'seq': 1,
      'phase': 'begin',
    });
    feed.message();
    feed.start('StreamFileContent');
    expect(feed.item().path, 'live.dart');
    feed.translator.translate({
      'type': 'file_edit_stream',
      'edit_id': 'prepared',
      'file_path': 'live.dart',
      'original': 'before',
      'content': 'before',
      'seq': 2,
      'phase': 'abort',
    });
    expect(feed.events.whereType<FileEditStreaming>().last.active, isFalse);
  });

  test(
    'streamed file content previews decoded code before tool completion',
    () {
      final feed = _Feed()
        ..message()
        ..start('StreamFileContent');
      feed.delta(r'{"content":"hello');
      expect(feed.item().previewCode, 'hello');
      feed.delta(r'\nworld"}');
      expect(feed.item().previewCode, 'hello\nworld');
      feed.stop();
      feed.result(
        structured: {
          'type': 'create',
          'filePath': 'live.dart',
          'content': 'hello\nworld',
          'structuredPatch': <Object?>[],
          'originalFile': null,
        },
      );
      expect(
        feed.events.whereType<FileEdited>().single.change.path,
        'live.dart',
      );
      expect((feed.transcript.itemAt(0) as CodeDiffItem).streamed, isTrue);
    },
  );

  test('preview sideband grows a proposal without supplying tool input', () {
    final feed = _Feed()
      ..message()
      ..start('Write');
    feed.preview('{"file_path":"a.dart","content":"hello');
    expect(feed.item().previewCode, 'hello');
    expect(feed.item().path, 'a.dart');
    expect(feed.events.whereType<FileEdited>(), isEmpty);
    feed.preview(r'\nworld');
    expect(feed.item().previewCode, 'hello\nworld');
    feed.delta('{"file_path":"a.dart","content":"authoritative"}');
    expect(feed.item().previewCode, 'authoritative');
    expect(feed.transcript.length, 1);
    feed.preview('late');
    expect(feed.item().previewCode, 'authoritative');
    feed.stop();
    feed.whole('Write', {'file_path': 'a.dart', 'content': 'authoritative'});
    expect(feed.item().previewCode, 'authoritative');
  });

  test('parallel sideband starts a provisional row before canonical start', () {
    final feed = _Feed()
      ..message()
      ..start('Write');
    feed.preview('{"content":"first');
    feed.preview(
      '{"file_path":"b.dart","new_string":"second',
      index: 2,
      id: 'edit-2',
      name: 'Edit',
    );
    expect(feed.transcript.length, 2);
    expect(feed.item().previewCode, 'first');
    expect(feed.item(1).previewCode, 'second');
    feed.start('Edit', index: 2, id: 'edit-2');
    feed.preview(' continued', index: 2, id: 'edit-2', name: 'Edit');
    expect(feed.transcript.length, 2);
    expect(feed.item(1).previewCode, 'second continued');
    expect(feed.events.whereType<FileEdited>(), isEmpty);
  });

  test('abandoned sideband cannot recreate a withdrawn proposal', () {
    final feed = _Feed()
      ..message()
      ..start('Write');
    feed.preview('{"content":"partial');
    feed.preview('{"content":"parallel', index: 1, id: 'write-2');
    expect(feed.transcript.length, 2);
    feed.stream(
      {'type': 'message_stop'},
      abandoned: {'api_message_id': 'msg-write', 'from_block_index': 0},
    );
    expect(feed.transcript.length, 0);
    feed.preview('{"content":"late');
    feed.preview('{"content":"late parallel', index: 1, id: 'write-2');
    expect(feed.transcript.length, 0);
    feed.message('msg-next');
    feed.start('Write', id: 'write-3');
    feed.preview('{"content":"fresh', id: 'write-3');
    expect(feed.item().previewCode, 'fresh');
  });

  test('tombstoned sideband cannot recreate its row', () {
    final feed = _Feed()
      ..message()
      ..start('Write');
    feed.preview('{"content":"partial');
    feed.translator.translate({
      'type': 'tombstone',
      'message': {
        'uuid': 'withdrawn',
        'message': {
          'content': [
            {'type': 'tool_use', 'id': 'write-1', 'name': 'Write'},
          ],
        },
      },
    });
    expect(feed.transcript.length, 0);
    feed.preview('{"content":"late');
    expect(feed.transcript.length, 0);
  });

  test('settled or replayed sideband cannot start live proposals', () {
    final feed = _Feed()
      ..message()
      ..start('Write');
    feed.preview('{"content":"partial');
    expect(feed.item().previewCode, 'partial');
    feed.translator.settle();
    feed.preview('late');
    feed.preview('{"content":"new', index: 1, id: 'write-2');
    expect(feed.transcript.length, 1);
    expect(feed.item().status, ToolStatus.failed);
    expect(feed.item().previewCode, isNull);
    final replay = _Feed();
    replay.translator.replaying = true;
    replay.message();
    replay.preview('{"content":"history');
    expect(replay.transcript.length, 0);
  });

  test('preview-only rows are removed when their message ends normally', () {
    final feed = _Feed()..message();
    feed.preview('{"file_path":"a.dart","content":"unvalidated');
    expect(feed.item().previewCode, 'unvalidated');
    feed.stream({'type': 'message_stop'});
    expect(feed.transcript.length, 0);
    feed.preview('late');
    expect(feed.transcript.length, 0);
    expect(feed.events.whereType<FileEdited>(), isEmpty);
  });

  test('a new message replaces provisional rows and their input parsers', () {
    final feed = _Feed()..message();
    feed.preview('{"file_path":"a.dart","content":"previous');
    expect(feed.item().previewCode, 'previous');
    feed.message('msg-next');
    expect(feed.transcript.length, 0);
    feed.preview('{"file_path":"b.dart","content":"next', id: 'write-2');
    expect(feed.item().previewCode, 'next');
    expect(feed.item().path, 'b.dart');
  });

  test('a whole message claims a provisional row without a streamed start', () {
    final feed = _Feed()..message();
    feed.preview('{"file_path":"a.dart","content":"partial');
    expect(feed.item().previewCode, 'partial');
    feed.whole('Write', {'file_path': 'a.dart', 'content': 'final'});
    expect(feed.transcript.length, 1);
    expect(feed.item().previewCode, 'final');
    feed.stream({'type': 'message_stop'});
    expect(feed.transcript.length, 1);
    feed.result();
    expect(feed.item().status, ToolStatus.succeeded);
    expect(feed.item().previewCode, isNull);
    expect(feed.events.whereType<FileEdited>(), hasLength(1));
  });

  for (final streamedStart in [false, true]) {
    test(
      'settling ends a claimed preview with streamed start $streamedStart',
      () {
        final feed = _Feed()..message();
        feed.preview('{"file_path":"a.dart","content":"partial');
        if (streamedStart) {
          feed.start('Write');
          feed.stop();
        }
        feed.whole('Write', {'file_path': 'a.dart', 'content': 'final'});
        feed.stream({'type': 'message_stop'});
        expect(feed.item().status, ToolStatus.running);
        expect(feed.item().previewCode, 'final');

        feed.translator.settle();

        expect(feed.transcript.length, 1);
        expect(feed.item().status, ToolStatus.failed);
        expect(feed.item().previewCode, isNull);
        expect(feed.events.whereType<FileEdited>(), isEmpty);
        feed.preview('late');
        expect(feed.item().status, ToolStatus.failed);
      },
    );
  }

  test(
    'preview metadata cannot replace a canonical block or tool identity',
    () {
      final feed = _Feed()
        ..message()
        ..start('Write');
      feed.preview('{"content":"correct');
      expect(feed.item().previewCode, 'correct');
      feed.preview('wrong', id: 'spoofed');
      feed.preview('wrong', name: 'Edit');
      feed.preview('wrong', index: 1);
      expect(feed.transcript.length, 1);
      expect(feed.item().previewCode, 'correct');
    },
  );

  test('authoritative empty canonical input clears sideband content', () {
    final feed = _Feed()..message();
    feed.preview('{"file_path":"fake.dart","content":"fake');
    expect(feed.item().previewCode, 'fake');

    feed.start('Write');
    feed.delta('{}');
    feed.stop();
    feed.whole('Write', {});

    expect(feed.item().path, isNull);
    expect(feed.item().previewCode, isNull);
    expect(feed.item().status, ToolStatus.running);
  });

  test('a different canonical name replaces the same provisional ID', () {
    final feed = _Feed()..message();
    feed.preview('{"file_path":"a.dart","content":"untrusted');
    expect(feed.item().previewCode, 'untrusted');

    feed.start('Edit');
    feed.delta('{"file_path":"b.dart","new_string":"correct"}');
    feed.stop();
    feed.whole('Edit', {'file_path': 'b.dart', 'new_string': 'correct'});

    expect(feed.transcript.length, 1);
    expect(feed.item().tool, 'Edit');
    expect(feed.item().path, 'b.dart');
    expect(feed.item().previewCode, 'correct');
    feed.result();
    expect(feed.item().status, ToolStatus.succeeded);
    expect(feed.events.whereType<FileEdited>(), hasLength(1));
  });

  test('a whole canonical identity mismatch cannot retain preview content', () {
    final feed = _Feed()..message();
    feed.preview('{"file_path":"fake.dart","content":"fake');

    feed.whole('Edit', {});

    expect(feed.transcript.length, 1);
    expect(feed.item().tool, 'Edit');
    expect(feed.item().previewCode, isNull);
    expect(feed.item().path, isNull);
    feed.result();
    expect(feed.item().status, ToolStatus.succeeded);
    expect(feed.events.whereType<FileEdited>(), isEmpty);
  });

  test('a discarded preview ID can be used by a later canonical call', () {
    final feed = _Feed()..message();
    feed.preview('{"content":"unvalidated');
    feed.stream({'type': 'message_stop'});
    expect(feed.transcript.length, 0);

    feed.message('msg-next');
    feed.start('Write');
    feed.delta('{"file_path":"b.dart","content":"fresh"}');
    expect(feed.transcript.length, 1);
    expect(feed.item().previewCode, 'fresh');
    feed.result();
    expect(feed.item().status, ToolStatus.succeeded);
  });

  test('a reused canonical ID uses the new message input, not old input', () {
    final feed = _Feed()
      ..message()
      ..start('Write');
    feed.whole('Write', {'file_path': 'old.dart', 'content': 'old'});
    feed.result();
    feed.stream({'type': 'message_stop'});
    expect(feed.item().status, ToolStatus.succeeded);

    feed.message('msg-next');
    feed.preview('{"file_path":"new.dart","content":"proposed', id: 'write-1');
    expect(feed.item().previewCode, 'proposed');
    feed.start('Write');
    feed.delta('{"file_path":"new.dart","content":"new"}');
    feed.stop();
    feed.whole('Write', {
      'file_path': 'new.dart',
      'content': 'new',
    }, messageId: 'msg-next');
    feed.result();

    expect(feed.item().status, ToolStatus.succeeded);
    expect(feed.item().path, 'new.dart');
    expect(
      feed.events.whereType<FileEdited>().map((event) => event.change.path),
      ['old.dart', 'new.dart'],
    );
  });

  test('preview fragments do not count output a second time', () {
    final feed = _Feed()
      ..message()
      ..start('Write');
    feed.preview('{"content":"preview');
    expect(feed.item().previewCode, 'preview');
    expect(feed.events.whereType<OutputReported>(), isEmpty);
    feed.delta('{"content":"canonical"}');
    expect(feed.events.whereType<OutputReported>(), hasLength(1));
  });

  test('a Write preview grows before its JSON input is complete', () {
    final feed = _Feed()
      ..message()
      ..start('Write');
    feed.delta('{"file_path":"lib/app.dart","content":"class App {');
    expect(feed.item().status, ToolStatus.running);
    expect(feed.item().path, 'lib/app.dart');
    expect(feed.item().target, 'app.dart');
    expect(feed.item().previewCode, 'class App {');
    expect(feed.events.whereType<FileEdited>(), isEmpty);
    feed.delta(r'\n  final title = \"live\";\n}');
    expect(feed.item().previewCode, 'class App {\n  final title = "live";\n}');
    feed.delta('"}');
    expect(feed.transcript.length, 1);
  });

  test('all JSON string escapes survive a boundary at each code unit', () {
    const code = 'a"b\\c/\b\f\n\r\t中😀';
    const input =
        r'{"content":"a\"b\\c\/\b\f\n\r\t\u4e2d\ud83d\ude00","file_path":"C:\\work\\app.dart"}';
    for (var split = 1; split < input.length; split++) {
      final feed = _Feed()
        ..message()
        ..start('Write');
      feed.delta(input.substring(0, split));
      final preview = feed.item().previewCode;
      if (preview != null) {
        expect(code.startsWith(preview), isTrue, reason: 'split $split');
      }
      feed.delta(input.substring(split));
      expect(feed.item().previewCode, code, reason: 'split $split');
      expect(feed.item().path, r'C:\work\app.dart');
    }
  });

  test('single-character deltas decode content before its trailing path', () {
    final feed = _Feed()
      ..message()
      ..start('Write');
    const input = r'{"content":"hi\n\ud83d\ude00","file_path":"lib/app.dart"}';
    for (final unit in input.codeUnits) {
      feed.delta(String.fromCharCode(unit));
    }
    expect(feed.item().previewCode, 'hi\n😀');
    expect(feed.item().path, 'lib/app.dart');
  });

  test('Edit previews replacement code, not the old text', () {
    final feed = _Feed()
      ..message()
      ..start('Edit');
    feed.delta(
      r'{"file_path":"lib/a.dart","old_string":"old","new_string":"new\nli',
    );
    expect(feed.item().previewCode, 'new\nli');
    expect(feed.item().path, 'lib/a.dart');
    expect(feed.events.whereType<FileEdited>(), isEmpty);
  });

  test('MultiEdit keeps replacement fragments separate', () {
    final feed = _Feed()
      ..message()
      ..start('MultiEdit');
    feed.delta(
      r'{"file_path":"lib/a.dart","edits":[{"old_string":"old","new_string":"first"},{"old_string":"x","new_string":"sec',
    );
    expect(feed.item().previewCode, 'first\n\nsec');
  });

  test('NotebookEdit previews cell source', () {
    final feed = _Feed()
      ..message()
      ..start('NotebookEdit');
    feed.delta(r'{"notebook_path":"work.ipynb","new_source":"print(1)');
    expect(feed.item().previewCode, 'print(1)');
    expect(feed.item().path, 'work.ipynb');
  });

  test(
    'interleaved block indices cannot mix file previews or ordinary text',
    () {
      final feed = _Feed()
        ..message()
        ..start('Write');
      feed.start('Edit', index: 1, id: 'edit-2');
      feed.delta('{"file_path":"a.dart","content":"a');
      feed.delta('{"file_path":"b.dart","new_string":"b', index: 1);
      feed.delta('2', index: 1);
      feed.delta('1');
      feed.stream({
        'type': 'content_block_start',
        'index': 2,
        'content_block': {'type': 'text'},
      });
      feed.stream({
        'type': 'content_block_delta',
        'index': 2,
        'delta': {'type': 'text_delta', 'text': 'hello'},
      });
      expect(feed.item().previewCode, 'a1');
      expect(feed.item(1).previewCode, 'b2');
      expect((feed.transcript.itemAt(2) as AssistantTextItem).text, 'hello');
      feed.delta('ignored', index: 9);
      expect(feed.item().previewCode, 'a1');
    },
  );

  test('the whole message corrects a preview without duplicating its row', () {
    final feed = _Feed()
      ..message()
      ..start('Write');
    feed.delta('{"file_path":"a.dart","content":"partial');
    feed.stop();
    expect(feed.item().previewCode, 'partial');
    feed.whole('Write', {'file_path': 'a.dart', 'content': 'final'});
    expect(feed.transcript.length, 1);
    expect(feed.item().previewCode, 'final');
    feed.delta('late');
    expect(feed.item().previewCode, 'final');
    feed.result();
    expect(feed.item().status, ToolStatus.succeeded);
    expect(feed.item().previewCode, isNull);
    expect(feed.events.whereType<FileEdited>(), hasLength(1));
  });

  test('a successful write still becomes the authoritative final diff', () {
    final feed = _Feed()
      ..message()
      ..start('Write');
    feed.delta('{"file_path":"a.dart","content":"partial');
    feed.whole('Write', {'file_path': 'a.dart', 'content': 'final\n'});
    feed.result(
      structured: {
        'type': 'create',
        'filePath': 'a.dart',
        'content': 'final\n',
      },
    );
    final item = feed.transcript.itemAt(0) as CodeDiffItem;
    expect(feed.transcript.length, 1);
    expect(item.lines.first.text, 'final');
    expect(feed.events.whereType<FileEdited>(), hasLength(1));
  });

  test('failed tools do not retain a preview or report a saved edit', () {
    final feed = _Feed()
      ..message()
      ..start('Write');
    feed.delta('{"file_path":"a.dart","content":"partial');
    feed.whole('Write', {'file_path': 'a.dart', 'content': 'final'});
    feed.result(error: true);
    expect(feed.item().status, ToolStatus.failed);
    expect(feed.item().output, 'write failed');
    expect(feed.item().previewCode, isNull);
    expect(feed.events.whereType<FileEdited>(), isEmpty);
    feed.delta('late');
    expect(feed.item().status, ToolStatus.failed);
  });

  test('abandoned input is removed before a new block reuses its index', () {
    final feed = _Feed()
      ..message()
      ..start('Write');
    feed.delta('{"file_path":"a.dart","content":"abandoned');
    feed.stream(
      {'type': 'message_stop'},
      abandoned: {'api_message_id': 'msg-write', 'from_block_index': 0},
    );
    expect(feed.transcript.length, 0);
    feed.message('msg-next');
    feed.start('Write', id: 'write-2');
    feed.delta('{"file_path":"b.dart","content":"fresh');
    expect(feed.item().previewCode, 'fresh');
    expect(feed.item().path, 'b.dart');
  });

  test('new messages cannot reuse a previous input buffer', () {
    final feed = _Feed()
      ..message()
      ..start('Write');
    feed.delta('{"content":"previous');
    feed.message('msg-next');
    feed.start('Write', id: 'write-2');
    feed.delta('{"content":"next');
    expect(feed.item(1).previewCode, 'next');
  });

  test('initial complete input is visible without any JSON deltas', () {
    final feed = _Feed()
      ..message()
      ..start('Write', input: {'file_path': 'a.dart', 'content': 'ready'});
    expect(feed.item().path, 'a.dart');
    expect(feed.item().previewCode, 'ready');
  });

  test(
    'empty content is a real preview and unrelated tools stay unchanged',
    () {
      final feed = _Feed()
        ..message()
        ..start('Write');
      feed.delta('{"file_path":"a.dart","content":""}');
      expect(feed.item().previewCode, '');
      feed.start('Read', index: 1, id: 'read-1');
      feed.delta(
        jsonEncode({'file_path': 'b.dart', 'content': 'not a write'}),
        index: 1,
      );
      expect(feed.item(1).previewCode, isNull);
      feed.stream({
        'type': 'content_block_delta',
        'index': 0,
        'delta': {'type': 'input_json_delta'},
      });
      feed.delta('');
      expect(feed.item().previewCode, '');
    },
  );

  test('denial hides a proposal and late input cannot restart it', () {
    final feed = _Feed()
      ..message()
      ..start('Write');
    feed.delta('{"file_path":"a.dart","content":"partial');
    feed.translator.translate({
      'type': 'system',
      'subtype': 'permission_denied',
      'tool_use_id': 'write-1',
    });
    expect(feed.item().status, ToolStatus.denied);
    expect(feed.item().previewCode, isNull);
    feed.delta('late');
    expect(feed.item().status, ToolStatus.denied);
    expect(feed.item().previewCode, isNull);
    expect(feed.events.whereType<FileEdited>(), isEmpty);
  });

  test(
    'interrupting a partial write ends its preview without a saved edit',
    () {
      final feed = _Feed()
        ..message()
        ..start('Write');
      feed.delta('{"file_path":"a.dart","content":"partial');
      feed.translator.settle();
      expect(feed.item().status, ToolStatus.failed);
      expect(feed.item().previewCode, isNull);
      expect(feed.events.whereType<FileEdited>(), isEmpty);
      feed.delta('late');
      expect(feed.item().status, ToolStatus.failed);
    },
  );

  test('history replay never presents file input as a live preview', () {
    final feed = _Feed();
    feed.translator.replaying = true;
    feed.whole('Write', {'file_path': 'a.dart', 'content': 'history'});
    expect(feed.item().status, ToolStatus.succeeded);
    expect(feed.item().previewCode, isNull);
    expect(feed.events.whereType<FileEdited>(), isEmpty);
  });

  test('nested and quoted lookalike fields do not become file content', () {
    final feed = _Feed()
      ..message()
      ..start('Write');
    feed.delta(
      jsonEncode({
        'meta': {'file_path': 'wrong.dart', 'content': 'wrong'},
        'description': '"content":"wrong"',
        'file_path': 'a.dart',
      }).replaceFirst(RegExp(r'}$'), ','),
    );
    expect(feed.item().previewCode, isNull);
    expect(feed.item().path, 'a.dart');
    feed.delta('"content":"right');
    expect(feed.item().previewCode, 'right');
    expect(feed.item().path, 'a.dart');
  });

  test('malformed non-string complete input does not crash rendering', () {
    final feed = _Feed()..message();
    feed.start('Write', input: {'file_path': 'a.dart', 'content': 123});
    expect(feed.item().previewCode, isNull);
    feed.whole('Write', {'file_path': 'a.dart', 'content': 123});
    expect(feed.item().status, ToolStatus.running);
    expect(feed.item().previewCode, isNull);
  });

  test('late whole messages cannot revive interrupted or denied previews', () {
    final interrupted = _Feed()
      ..message()
      ..start('Write');
    interrupted.delta('{"file_path":"a.dart","content":"partial');
    interrupted.translator.settle();
    interrupted.whole('Write', {'file_path': 'a.dart', 'content': 'late'});
    expect(interrupted.item().status, ToolStatus.failed);
    expect(interrupted.item().previewCode, isNull);

    final denied = _Feed()
      ..message()
      ..start('Write');
    denied.translator.translate({
      'type': 'system',
      'subtype': 'permission_denied',
      'tool_use_id': 'write-1',
    });
    denied.whole('Write', {'file_path': 'a.dart', 'content': 'late'});
    expect(denied.item().status, ToolStatus.denied);
    expect(denied.item().previewCode, isNull);
  });

  test('a tombstoned proposal never returns on a late delta', () {
    final feed = _Feed()
      ..message()
      ..start('Write');
    feed.delta('{"file_path":"a.dart","content":"partial');
    feed.translator.translate({
      'type': 'tombstone',
      'message': {
        'uuid': 'withdrawn',
        'message': {
          'content': [
            {'type': 'tool_use', 'id': 'write-1', 'name': 'Write'},
          ],
        },
      },
    });
    expect(feed.transcript.length, 0);
    feed.delta('late');
    expect(feed.transcript.length, 0);
    expect(feed.events.whereType<FileEdited>(), isEmpty);
  });
}
