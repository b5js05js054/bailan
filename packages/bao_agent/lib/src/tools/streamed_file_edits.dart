import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../engine/agent_run.dart';
import '../engine/session.dart';
import '../hooks/hooks.dart';
import '../permissions/decision.dart';
import '../util/ids.dart';
import 'diff.dart';
import 'edit_tools.dart';
import 'file_state.dart';
import 'tool.dart';

/// Owns prepared edits and the provisional bytes written to their real targets.
class StreamedFileEdits {
  StreamedFileEdits(this.session);
  final AgentSession session;
  static const maxCodeUnits = 4 * 1024 * 1024;
  static final Map<String, _Edit> _owners = {};
  final Map<AgentRun, _Edit> _prepared = {};
  final Map<String, _Edit> _streams = {};
  final Map<String, ToolOutput> _completed = {};
  bool hasPending(AgentRun run) => _prepared.containsKey(run);
  ({Tool tool, Map<String, Object?> input})? legacyCall(
    Map<String, Object?> input,
    ToolContext context,
  ) {
    final edit = _prepared[context.run];
    if (edit == null || input['content'] is! String) return null;
    if (edit.mode == 'replace_once') {
      final original = edit.original!.text;
      return (
        tool: EditTool(),
        input: {
          'file_path': edit.path,
          'old_string': original.substring(
            edit.prefix.length,
            original.length - edit.suffix.length,
          ),
          'new_string': input['content'],
        },
      );
    }
    return (
      tool: WriteTool(),
      input: {'file_path': edit.path, 'content': input['content']},
    );
  }

  String get _directory =>
      p.join(session.paths.fileHistoryDir(session.sessionId), 'streamed-edits');
  String _path(Map<String, Object?> input, ToolContext context) =>
      session.permissions.absolute('${input['file_path'] ?? ''}', context.cwd);

  String? validateBegin(Map<String, Object?> input, ToolContext context) {
    if (context.run.permissionMode == 'plan') {
      return 'Leave plan mode before editing files.';
    }
    if (input['file_path'] is! String ||
        (input['file_path'] as String).isEmpty) {
      return 'file_path must name a file.';
    }
    if (!const {'create', 'replace_once', 'rewrite'}.contains(input['mode'])) {
      return 'Unknown streamed edit mode.';
    }
    if (_prepared.containsKey(context.run)) {
      return 'Finish or cancel the prepared file edit first.';
    }
    final path = _path(input, context);
    try {
      _checkPath(path);
      if (p.extension(path).toLowerCase() == '.ipynb') {
        return 'Use NotebookEdit for notebooks.';
      }
      if (_owners.containsKey(_key(path))) {
        return 'Another streamed edit owns this file.';
      }
      final type = FileSystemEntity.typeSync(path, followLinks: false);
      if (input['mode'] == 'create') {
        return type == FileSystemEntityType.notFound
            ? null
            : 'The create target already exists.';
      }
      if (type != FileSystemEntityType.file) {
        return 'Read an existing text file before editing it.';
      }
      final file = File(path);
      if (file.lengthSync() > maxCodeUnits * 4) {
        return 'The file is too large for a streamed edit.';
      }
      final record = context.run.readFiles[path];
      if (record == null || record.partial) {
        return 'Read the complete file before a streamed edit.';
      }
      final text = readText(file).text;
      if (text != record.content) {
        return 'The file changed since Read; read it again.';
      }
      if (input['mode'] == 'replace_once') {
        final old = input['old_string'];
        if (old is! String || old.isEmpty) {
          return 'old_string must be a nonempty unique match.';
        }
        final at = text.indexOf(old);
        if (at < 0 || text.indexOf(old, at + 1) >= 0) {
          return 'old_string must match exactly once.';
        }
      }
      return null;
    } on Object catch (error) {
      return '$error';
    }
  }

  Future<PermissionDecision> beginPermissions(
    Map<String, Object?> input,
    ToolContext context,
  ) async {
    final path = _path(input, context);
    PermissionDecision? ask;
    for (final tool in <Tool>[
      EditTool(),
      if (input['mode'] != 'replace_once') WriteTool(),
    ]) {
      final decision = await session.permissions.check(tool, {
        'file_path': path,
      }, context);
      if (decision is PermissionDeny) return decision;
      if (decision is! PermissionAllow) ask ??= decision;
    }
    return ask ?? const PermissionAllow(reason: 'preparedEdit');
  }

  Future<ToolOutput> prepare(
    Map<String, Object?> input,
    ToolContext context,
  ) async {
    final invalid = validateBegin(input, context);
    if (invalid != null) return ToolOutput.error(invalid);
    final path = _path(input, context);
    final file = File(path);
    final bytes = file.existsSync() ? file.readAsBytesSync() : null;
    final before = bytes == null ? null : decodeText(bytes);
    final old = input['old_string'] as String? ?? '';
    final at = input['mode'] == 'replace_once' ? before!.text.indexOf(old) : 0;
    final edit = _Edit(
      id: newUuid(),
      context: context,
      path: path,
      mode: input['mode'] as String,
      originalBytes: bytes,
      original: before,
      prefix: input['mode'] == 'replace_once'
          ? before!.text.substring(0, at)
          : '',
      suffix: input['mode'] == 'replace_once'
          ? before!.text.substring(at + old.length)
          : '',
      policy: _policy(context.run),
    );
    _prepared[context.run] = edit;
    _owners[_key(path)] = edit;
    try {
      _journal(edit, 'prepared');
    } on Object {
      _release(edit);
      rethrow;
    }
    return ToolOutput(
      'Prepared ${edit.mode} for $path. Call StreamFileContent next with only content.',
      result: {'edit_id': edit.id, 'filePath': path, 'state': 'prepared'},
    );
  }

  String? validateContent(Map<String, Object?> input, ToolContext context) {
    if (_completed.containsKey(context.toolUseId)) return null;
    final edit = _prepared[context.run];
    if (edit == null) return 'Call BeginFileEdit before StreamFileContent.';
    if (edit.streamId != null && edit.streamId != context.toolUseId) {
      return 'Only one content call may use a prepared edit.';
    }
    if (input.length != 1 || input['content'] is! String) {
      return 'Only a string content parameter is allowed.';
    }
    if ((input['content'] as String).length > maxCodeUnits) {
      return 'Streamed file content exceeds the size limit.';
    }
    if (edit.parser != null &&
        (!edit.parser!.complete || edit.parser!.text != input['content'])) {
      return 'The final input differs from the streamed content or is incomplete.';
    }
    return null;
  }

  Future<PermissionDecision> contentPermissions(
    Map<String, Object?> input,
    ToolContext context,
  ) async {
    final edit = _prepared[context.run];
    if (edit == null) return const PermissionDeny('No file edit is prepared.');
    if (context.run.permissionMode == 'plan') {
      return const PermissionDeny('Leave plan mode before editing files.');
    }
    if (_policy(context.run) != edit.policy) {
      return beginPermissions({
        'file_path': edit.path,
        'mode': edit.mode,
      }, context);
    }
    return const PermissionAllow(reason: 'preparedEdit');
  }

  Future<void> open(ToolContext context) async {
    context.cancel.check();
    if (_completed.containsKey(context.toolUseId)) {
      throw const ToolFailure('The content call is already complete.');
    }
    final edit = _prepared[context.run];
    if (edit == null) throw const ToolFailure('No file edit is prepared.');
    if (edit.streamId == context.toolUseId) return;
    if (edit.streamId != null) {
      throw const ToolFailure(
        'The prepared edit already has a content stream.',
      );
    }
    edit.streamId = context.toolUseId;
    edit.streamContext = context;
    edit.parser = _ContentJson();
    _streams[context.toolUseId] = edit;
    final verdict = await session.permissions.check(
      StreamFileContentTool(),
      const {},
      context,
    );
    final legacy = edit.mode == 'replace_once' ? 'Edit' : 'Write';
    final bodyHook = session.hooks.hooks.any(
      (hook) =>
          (hook.event == HookEvent.preToolUse ||
              hook.event == HookEvent.permissionRequest) &&
          !(hook.type == 'callback' && hook.text == 'baocode-before-edit') &&
          (hook.matches('StreamFileContent') || hook.matches(legacy)),
    );
    edit.bufferOnly =
        verdict is! PermissionAllow ||
        _policy(context.run) != edit.policy ||
        bodyHook;
    _event(edit, 'begin');
  }

  Future<void> add(String toolUseId, String partialJson) async {
    final edit = _streams[toolUseId];
    if (edit == null) {
      throw const ToolFailure('This content stream is no longer active.');
    }
    try {
      edit.streamContext!.cancel.check();
      _checkPolicy(edit);
      final changed = edit.parser!.add(partialJson);
      if (changed && !edit.bufferOnly) await _apply(edit, edit.parser!.text);
    } on Object {
      await abort(toolUseId, 'invalid or interrupted content stream');
      rethrow;
    }
  }

  Future<ToolOutput> finish(
    Map<String, Object?> input,
    ToolContext context,
  ) async {
    if (_completed[context.toolUseId] case final output?) return output;
    final edit = _prepared[context.run];
    if (edit == null) return ToolOutput.error('No file edit is prepared.');
    final invalid = validateContent(input, context);
    if (invalid != null) {
      await _abortEdit(edit, invalid);
      return ToolOutput.error(invalid);
    }
    try {
      context.cancel.check();
      _checkPolicy(edit);
      edit.streamId ??= context.toolUseId;
      edit.streamContext ??= context;
      final content = input['content'] as String;
      if (edit.appliedText != content) await _apply(edit, content);
      _verify(edit);
      final candidate = edit.prefix + content + edit.suffix;
      context.run.readFiles[edit.path] = FileRecord(
        content: candidate.replaceAll('\r\n', '\n'),
        modified: File(edit.path).lastModifiedSync(),
      );
      session.fileChanged(edit.path);
      final output = ToolOutput(
        'Wrote ${edit.path}.',
        result: {
          'type': edit.original == null ? 'create' : 'update',
          'filePath': edit.path,
          'content': candidate,
          'originalFile': edit.original?.text,
          'structuredPatch': patchJson(
            diffLines(edit.original?.text ?? '', candidate),
          ),
          'userModified': false,
        },
      );
      _journal(edit, 'committed');
      _event(edit, 'commit', content: candidate);
      _release(edit);
      _deleteJournal(edit);
      _completed[context.toolUseId] = output;
      if (_completed.length > 128) _completed.remove(_completed.keys.first);
      return output;
    } on Object catch (error) {
      await _abortEdit(edit, '$error');
      return ToolOutput.error('$error');
    }
  }

  Future<void> _apply(_Edit edit, String content) async {
    edit.streamContext!.cancel.check();
    _checkPolicy(edit);
    if (content.length > maxCodeUnits) {
      throw const ToolFailure('Streamed file content exceeds the size limit.');
    }
    _verify(edit);
    final candidate = edit.prefix + content + edit.suffix;
    final bytes = (edit.original ?? const FileText('')).encode(candidate);
    if (decodeText(bytes).text != candidate.replaceAll('\r\n', '\n')) {
      throw const ToolFailure(
        'The file encoding cannot represent the generated text without loss.',
      );
    }
    if (!edit.tracked) {
      await session.checkpoints.track(edit.path);
      edit.tracked = true;
      edit.streamContext!.cancel.check();
      _checkPolicy(edit);
      _verify(edit);
    }
    edit.pendingHash = _hash(bytes);
    _journal(edit, 'writing');
    final file = File(edit.path);
    file.parent.createSync(recursive: true);
    _checkPath(edit.path);
    if (edit.originalBytes == null && edit.lastBytes == null) {
      file.createSync(exclusive: true);
      edit.lastBytes = const [];
    }
    if (edit.mode == 'create' &&
        _startsWith(bytes, edit.lastBytes ?? const [])) {
      final sink = file.openSync(mode: FileMode.writeOnlyAppend);
      try {
        sink.writeFromSync(bytes, edit.lastBytes?.length ?? 0);
        sink.flushSync();
      } finally {
        sink.closeSync();
      }
    } else {
      file.writeAsBytesSync(bytes, flush: true);
    }
    edit.lastBytes = bytes;
    edit.appliedText = content;
    edit.pendingHash = null;
    _journal(edit, 'applied');
    _event(edit, 'delta', content: candidate);
  }

  void _verify(_Edit edit) {
    _checkPath(edit.path);
    final file = File(edit.path);
    final current = file.existsSync() ? file.readAsBytesSync() : null;
    if (!_same(current, edit.lastBytes ?? edit.originalBytes)) {
      throw const ToolFailure(
        'File conflict: the target changed outside this edit.',
      );
    }
  }

  Future<void> abort(String toolUseId, String reason) async {
    final edit = _streams[toolUseId];
    if (edit != null) await _abortEdit(edit, reason);
  }

  Future<void> abortRun(AgentRun run, String reason) async {
    final edit = _prepared[run];
    if (edit != null) await _abortEdit(edit, reason);
  }

  Future<void> _abortEdit(_Edit edit, String reason) async {
    if (!identical(_prepared[edit.context.run], edit)) return;
    var conflict = false;
    try {
      _checkPath(edit.path);
      final file = File(edit.path);
      final now = file.existsSync() ? file.readAsBytesSync() : null;
      final owned = edit.lastBytes != null && _same(now, edit.lastBytes);
      final pending =
          now != null &&
          edit.pendingHash != null &&
          _hash(now) == edit.pendingHash;
      if (edit.lastBytes != null || edit.pendingHash != null) {
        if (owned || pending) {
          if (edit.originalBytes == null) {
            if (file.existsSync()) file.deleteSync();
          } else {
            file.writeAsBytesSync(edit.originalBytes!, flush: true);
          }
          session.forgetRead(edit.path);
          session.fileChanged(edit.path);
        } else {
          conflict = true;
        }
      }
    } on Object {
      conflict = true;
    }
    _event(
      edit,
      conflict ? 'conflict' : 'abort',
      reason: reason,
      content: edit.original?.text ?? '',
    );
    _release(edit);
    if (conflict) {
      _journal(edit, 'conflict');
    } else {
      _deleteJournal(edit);
    }
  }

  void _release(_Edit edit) {
    _prepared.remove(edit.context.run);
    if (edit.streamId != null) _streams.remove(edit.streamId);
    if (identical(_owners[_key(edit.path)], edit)) {
      _owners.remove(_key(edit.path));
    }
  }

  String _policy(AgentRun run) => jsonEncode([
    run.permissionMode,
    [
      for (final r in session.permissions.rules) [r.behavior, r.text, r.root],
    ],
    [
      for (final hook in session.hooks.hooks)
        if (hook.event == HookEvent.preToolUse ||
            hook.event == HookEvent.permissionRequest)
          [
            hook.event,
            hook.type,
            hook.text,
            hook.matcher,
            hook.source,
            hook.spec,
          ],
    ],
  ]);
  void _checkPolicy(_Edit edit) {
    if (_policy(edit.context.run) != edit.policy) {
      throw const ToolFailure(
        'File edit permissions or hooks changed; prepare the edit again.',
      );
    }
  }

  void _event(_Edit edit, String phase, {String? content, String? reason}) =>
      session.emit({
        'type': 'file_edit_stream',
        'phase': phase,
        'tool_use_id': edit.streamId,
        'edit_id': edit.id,
        'file_path': edit.path,
        'original': edit.original?.text,
        'content': content ?? edit.original?.text ?? '',
        'seq': ++edit.seq,
        'parent_tool_use_id': edit.context.run.parentToolUseId,
        'reason': ?reason,
        if (edit.bufferOnly && phase == 'begin') 'preview_only': true,
      });
  File _record(_Edit edit) => File(p.join(_directory, '${edit.id}.json'));
  void _journal(_Edit edit, String state) {
    final file = _record(edit);
    file.parent.createSync(recursive: true);
    final next = File('${file.path}.next');
    next.writeAsStringSync(
      jsonEncode({
        'version': 1,
        'state': state,
        'path': edit.path,
        'edit_id': edit.id,
        'original': edit.originalBytes == null
            ? null
            : base64Encode(edit.originalBytes!),
        'last_hash': edit.lastBytes == null ? null : _hash(edit.lastBytes!),
        'pending_hash': edit.pendingHash,
        'draft': edit.parser?.text,
      }),
      flush: true,
    );
    next.renameSync(file.path);
  }

  void _deleteJournal(_Edit edit) {
    final file = _record(edit);
    if (file.existsSync()) file.deleteSync();
  }

  /// Only targets still equal to our last provisional bytes are recovered.
  Future<void> recover() async {
    final dir = Directory(_directory);
    if (!dir.existsSync()) return;
    for (final file in dir.listSync().whereType<File>().where(
      (f) => f.path.endsWith('.json'),
    )) {
      try {
        final data = jsonDecode(file.readAsStringSync()) as Map;
        if (data['state'] == 'conflict') continue;
        if (data['state'] == 'committed' || data['state'] == 'prepared') {
          file.deleteSync();
          continue;
        }
        final path = data['path'] as String;
        if (_owners.containsKey(_key(path))) continue;
        _checkPath(path);
        final target = File(path);
        final current = target.existsSync() ? target.readAsBytesSync() : null;
        final digest = current == null ? null : _hash(current);
        if (digest != null &&
            (digest == data['last_hash'] || digest == data['pending_hash'])) {
          if (data['original'] == null) {
            target.deleteSync();
          } else {
            target.writeAsBytesSync(
              base64Decode(data['original'] as String),
              flush: true,
            );
          }
          session.forgetRead(path);
          session.fileChanged(path);
          file.deleteSync();
        } else if (current == null && data['original'] == null) {
          file.deleteSync();
        } else {
          session.emitSystem('informational', {
            'level': 'warning',
            'content':
                'An interrupted file edit conflicts with $path; its recovery record was retained.',
          });
        }
      } on Object {
        /* Never guess how to restore an unreadable record. */
      }
    }
  }

  static String _key(String path) =>
      Platform.isWindows ? p.normalize(path).toLowerCase() : p.normalize(path);
  static String _hash(List<int> bytes) => sha256.convert(bytes).toString();
  static bool _same(List<int>? a, List<int>? b) => a == null || b == null
      ? a == null && b == null
      : a.length == b.length && _startsWith(a, b);
  static bool _startsWith(List<int> a, List<int> b) {
    if (a.length < b.length) return false;
    for (var i = 0; i < b.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static void _checkPath(String path) {
    var current = p.normalize(path);
    while (true) {
      if (FileSystemEntity.typeSync(current, followLinks: false) ==
          FileSystemEntityType.link) {
        throw const ToolFailure(
          'Streamed edits cannot traverse symbolic links.',
        );
      }
      final parent = p.dirname(current);
      if (parent == current) break;
      current = parent;
    }
  }
}

class _Edit {
  _Edit({
    required this.id,
    required this.context,
    required this.path,
    required this.mode,
    required this.originalBytes,
    required this.original,
    required this.prefix,
    required this.suffix,
    required this.policy,
  });
  final String id;
  final ToolContext context;
  final String path;
  final String mode;
  final List<int>? originalBytes;
  final FileText? original;
  final String prefix;
  final String suffix;
  final String policy;
  String? streamId;
  ToolContext? streamContext;
  _ContentJson? parser;
  List<int>? lastBytes;
  String? appliedText;
  String? pendingHash;
  bool tracked = false;
  bool bufferOnly = false;
  int seq = 0;
}

class BeginFileEditTool extends Tool {
  @override
  String get name => 'BeginFileEdit';
  @override
  String get description =>
      'Prepare a streamed code file edit before generating content. '
      'Use create for a new file, replace_once with exact unique old_string for a local edit, '
      'or rewrite for a deliberate whole-file replacement. Read existing files completely first. '
      'After success call StreamFileContent in your next response. Preparation does not modify the target.';
  @override
  Map<String, Object?> get inputSchema => const {
    'type': 'object',
    'properties': {
      'file_path': {'type': 'string'},
      'mode': {
        'type': 'string',
        'enum': ['create', 'replace_once', 'rewrite'],
      },
      'old_string': {'type': 'string'},
    },
    'required': ['file_path', 'mode'],
    'additionalProperties': false,
  };
  @override
  String? describe(Map<String, Object?> input) => input['file_path'] as String?;
  @override
  String? ruleContent(Map<String, Object?> input) => describe(input);
  @override
  Future<String?> validate(
    Map<String, Object?> input,
    ToolContext context,
  ) async => context.session.streamedEdits.validateBegin(input, context);
  @override
  Future<PermissionDecision> checkPermissions(
    Map<String, Object?> input,
    ToolContext context,
  ) => context.session.streamedEdits.beginPermissions(input, context);
  @override
  Future<ToolOutput> call(Map<String, Object?> input, ToolContext context) =>
      context.session.streamedEdits.prepare(input, context);
}

class StreamFileContentTool extends Tool {
  @override
  String get name => 'StreamFileContent';
  @override
  String get description =>
      'Generate content for the one edit prepared with BeginFileEdit. '
      'replace_once takes only replacement text; create and rewrite take the complete file. '
      'The host applies content incrementally. Supply only content, and call no other tool in parallel.';
  @override
  Map<String, Object?> get inputSchema => const {
    'type': 'object',
    'properties': {
      'content': {'type': 'string'},
    },
    'required': ['content'],
    'additionalProperties': false,
  };
  @override
  Future<String?> validate(
    Map<String, Object?> input,
    ToolContext context,
  ) async => context.session.streamedEdits.validateContent(input, context);
  @override
  Future<PermissionDecision> checkPermissions(
    Map<String, Object?> input,
    ToolContext context,
  ) => context.session.streamedEdits.contentPermissions(input, context);
  @override
  Future<ToolOutput> call(Map<String, Object?> input, ToolContext context) =>
      context.session.streamedEdits.finish(input, context);
}

/// Strict incremental parser for exactly one content string. No execution uses
/// the UI's tolerant preview parser or repairs incomplete JSON.
class _ContentJson {
  final _text = StringBuffer();
  final _key = StringBuffer();
  int _state = 0;
  bool _escape = false;
  int _unicodeLeft = 0;
  int _unicode = 0;
  int? _high;
  int _wireLength = 0;
  String get text => _text.toString();
  bool get complete => _state == 7 && _high == null;
  bool add(String fragment) {
    _wireLength += fragment.length;
    if (_wireLength > StreamedFileEdits.maxCodeUnits * 6 + 64) _fail();
    final before = _text.length;
    for (final unit in fragment.codeUnits) {
      if (_state == 4) {
        if (_unicodeLeft > 0) {
          final digit = unit >= 48 && unit <= 57
              ? unit - 48
              : unit >= 65 && unit <= 70
              ? unit - 55
              : unit >= 97 && unit <= 102
              ? unit - 87
              : -1;
          if (digit < 0) _fail();
          _unicode = (_unicode << 4) | digit;
          if (--_unicodeLeft == 0) _append(_unicode);
          continue;
        }
        if (_escape) {
          _escape = false;
          if (unit == 117) {
            _unicodeLeft = 4;
            _unicode = 0;
          } else {
            final decoded = switch (unit) {
              34 => 34,
              92 => 92,
              47 => 47,
              98 => 8,
              102 => 12,
              110 => 10,
              114 => 13,
              116 => 9,
              _ => -1,
            };
            if (decoded < 0) _fail();
            _append(decoded);
          }
          continue;
        }
        if (unit == 92) {
          _escape = true;
        } else if (unit == 34) {
          if (_high != null) _fail();
          _state = 5;
        } else {
          if (unit < 32) _fail();
          _append(unit);
        }
        continue;
      }
      if (_state == 2) {
        if (unit == 34) {
          if (_key.toString() != 'content') _fail();
          _state = 3;
        } else {
          if (unit < 32 || unit == 92 || _key.length >= 7) _fail();
          _key.writeCharCode(unit);
        }
        continue;
      }
      if (unit == 32 || unit == 9 || unit == 10 || unit == 13) continue;
      switch (_state) {
        case 0:
          if (unit != 123) _fail();
          _state = 1;
        case 1:
          if (unit != 34) _fail();
          _state = 2;
        case 3:
          if (unit != 58) _fail();
          _state = 6;
        case 6:
          if (unit != 34) _fail();
          _state = 4;
        case 5:
          if (unit != 125) _fail();
          _state = 7;
        default:
          _fail();
      }
    }
    return before != _text.length;
  }

  void _append(int unit) {
    if (_high case final high?) {
      if (unit < 0xdc00 || unit > 0xdfff) _fail();
      _text.writeCharCode(high);
      _text.writeCharCode(unit);
      _high = null;
    } else if (unit >= 0xd800 && unit <= 0xdbff) {
      _high = unit;
    } else {
      if (unit >= 0xdc00 && unit <= 0xdfff) _fail();
      _text.writeCharCode(unit);
    }
    if (_text.length > StreamedFileEdits.maxCodeUnits) _fail();
  }

  Never _fail() =>
      throw const ToolFailure('Invalid or oversized StreamFileContent JSON.');
}
