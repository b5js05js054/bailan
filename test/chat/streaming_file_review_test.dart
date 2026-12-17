import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/chat_session.dart';
import 'package:baocode/chat/review/change_review.dart';
import 'package:baocode/chat/review/review_store.dart';
import 'package:baocode/kernel/agent_kernel.dart';
import 'package:baocode/kernel/kernel_event.dart';
import 'package:baocode/kernel/kernel_types.dart';
import 'package:baocode/platform/unsaved_files.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Kernel with KernelEventSource implements AgentKernel, WatchesEdits {
  @override
  EditWatch? editWatch;
  @override
  KernelDescriptor get descriptor => KernelDescriptor(
    id: 'file-stream',
    label: 'Fake',
    icon: Icons.bolt,
    description: '',
    create: (_) => this,
  );
  @override
  KernelHealth get health => KernelHealth.idle;
  @override
  String? get sessionId => null;
  @override
  Future<void> get stopped => Future.value();
  @override
  void send(KernelTurn turn) {}
  @override
  void answer(String requestId, InteractionAnswer answer) {}
  @override
  void cancel() {}
  @override
  void restart() {}
  @override
  void prepare() {}
  @override
  void release() {}
  @override
  void dispose() => closeEvents();
}

class _Store implements ReviewStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Review extends ChangeReview {
  _Review() : super(_Store(), root: '/p');
  final calls = <String>[];
  @override
  Future<void> before(String path, {String? turn}) async => calls.add('before');
  @override
  Future<void> streamed(
    String path, {
    required String phase,
    String? original,
    String? turn,
  }) async => calls.add(phase);
  @override
  Future<void> keepAll() async => calls.add('keep');
  @override
  Future<void> undoAll() async => calls.add('undo');
  @override
  List<FileChange> get changes => const [
    FileChange(path: '/p/a.dart', added: 1, removed: 0),
  ];
}

void main() {
  test(
    'prepared abort clears streaming state and restores review actions',
    () async {
      final kernel = _Kernel();
      final review = _Review();
      final session = ChatSession(
        kernel: kernel.descriptor,
        historyCount: 0,
        kernelContext: const KernelContext(cwd: '/p'),
        openReview: (_, {session}) async => review,
      );
      addTearDown(session.dispose);
      kernel.emit(
        FileEditStreaming(
          kernel.nextSeq,
          editId: 'edit',
          path: '/p/a.dart',
          phase: 'begin',
          original: 'old',
        ),
      );
      await pumpEventQueue();
      expect(session.isFileStreaming('/p/a.dart'), isTrue);
      session.keepAllChanges();
      expect(session.undoAllChanges, isNull);
      expect(review.calls, ['begin']);
      kernel.emit(
        FileEditStreaming(
          kernel.nextSeq,
          editId: 'edit',
          path: '/p/a.dart',
          phase: 'abort',
          original: 'old',
        ),
      );
      await pumpEventQueue();
      expect(session.isFileStreaming('/p/a.dart'), isFalse);
      session.keepAllChanges();
      session.undoAllChanges!();
      expect(review.calls, ['begin', 'abort', 'keep', 'undo']);
    },
  );

  test('turn end closes an unfinished real file stream', () async {
    final kernel = _Kernel();
    final review = _Review();
    final session = ChatSession(
      kernel: kernel.descriptor,
      historyCount: 0,
      kernelContext: const KernelContext(cwd: '/p'),
      openReview: (_, {session}) async => review,
    );
    addTearDown(session.dispose);
    kernel.emit(
      FileEditStreaming(
        kernel.nextSeq,
        editId: 'edit',
        path: '/p/a.dart',
        phase: 'begin',
        original: 'old',
      ),
    );
    await pumpEventQueue();
    expect(session.isFileStreaming('/p/a.dart'), isTrue);

    kernel.emit(TurnEnded(kernel.nextSeq, 'turn'));
    await pumpEventQueue();
    expect(session.isFileStreaming('/p/a.dart'), isFalse);
    expect(review.calls, ['begin', 'abort']);
    session.keepAllChanges();
    expect(review.calls.last, 'keep');
  });

  test(
    'buffered preview ending before content does not create a review edit',
    () async {
      final kernel = _Kernel();
      final review = _Review();
      final session = ChatSession(
        kernel: kernel.descriptor,
        historyCount: 0,
        kernelContext: const KernelContext(cwd: '/p'),
        openReview: (_, {session}) async => review,
      );
      addTearDown(session.dispose);
      kernel.emit(
        FileEditStreaming(
          kernel.nextSeq,
          editId: 'edit',
          path: '/p/a.dart',
          phase: 'begin',
          original: 'old',
          previewOnly: true,
        ),
      );
      kernel.emit(TurnEnded(kernel.nextSeq, 'turn'));
      await pumpEventQueue();
      expect(session.isFileStreaming('/p/a.dart'), isFalse);
      expect(review.calls, isEmpty);
    },
  );

  test('edit watch rejects unsaved buffers before taking a baseline', () async {
    final kernel = _Kernel();
    final review = _Review();
    final session = ChatSession(
      kernel: kernel.descriptor,
      historyCount: 0,
      kernelContext: const KernelContext(cwd: '/p'),
      openReview: (_, {session}) async => review,
    );
    addTearDown(session.dispose);
    bool dirty(String path) => path.endsWith('a.dart');
    UnsavedFiles.register(dirty);
    addTearDown(() => UnsavedFiles.unregister(dirty));
    await expectLater(
      kernel.editWatch!.beforeStreamEdit('/p/a.dart'),
      throwsStateError,
    );
    expect(review.calls, isEmpty);
  });
}
