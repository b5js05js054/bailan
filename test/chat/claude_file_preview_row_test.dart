import 'package:baocode/chat/chat_models.dart';
import 'package:baocode/chat/side_panel/file_open.dart';
import 'package:baocode/chat/widgets/chat_item_view.dart';
import 'package:baocode/chat/widgets/code_citation.dart';
import 'package:baocode/chat/widgets/step_header.dart'
    show StepBody, StepHeader;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

ToolCallItem _write({
  String? previewCode = 'class App {}',
  ToolStatus status = ToolStatus.running,
  String? output,
}) => ToolCallItem(
  kind: ToolKind.edit,
  tool: 'Write',
  label: 'Writing',
  target: 'app.dart',
  path: 'lib/app.dart',
  previewCode: previewCode,
  status: status,
  output: output,
);

Future<void> _pump(
  WidgetTester tester,
  ToolCallItem item, {
  bool? expanded,
  CodeBlockColorizer? colorizeBlock,
  bool settlePreview = true,
  bool disableAnimations = false,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(disableAnimations: disableAnimations),
        child: child!,
      ),
      home: Scaffold(
        body: CodeCitationScope(
          colorizeBlock: colorizeBlock,
          child: ChatItemView(
            item: item,
            expanded: expanded ?? defaultExpanded(item),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  if (settlePreview) await tester.pump(const Duration(milliseconds: 160));
}

void main() {
  testWidgets('reduced motion shows file content immediately', (tester) async {
    await _pump(
      tester,
      _write(previewCode: 'hello world'),
      settlePreview: false,
      disableAnimations: true,
    );
    expect(
      tester.widget<MarkdownCodeBlock>(find.byType(MarkdownCodeBlock)).code,
      'hello world',
    );
  });
  testWidgets('code preview reveals chunks with bounded catch-up', (
    tester,
  ) async {
    await _pump(tester, _write(previewCode: ''), settlePreview: false);
    const code = 'class App { int first = 1; int second = 2; }';
    await _pump(tester, _write(previewCode: code), settlePreview: false);
    expect(
      tester.widget<MarkdownCodeBlock>(find.byType(MarkdownCodeBlock)).code,
      isNot(code),
    );
    await tester.pump(const Duration(milliseconds: 32));
    final partial = tester
        .widget<MarkdownCodeBlock>(find.byType(MarkdownCodeBlock))
        .code;
    expect(partial, isNotEmpty);
    expect(code.startsWith(partial), isTrue);
    await tester.pump(const Duration(milliseconds: 160));
    expect(
      tester.widget<MarkdownCodeBlock>(find.byType(MarkdownCodeBlock)).code,
      code,
    );
  });
  test('only running file previews expand automatically', () {
    expect(defaultExpanded(_write()), isTrue);
    expect(defaultExpanded(_write(previewCode: '')), isTrue);
    expect(defaultExpanded(_write(previewCode: null)), isFalse);
    expect(
      defaultExpanded(
        const CodeDiffItem(
          fileName: 'a.py',
          directory: '',
          lines: [],
          streamed: true,
        ),
      ),
      isTrue,
    );
    for (final status in [
      ToolStatus.succeeded,
      ToolStatus.failed,
      ToolStatus.denied,
    ]) {
      expect(defaultExpanded(_write(status: status)), isFalse);
    }
  });

  testWidgets('a running Write renders its file and updates in the same slot', (
    tester,
  ) async {
    await _pump(tester, _write());

    expect(find.byType(MarkdownCodeBlock), findsOneWidget);
    expect(find.text('Writing app.dart'), findsOneWidget);
    expect(find.text('class App {}'), findsOneWidget);
    final original = tester.element(find.byType(MarkdownCodeBlock));

    await _pump(tester, _write(previewCode: 'class App { int count = 1; }'));

    expect(find.byType(MarkdownCodeBlock), findsOneWidget);
    expect(tester.element(find.byType(MarkdownCodeBlock)), same(original));
    expect(find.text('class App { int count = 1; }'), findsOneWidget);
    expect(find.text('class App {}'), findsNothing);
  });

  testWidgets('a manually collapsed preview stays closed through updates', (
    tester,
  ) async {
    var item = _write();
    bool? manualExpanded;
    late StateSetter rebuild;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              final expanded = manualExpanded ?? defaultExpanded(item);
              return ChatItemView(
                item: item,
                expanded: expanded,
                onToggle: () => setState(() => manualExpanded = !expanded),
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(MarkdownCodeBlock), findsOneWidget);
    await tester.tap(find.byType(StepHeader));
    await tester.pump();
    expect(manualExpanded, isFalse);
    expect(find.byType(MarkdownCodeBlock), findsNothing);

    rebuild(() => item = _write(previewCode: 'class App { int count = 2; }'));
    await tester.pump();
    expect(find.byType(MarkdownCodeBlock), findsNothing);

    await tester.tap(find.byType(StepHeader));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    expect(find.text('class App { int count = 2; }'), findsOneWidget);
  });

  testWidgets('proposed input is not presented as a saved file citation', (
    tester,
  ) async {
    final existence = FileExistence(null);
    addTearDown(existence.dispose);
    final opened = <FileOpenRequest>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FileOpenScope(
            root: '/project',
            onOpen: opened.add,
            existence: existence,
            child: ChatItemView(item: _write(), expanded: true),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(MarkdownCodeBlock), findsOneWidget);
    expect(find.byType(CodeCitationCard), findsNothing);
    expect(tester.widget<StepHeader>(find.byType(StepHeader)).onOpen, isNull);
    await tester.tap(find.byType(StepHeader));
    expect(opened, isEmpty);
  });

  testWidgets('empty preview text still has a body while input arrives', (
    tester,
  ) async {
    await _pump(tester, _write(previewCode: ''));
    expect(find.byType(MarkdownCodeBlock), findsOneWidget);
    expect(tester.takeException(), isNull);

    await _pump(tester, _write(previewCode: null));
    expect(find.byType(MarkdownCodeBlock), findsNothing);
    expect(find.byType(StepBody), findsNothing);
  });

  testWidgets('terminal statuses replace the preview with ordinary output', (
    tester,
  ) async {
    for (final status in [
      ToolStatus.succeeded,
      ToolStatus.failed,
      ToolStatus.denied,
    ]) {
      await _pump(tester, _write());
      expect(find.byType(MarkdownCodeBlock), findsOneWidget);

      await _pump(
        tester,
        _write(
          status: status,
          previewCode: null,
          output: 'ordinary $status output',
        ),
        expanded: true,
      );

      expect(find.byType(MarkdownCodeBlock), findsNothing);
      expect(find.text('class App {}'), findsNothing);
      expect(find.text('ordinary $status output'), findsOneWidget);
    }
  });

  testWidgets('terminal statuses never render stale proposed input', (
    tester,
  ) async {
    for (final status in [
      ToolStatus.succeeded,
      ToolStatus.failed,
      ToolStatus.denied,
    ]) {
      await _pump(tester, _write(status: status), expanded: true);
      expect(find.byType(MarkdownCodeBlock), findsNothing);
      expect(find.byType(StepBody), findsNothing);
    }
  });

  testWidgets('long preview code is height-limited and scrolls horizontally', (
    tester,
  ) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final code = List.generate(
      100,
      (line) => 'final veryLongVariableName$line = "${'x' * 120}";',
    ).join('\n');
    for (final width in [800.0, 320.0]) {
      await tester.binding.setSurfaceSize(Size(width, 600));
      await _pump(
        tester,
        _write(previewCode: code),
        settlePreview: false,
        disableAnimations: true,
      );

      final body = tester.widget<StepBody>(find.byType(StepBody));
      expect(body.maxHeight, CodeCitationCard.maxCodeHeight);
      expect(body.padding, EdgeInsets.zero);
      expect(body.followEnd, isTrue);
      expect(body.scrollbar, isTrue);
      final horizontal = find.descendant(
        of: find.byType(MarkdownCodeBlock),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Scrollable &&
              widget.axisDirection == AxisDirection.right,
        ),
      );
      expect(horizontal, findsOneWidget);
      final position = tester.state<ScrollableState>(horizontal).position;
      expect(position.maxScrollExtent, greaterThan(0));
      position.jumpTo(position.maxScrollExtent);
      await tester.pump();
      expect(position.pixels, position.maxScrollExtent);

      final vertical = find.descendant(
        of: find.byType(StepBody),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Scrollable && widget.axisDirection == AxisDirection.up,
        ),
      );
      expect(tester.getSize(vertical).height, lessThanOrEqualTo(220));
      expect(
        tester.state<ScrollableState>(vertical).position.maxScrollExtent,
        greaterThan(0),
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('preview blocks use the file extension for syntax coloring', (
    tester,
  ) async {
    const red = TextStyle(color: Color(0xffff0000));
    String? language;
    await _pump(
      tester,
      _write(),
      colorizeBlock: (foundLanguage, code) async {
        language = foundLanguage;
        return [
          for (final line in code.split('\n'))
            [TextSpan(text: line, style: red)],
        ];
      },
    );
    await tester.pump();

    expect(language, 'dart');
    final colored = <String>[];
    for (final text in tester.widgetList<RichText>(find.byType(RichText))) {
      text.text.visitChildren((span) {
        if (span is TextSpan && span.style == red) colored.add(span.text ?? '');
        return true;
      });
    }
    expect(colored, contains('class App {}'));
  });
}
