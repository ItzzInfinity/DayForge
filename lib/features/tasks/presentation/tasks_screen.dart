import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/widgets/content_width.dart';
import '../../../core/widgets/error_retry.dart';
import '../../../core/widgets/guarded_action.dart';
import '../../progress/presentation/task_detail_screen.dart';
import '../domain/rollover.dart';
import '../domain/task.dart';
import '../providers.dart';
import 'add_task_fab.dart';
import 'add_task_screen.dart';
import 'task_delete.dart';

class TasksScreen extends ConsumerStatefulWidget {
  const TasksScreen({super.key});

  @override
  ConsumerState<TasksScreen> createState() => _TasksScreenState();
}

class _TasksScreenState extends ConsumerState<TasksScreen> {
  String _query = '';
  final _search = TextEditingController();
  TaskStatus? _statusFilter = TaskStatus.active;
  String? _categoryFilter;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<Task> _filtered(List<Task> tasks) {
    final query = _query.trim().toLowerCase();
    return [
      for (final task in tasks)
        if ((_statusFilter == null || task.status == _statusFilter) &&
            (_categoryFilter == null ||
                task.categories.contains(_categoryFilter)) &&
            (query.isEmpty ||
                task.title.toLowerCase().contains(query) ||
                (task.description?.toLowerCase().contains(query) ?? false)))
          task,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final tasksAsync = ref.watch(tasksProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Tasks')),
      floatingActionButton: const AddTaskFab(
        key: Key('add-task'),
        heroTag: 'fab-tasks',
      ),
      body: ContentWidth(
        child: tasksAsync.when(
          data: (allTasks) {
            // Archived tasks live in Settings → Archived tasks, never here.
            final tasks = [
              for (final task in allTasks)
                if (task.status != TaskStatus.archived) task,
            ];
            if (tasks.isEmpty) {
              return const Center(
                child: Text(
                  'No tasks yet.\nTap + to add your first one.',
                  textAlign: TextAlign.center,
                ),
              );
            }
            final categories = {for (final t in tasks) ...t.categories}.toList()
              ..sort();
            final visible = _filtered(tasks);
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: TextField(
                    key: const Key('task-search'),
                    controller: _search,
                    decoration: InputDecoration(
                      hintText: 'Search tasks…',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              key: const Key('task-search-clear'),
                              icon: const Icon(Icons.clear),
                              tooltip: 'Clear search',
                              onPressed: () {
                                _search.clear();
                                setState(() => _query = '');
                              },
                            ),
                      isDense: true,
                      border: const OutlineInputBorder(),
                    ),
                    onChanged: (v) => setState(() => _query = v),
                  ),
                ),
                SizedBox(
                  height: 48,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    children: [
                      for (final (label, status) in [
                        ('All', null),
                        ('Active', TaskStatus.active),
                        ('Completed', TaskStatus.completed),
                      ])
                        Padding(
                          padding: const EdgeInsets.only(right: 8, top: 8),
                          child: ChoiceChip(
                            key: Key('filter-${label.toLowerCase()}'),
                            label: Text(label),
                            selected: _statusFilter == status,
                            // Tapping the already-selected chip resets to All.
                            onSelected: (_) => setState(
                              () => _statusFilter = _statusFilter == status
                                  ? null
                                  : status,
                            ),
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                      if (categories.isNotEmpty)
                        const Padding(
                          padding: EdgeInsets.only(right: 8, top: 8),
                          child: SizedBox(height: 32, child: VerticalDivider()),
                        ),
                      for (final category in categories)
                        Padding(
                          padding: const EdgeInsets.only(right: 8, top: 8),
                          child: FilterChip(
                            key: Key('filter-cat-$category'),
                            label: Text(category),
                            selected: _categoryFilter == category,
                            onSelected: (selected) => setState(
                              () =>
                                  _categoryFilter = selected ? category : null,
                            ),
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: visible.isEmpty
                      ? const Center(
                          child: Text('No tasks match your filters.'),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.only(bottom: 80),
                          itemCount: visible.length,
                          itemBuilder: (context, index) =>
                              _TaskTile(task: visible[index]),
                        ),
                ),
              ],
            );
          },
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (error, _) => ErrorRetry(
            message: 'Could not load your tasks.',
            error: error,
            onRetry: () => ref.invalidate(tasksProvider),
          ),
        ),
      ),
    );
  }
}

class _TaskTile extends ConsumerWidget {
  const _TaskTile({required this.task});

  final Task task;

  Future<void> _setStatus(
    BuildContext context,
    WidgetRef ref,
    TaskStatus status,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final repo = ref.read(taskRepositoryProvider);
    if (repo == null) return;
    final ok = await guarded(
      context,
      () => repo.setStatus(task.id, status),
      failure: 'Could not update the task.',
    );
    if (!ok || !context.mounted) return;
    ref.invalidate(tasksProvider);
    if (status == TaskStatus.archived) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Archived — find it under Settings → Archived tasks.'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListTile(
      key: ValueKey('task-tile-${task.id}'),
      title: Text(task.title),
      subtitle: Text(
        '${task.startDate} → ${task.endDate} · ${task.durationDays} days'
        '${task.completionMode == CompletionMode.targetDays ? ' · target ${task.targetDays} done' : ''}'
        '${task.recurrence.isIntraday ? ' · ${task.recurrence.targetPerDay}×/day' : ''}'
        '${task.categoryLabel != null ? ' · ${task.categoryLabel}' : ''}',
      ),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => TaskDetailScreen(task: task)),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (task.status != TaskStatus.active)
            Chip(
              label: Text(task.status.name),
              visualDensity: VisualDensity.compact,
            ),
          PopupMenuButton<String>(
            key: ValueKey('task-menu-${task.id}'),
            onSelected: (action) => switch (action) {
              'complete' => _setStatus(context, ref, TaskStatus.completed),
              'reactivate' => _setStatus(context, ref, TaskStatus.active),
              'edit' => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => AddTaskScreen(task: task),
                ),
              ),
              'archive' => _setStatus(context, ref, TaskStatus.archived),
              'delete' => confirmAndDeleteTask(context, ref, task),
              _ => Future<void>.value(),
            },
            itemBuilder: (context) => [
              const PopupMenuItem(value: 'edit', child: Text('Edit')),
              if (task.status == TaskStatus.active)
                const PopupMenuItem(
                  value: 'complete',
                  child: Text('Mark completed'),
                )
              else
                const PopupMenuItem(
                  value: 'reactivate',
                  child: Text('Reactivate'),
                ),
              const PopupMenuItem(value: 'archive', child: Text('Archive')),
              const PopupMenuItem(value: 'delete', child: Text('Delete')),
            ],
          ),
        ],
      ),
    );
  }
}
