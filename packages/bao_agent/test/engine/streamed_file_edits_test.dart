import 'dart:convert';
import 'dart:io';

import 'package:bao_agent/src/permissions/decision.dart';
import 'package:bao_agent/src/tools/file_state.dart';
import 'package:bao_agent/src/tools/streamed_file_edits.dart';
import 'package:bao_agent/src/tools/tool.dart';
import 'package:bao_agent/src/util/cancel.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../support/harness.dart';

void main() {
  late Harness h;
  late StreamedFileEdits edits;

  ToolContext context([String id = 'stream-1']) => ToolContext(
    session: h.engine.session,
    run: h.engine.session.mainRun,
    toolUseId: id,
    cancel: CancelToken(),
  );

  Future<void> prepare(
    String path, {
    String mode = 'create',
    String? old,
  }) async {
    final input = <String, Object?>{
      'file_path': path,
      'mode': mode,
      'old_string': ?old,
    };
    final tool = BeginFileEditTool();
    expect(await tool.validate(input, context('begin')), isNull);
    final result = await tool.call(input, context('begin'));
    expect(result.isError, isFalse, reason: result.text);
  }

  void remember(String path) {
    final file = File(path);
    h.engine.session.mainRun.readFiles[path] = FileRecord(
      content: readText(file).text,
      modified: file.lastModifiedSync(),
    );
  }

  setUp(() async {
    h = await Harness.start(permissionMode: 'acceptEdits');
    await h.request('initialize');
    edits = h.engine.session.streamedEdits;
  });

  tearDown(() async {
    await edits.abortRun(h.engine.session.mainRun, 'test cleanup');
    await h.dispose();
  });

  test(
    'target contains each fragment before the tool input is complete',
    () async {
      final path = p.join(h.cwd, 'live.dart');
      await prepare(path);
      await edits.open(context());
      await edits.add('stream-1', '{"content":"class A');
      expect(File(path).readAsStringSync(), 'class A');
      await edits.add('stream-1', ' {}\\n');
      expect(File(path).readAsStringSync(), 'class A {}\n');
      await edits.add('stream-1', '"}');
      final result = await edits.finish({'content': 'class A {}\n'}, context());
      expect(result.isError, isFalse);
      expect((result.result as Map)['originalFile'], isNull);
      final events = h.of('file_edit_stream');
      expect(events.where((e) => e['phase'] == 'delta'), hasLength(2));
      expect(events.last['phase'], 'commit');
      expect(events.map((e) => e['seq']).toSet().length, events.length);
    },
  );

  test(
    'replacement keeps the original prefix and suffix during generation',
    () async {
      final path = p.join(h.cwd, 'existing.dart');
      File(path).writeAsStringSync('before\nold\nafter\n');
      remember(path);
      await prepare(path, mode: 'replace_once', old: 'old');
      await edits.open(context());
      await edits.add('stream-1', '{"content":"new');
      expect(File(path).readAsStringSync(), 'before\nnew\nafter\n');
      await edits.add('stream-1', 'er"}');
      expect(File(path).readAsStringSync(), 'before\nnewer\nafter\n');
      final result = await edits.finish({'content': 'newer'}, context());
      expect(result.isError, isFalse);
      expect((result.result as Map)['originalFile'], 'before\nold\nafter\n');
    },
  );

  test(
    'abort restores an existing file and removes a newly created file',
    () async {
      final path = p.join(h.cwd, 'new.txt');
      await prepare(path);
      await edits.open(context());
      await edits.add('stream-1', '{"content":"partial');
      await edits.abort('stream-1', 'cancelled');
      expect(File(path).existsSync(), isFalse);
      File(path).writeAsStringSync('old');
      remember(path);
      await prepare(path, mode: 'rewrite');
      await edits.open(context('stream-2'));
      await edits.add('stream-2', '{"content":"partial');
      await edits.abort('stream-2', 'cancelled');
      expect(File(path).readAsStringSync(), 'old');
    },
  );

  test('external edits survive a conflict and conditional abort', () async {
    final path = p.join(h.cwd, 'conflict.txt');
    await prepare(path);
    await edits.open(context());
    await edits.add('stream-1', '{"content":"agent');
    File(path).writeAsStringSync('user change');
    await expectLater(
      edits.add('stream-1', ' more'),
      throwsA(isA<ToolFailure>()),
    );
    await edits.abort('stream-1', 'cancelled');
    expect(File(path).readAsStringSync(), 'user change');
    expect(h.of('file_edit_stream').last['phase'], 'conflict');
  });

  test('changed baseline is rejected even when mtime is unchanged', () async {
    final path = p.join(h.cwd, 'stale.txt');
    File(path).writeAsStringSync('old');
    remember(path);
    final modified = File(path).lastModifiedSync();
    File(path).writeAsStringSync('user');
    File(path).setLastModifiedSync(modified);
    expect(
      await BeginFileEditTool().validate({
        'file_path': path,
        'mode': 'rewrite',
      }, context()),
      isNotNull,
    );
  });

  test('create never overwrites an existing target', () async {
    final path = p.join(h.cwd, 'taken.txt');
    File(path).writeAsStringSync('user');
    expect(
      await BeginFileEditTool().validate({
        'file_path': path,
        'mode': 'create',
      }, context()),
      isNotNull,
    );
    expect(File(path).readAsStringSync(), 'user');
  });

  test(
    'JSON escapes and surrogate pairs survive single code unit fragments',
    () async {
      final path = p.join(h.cwd, 'unicode.txt');
      await prepare(path);
      await edits.open(context());
      const wire = r'{"content":"a\n\u4e2d\ud83d\ude80\\\""}';
      for (final unit in wire.codeUnits) {
        await edits.add('stream-1', String.fromCharCode(unit));
      }
      final text = (jsonDecode(wire) as Map)['content'] as String;
      expect(File(path).readAsStringSync(), text);
      expect(
        (await edits.finish({'content': text}, context())).isError,
        isFalse,
      );
    },
  );

  for (final malformed in [
    '{"other":"bad"}',
    '{"content":5}',
    '{"content":"a","content":"b"}',
    '{"content":"a","extra":true}',
    r'{"content":"bad\x"}',
  ]) {
    test(
      'invalid content input is rejected and rolled back: $malformed',
      () async {
        final path = p.join(h.cwd, 'invalid.txt');
        await prepare(path);
        await edits.open(context());
        await expectLater(
          edits.add('stream-1', malformed),
          throwsA(isA<ToolFailure>()),
        );
        await edits.abort('stream-1', 'invalid input');
        expect(File(path).existsSync(), isFalse);
      },
    );
  }

  test(
    'final content cannot replace a different streamed proposal silently',
    () async {
      final path = p.join(h.cwd, 'mismatch.txt');
      await prepare(path);
      await edits.open(context());
      await edits.add('stream-1', '{"content":"first"}');
      final result = await edits.finish({'content': 'different'}, context());
      expect(result.isError, isTrue);
      expect(File(path).existsSync(), isFalse);
    },
  );

  test('same stream identity cannot append again after commit', () async {
    final path = p.join(h.cwd, 'once.txt');
    await prepare(path);
    await edits.open(context());
    await edits.add('stream-1', '{"content":"saved"}');
    expect(
      (await edits.finish({'content': 'saved'}, context())).isError,
      isFalse,
    );
    await expectLater(
      edits.add('stream-1', 'again'),
      throwsA(isA<ToolFailure>()),
    );
    expect(File(path).readAsStringSync(), 'saved');
  });

  test('original CRLF encoding is preserved at each revision', () async {
    final path = p.join(h.cwd, 'crlf.txt');
    File(path).writeAsStringSync('a\r\nold\r\nz\r\n');
    remember(path);
    await prepare(path, mode: 'replace_once', old: 'old');
    await edits.open(context());
    await edits.add('stream-1', '{"content":"x\\ny');
    expect(File(path).readAsStringSync(), 'a\r\nx\r\ny\r\nz\r\n');
  });

  test(
    'legacy Edit deny rules also reject preparing a streamed edit',
    () async {
      final denied = await Harness.start(
        permissionMode: 'acceptEdits',
        settings: {
          'permissions': {
            'deny': ['Edit'],
          },
        },
      );
      try {
        await denied.request('initialize');
        final verdict = await BeginFileEditTool().checkPermissions(
          {'file_path': p.join(denied.cwd, 'no.txt'), 'mode': 'create'},
          ToolContext(
            session: denied.engine.session,
            run: denied.engine.session.mainRun,
            toolUseId: 'b',
            cancel: CancelToken(),
          ),
        );
        expect(verdict, isA<PermissionDeny>());
      } finally {
        await denied.dispose();
      }
    },
  );

  test(
    'BOM encodings and CRLF fragments remain readable after commit',
    () async {
      for (final encoding in ['utf8bom', 'utf16le', 'utf16be']) {
        final path = p.join(h.cwd, '$encoding.txt');
        final original = FileText(
          'before\nold\nafter\n',
          crlf: true,
          encoding: encoding,
        );
        File(path).writeAsBytesSync(original.encode(original.text));
        remember(path);
        await prepare(path, mode: 'replace_once', old: 'old');
        final active = context(encoding);
        await edits.open(active);
        await edits.add(encoding, '{"content":"x\\r');
        expect(
          File(path).readAsBytesSync(),
          original.encode('before\nx\r\nafter\n'),
        );
        await edits.add(encoding, '\\ny"}');
        expect(
          (await edits.finish({'content': 'x\r\ny'}, active)).isError,
          isFalse,
        );
        expect(
          File(path).readAsBytesSync(),
          original.encode('before\nx\r\ny\nafter\n'),
        );
        expect(
          h.engine.session.mainRun.readFiles[path]!.content,
          readText(File(path)).text,
        );
      }
    },
  );

  test(
    'changing permissions during generation rolls back provisional writes',
    () async {
      final path = p.join(h.cwd, 'mode.txt');
      await prepare(path);
      await edits.open(context());
      await edits.add('stream-1', '{"content":"first');
      h.engine.session.permissionMode = 'plan';
      await expectLater(
        edits.add('stream-1', ' later'),
        throwsA(isA<ToolFailure>()),
      );
      expect(File(path).existsSync(), isFalse);
      expect(edits.hasPending(h.engine.session.mainRun), isFalse);
    },
  );

  test('cancelling before the next fragment rolls back the target', () async {
    final path = p.join(h.cwd, 'cancelled.txt');
    await prepare(path);
    final active = context();
    await edits.open(active);
    await edits.add('stream-1', '{"content":"partial');
    active.cancel.cancel();
    await expectLater(edits.add('stream-1', ' later'), throwsA(anything));
    expect(File(path).existsSync(), isFalse);
    expect(edits.hasPending(h.engine.session.mainRun), isFalse);
  });

  test('full-body hooks buffer content until final authorization', () async {
    final hooked = await Harness.start(
      permissionMode: 'acceptEdits',
      settings: {
        'hooks': {
          'PreToolUse': [
            {
              'matcher': 'Write',
              'hooks': [
                {'type': 'command', 'command': 'echo allowed'},
              ],
            },
          ],
        },
      },
    );
    try {
      await hooked.request('initialize');
      final manager = hooked.engine.session.streamedEdits;
      final path = p.join(hooked.cwd, 'hooked.txt');
      final active = ToolContext(
        session: hooked.engine.session,
        run: hooked.engine.session.mainRun,
        toolUseId: 'hooked',
        cancel: CancelToken(),
      );
      expect(
        (await manager.prepare({
          'file_path': path,
          'mode': 'create',
        }, active)).isError,
        isFalse,
      );
      await manager.open(active);
      await manager.add('hooked', '{"content":"complete"}');
      expect(File(path).existsSync(), isFalse);
      expect(
        (await manager.finish({'content': 'complete'}, active)).isError,
        isFalse,
      );
      expect(File(path).readAsStringSync(), 'complete');
      expect(hooked.of('file_edit_stream').last['preview_only'], isNull);
    } finally {
      await hooked.engine.session.streamedEdits.abortRun(
        hooked.engine.session.mainRun,
        'cleanup',
      );
      await hooked.dispose();
    }
  });

  test(
    'recovery restores owned bytes and preserves externally changed targets',
    () async {
      final directory = Directory(
        p.join(
          h.engine.session.paths.fileHistoryDir(h.engine.session.sessionId),
          'streamed-edits',
        ),
      )..createSync(recursive: true);
      final owned = File(p.join(h.cwd, 'owned.txt'))
        ..writeAsStringSync('partial');
      final changed = File(p.join(h.cwd, 'changed.txt'))
        ..writeAsStringSync('user');
      for (final file in [owned, changed]) {
        File(p.join(directory.path, '${p.basename(file.path)}.json'))
            .writeAsStringSync(
              jsonEncode({
                'version': 1,
                'state': 'applied',
                'path': file.path,
                'original': base64Encode(utf8.encode('original')),
                'last_hash': sha256.convert(utf8.encode('partial')).toString(),
              }),
            );
      }
      await edits.recover();
      expect(owned.readAsStringSync(), 'original');
      expect(changed.readAsStringSync(), 'user');
      expect(
        File(p.join(directory.path, 'owned.txt.json')).existsSync(),
        isFalse,
      );
      expect(
        File(p.join(directory.path, 'changed.txt.json')).existsSync(),
        isTrue,
      );
    },
  );

  test('a failed preparation journal releases the target ownership', () async {
    final path = p.join(h.cwd, 'retry-prepare.txt');
    final blocker = File(
      p.join(
        h.engine.session.paths.fileHistoryDir(h.engine.session.sessionId),
        'streamed-edits',
      ),
    );
    blocker.parent.createSync(recursive: true);
    blocker.writeAsStringSync('blocks the journal directory');
    await expectLater(
      edits.prepare({'file_path': path, 'mode': 'create'}, context()),
      throwsA(isA<FileSystemException>()),
    );
    blocker.deleteSync();
    expect(edits.hasPending(h.engine.session.mainRun), isFalse);
    await prepare(path);
  });
}
