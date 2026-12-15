import '../permissions/decision.dart';
import 'tool.dart';

/// Replaces the main agent's current task list, kept in its conversation.
class TodoWriteTool extends Tool {
  const TodoWriteTool();

  @override
  String get name => 'TodoWrite';

  @override
  String get description => '''Creates or replaces the current task list. Send the complete current list on every update. Use it for non-trivial, multi-step work; do not use it for simple questions or single-step requests. An empty list clears it.

Statuses: pending (not started), in_progress (under way), completed (finished), cancelled (no longer needed), failed (blocked; explain why in the item).''';

  @override
  Map<String, Object?> get inputSchema => const {
    'type': 'object',
    'properties': <String, Object?>{
      'todos': {
        'type': 'array',
        'items': {
          'type': 'object',
          'properties': <String, Object?>{
            'id': {'type': 'string'},
            'content': {'type': 'string'},
            'status': {
              'type': 'string',
              'enum': [
                'pending',
                'in_progress',
                'completed',
                'cancelled',
                'failed',
              ],
            },
            'activeForm': {'type': 'string'},
          },
          'required': ['content', 'status'],
          'additionalProperties': false,
        },
      },
    },
    'required': ['todos'],
    'additionalProperties': false,
  };

  @override
  Future<String?> validate(
    Map<String, Object?> input,
    ToolContext context,
  ) async {
    final todos = input['todos'] as List;
    for (final (index, raw) in todos.indexed) {
      final item = raw as Map;
      if ('${item['content']}'.trim().isEmpty) {
        return 'Todo ${index + 1} must have non-empty content';
      }
    }
    return null;
  }

  @override
  Future<PermissionDecision> checkPermissions(
    Map<String, Object?> input,
    ToolContext context,
  ) async => const PermissionAllow(reason: 'session task list');

  @override
  Future<ToolOutput> call(
    Map<String, Object?> input,
    ToolContext context,
  ) async {
    final todos = input['todos'] as List;
    if (todos.isEmpty) return const ToolOutput('Cleared the task list.');

    final resolved = todos.where((raw) {
      final status = (raw as Map)['status'];
      return status == 'completed' || status == 'cancelled';
    }).length;
    final inProgress = todos
        .where((raw) => (raw as Map)['status'] == 'in_progress')
        .length;
    return ToolOutput(
      'Task list updated: $resolved/${todos.length} completed or cancelled; '
      '$inProgress in progress.',
    );
  }
}
