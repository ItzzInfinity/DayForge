import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers.dart';
import '../../../core/utils/date_utils.dart';
import '../../../core/widgets/content_width.dart';
import '../../../core/widgets/error_retry.dart';
import '../../quotes/domain/quotes.dart';
import '../../quotes/providers.dart';
import '../../tasks/domain/task.dart';
import '../../tasks/presentation/add_task_fab.dart';
import '../../tasks/presentation/add_task_screen.dart';
import '../../tasks/providers.dart';
import '../data/daily_log_repository.dart';
import '../domain/daily_log.dart';
import '../providers.dart';

class TodayScreen extends ConsumerStatefulWidget {
  const TodayScreen({super.key});

  @override
  ConsumerState<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends ConsumerState<TodayScreen> {
  /// Completed tasks stay hidden behind the `^` toggle so the screen is
  /// about what's left (or the celebration once everything is done).
  bool _showCompleted = false;

  /// Tasks ticked a moment ago: they stay in place, fading, for a beat
  /// before sinking into "Completed today", so the tick is seen rather than
  /// the card teleporting away. Ids leave the set when the fade ends.
  final _lingering = <String>{};
  Set<String> _lastPending = {};

  @override
  Widget build(BuildContext context) {
    final date = ref.watch(currentDateProvider);
    final dateKey = toDateKey(date);
    final tasksAsync = ref.watch(tasksProvider);

    final theme = Theme.of(context);
    return Scaffold(
      // Brand top-left: the app name with today's date tucked under it.
      appBar: AppBar(
        toolbarHeight: 68,
        centerTitle: false,
        title: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('DayForge', style: theme.textTheme.titleLarge),
            Text(
              'Today · $dateKey',
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      floatingActionButton: const AddTaskFab(
        key: Key('add-task-today'),
        heroTag: 'fab-today',
      ),
      body: ContentWidth(
        wide: true,
        child: LayoutBuilder(
          builder: (context, box) {
            final twoColumns = box.maxWidth >= ContentWidth.twoColumnBreakpoint;
            return tasksAsync.when(
              data: (tasks) {
                if (tasks.isEmpty) return const _OnboardingEmpty();
                final active = [
                  for (final task in tasks)
                    if (task.isActiveOn(date)) task,
                ];
                if (active.isEmpty) {
                  return const Center(
                    child: Text(
                      'Nothing scheduled for today.\n'
                      'Your tasks have ended, start later, or are paused — '
                      'see the Tasks tab.',
                      textAlign: TextAlign.center,
                    ),
                  );
                }
                // Ticked tasks sink below the pending ones so the focus stays on
                // what's left; a banner celebrates when everything is done.
                final logs = {
                  for (final task in active)
                    task.id: ref.watch(todayLogProvider(task.id)),
                };
                bool done(Task task) =>
                    logs[task.id]?.value?.completed ?? false;
                final pendingNow = {
                  for (final task in active)
                    if (!done(task)) task.id,
                };
                // Pending → done since the last build: hold the card in place.
                _lingering.addAll(
                  _lastPending
                      .difference(pendingNow)
                      .where((id) => active.any((t) => t.id == id)),
                );
                _lastPending = pendingNow;
                _lingering.removeWhere((id) => !active.any((t) => t.id == id));
                final pending = [
                  for (final task in active)
                    if (!done(task) || _lingering.contains(task.id)) task,
                ];
                final completed = [
                  for (final task in active)
                    if (done(task) && !_lingering.contains(task.id)) task,
                ];
                final allDone =
                    pending.isEmpty && logs.values.every((log) => log.hasValue);

                final completedSection = <Widget>[
                  if (completed.isNotEmpty)
                    _CompletedHeader(
                      count: completed.length,
                      expanded: _showCompleted,
                      onToggle: () =>
                          setState(() => _showCompleted = !_showCompleted),
                    ),
                  if (_showCompleted)
                    for (final task in completed)
                      _TodayCard(task: task, dateKey: dateKey),
                ];

                if (allDone) {
                  // Everything ticked: celebrate front and centre; the completed
                  // cards stay tucked behind the toggle.
                  if (!_showCompleted) {
                    return Column(
                      children: [
                        const _DailyQuoteCard(),
                        const Expanded(
                          child: Center(
                            child: SingleChildScrollView(
                              child: _AllDoneBanner(),
                            ),
                          ),
                        ),
                        ...completedSection,
                        const SizedBox(height: 8),
                      ],
                    );
                  }
                  return ListView(
                    // Bottom room so the + button never covers the last card.
                    padding: const EdgeInsets.fromLTRB(8, 8, 8, 88),
                    children: [
                      const _DailyQuoteCard(),
                      const _AllDoneBanner(),
                      ...completedSection,
                    ],
                  );
                }

                return ListView(
                  // Bottom room so the + button never covers the last card.
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 88),
                  children: [
                    const _DailyQuoteCard(),
                    ...inColumns([
                      for (final task in pending)
                        _LingerFade(
                          key: ValueKey('linger-${task.id}'),
                          lingering: _lingering.contains(task.id),
                          onDone: () =>
                              setState(() => _lingering.remove(task.id)),
                          child: _TodayCard(task: task, dateKey: dateKey),
                        ),
                    ], twoColumns: twoColumns),
                    ...completedSection,
                  ],
                );
              },
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => ErrorRetry(
                message: 'Could not load your tasks.',
                error: error,
                onRetry: () => ref.invalidate(tasksProvider),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// First-run experience: a brand-new account lands here, so this is where
/// the core loop gets explained.
class _OnboardingEmpty extends StatelessWidget {
  const _OnboardingEmpty();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.flag_outlined,
              size: 48,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 16),
            Text(
              'Build a habit in three steps',
              style: theme.textTheme.titleLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            for (final step in const [
              '1.  Add a task and choose how many days it should run.',
              '2.  Tick it off here every day — with an optional note.',
              '3.  Watch your streak grow on the Progress tab.',
            ])
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  step,
                  style: theme.textTheme.bodyMedium,
                  textAlign: TextAlign.center,
                ),
              ),
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const Key('onboarding-add-task'),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const AddTaskScreen()),
              ),
              icon: const Icon(Icons.add),
              label: const Text('Add your first task'),
            ),
          ],
        ),
      ),
    );
  }
}

/// A fresh motivational quote each day from the bundled rotation.
class _DailyQuoteCard extends ConsumerWidget {
  const _DailyQuoteCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final quote = ref.watch(dailyQuoteProvider);
    final theme = Theme.of(context);
    return Padding(
      key: const Key('daily-quote'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '“${quote.text}”',
            style: theme.textTheme.bodyMedium?.copyWith(
              fontStyle: FontStyle.italic,
            ),
          ),
          if (quote.author.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '— ${quote.author}',
                textAlign: TextAlign.right,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Collapsible "Completed today (N)" row. Collapsed it shows `^` — tapping
/// reveals the ticked tasks; tapping again hides them.
class _CompletedHeader extends StatelessWidget {
  const _CompletedHeader({
    required this.count,
    required this.expanded,
    required this.onToggle,
  });

  final int count;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      expanded: expanded,
      child: InkWell(
        key: const Key('completed-toggle'),
        onTap: onToggle,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Row(
            children: [
              Text(
                'Completed today ($count)',
                key: const Key('completed-header'),
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const Spacer(),
              // Turns instead of swapping glyphs, so the toggle reads as one
              // control changing state.
              AnimatedRotation(
                turns: expanded ? 0.5 : 0,
                duration: const Duration(milliseconds: 200),
                child: const ExcludeSemantics(
                  child: Icon(Icons.keyboard_arrow_up, size: 20),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Shown once every task active today is ticked — a small celebration so
/// finishing the day feels like something.
class _AllDoneBanner extends StatelessWidget {
  const _AllDoneBanner();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return TweenAnimationBuilder<double>(
      key: const Key('all-done-banner'),
      tween: Tween(begin: 0.0, end: 1.0),
      duration: const Duration(milliseconds: 600),
      curve: Curves.elasticOut,
      builder: (context, value, child) => Transform.scale(
        scale: 0.8 + 0.2 * value,
        child: Opacity(opacity: value.clamp(0.0, 1.0), child: child),
      ),
      child: Card(
        margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        color: theme.colorScheme.primaryContainer,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            children: [
              const ExcludeSemantics(
                child: Text('🎉', style: TextStyle(fontSize: 40)),
              ),
              const SizedBox(height: 8),
              Text(
                'All done for today!',
                style: theme.textTheme.titleLarge?.copyWith(
                  color: theme.colorScheme.onPrimaryContainer,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Every task is ticked. Enjoy the rest of your day — '
                'your streaks thank you.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onPrimaryContainer,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Fades a just-ticked card, then reports back so the screen can move it
/// into "Completed today". Frame-driven (no Timer), so it settles under
/// `pumpAndSettle` and never outlives its widget.
class _LingerFade extends StatelessWidget {
  const _LingerFade({
    super.key,
    required this.lingering,
    required this.onDone,
    required this.child,
  });

  final bool lingering;
  final VoidCallback onDone;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedOpacity(
      opacity: lingering ? 0.35 : 1,
      duration: const Duration(milliseconds: 450),
      curve: Curves.easeIn,
      onEnd: lingering ? onDone : null,
      child: child,
    );
  }
}

class _TodayCard extends ConsumerWidget {
  const _TodayCard({required this.task, required this.dateKey});

  final Task task;
  final String dateKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final logAsync = ref.watch(todayLogProvider(task.id));
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: logAsync.when(
        data: (log) => _TodayEntry(
          // Stable per task+day so typing state survives provider refreshes.
          key: ValueKey('entry-${task.id}-$dateKey'),
          task: task,
          dateKey: dateKey,
          log: log,
        ),
        loading: () => ListTile(
          title: Text(task.title),
          trailing: const SizedBox(
            height: 20,
            width: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
        error: (error, _) => ListTile(
          title: Text(task.title),
          subtitle: Text(
            'Could not load today\'s entry. ${friendlyError(error)}',
          ),
          trailing: IconButton(
            key: ValueKey('retry-log-${task.id}'),
            icon: const Icon(Icons.refresh),
            tooltip: 'Retry',
            onPressed: () => ref.invalidate(todayLogProvider(task.id)),
          ),
        ),
      ),
    );
  }
}

class _TodayEntry extends ConsumerStatefulWidget {
  const _TodayEntry({
    super.key,
    required this.task,
    required this.dateKey,
    required this.log,
  });

  final Task task;
  final String dateKey;
  final DailyLog? log;

  @override
  ConsumerState<_TodayEntry> createState() => _TodayEntryState();
}

class _TodayEntryState extends ConsumerState<_TodayEntry> {
  late bool _completed = widget.log?.completed ?? false;
  late int _count = widget.log?.count ?? (_completed ? 1 : 0);
  late final TextEditingController _remark = TextEditingController(
    text: widget.log?.remark ?? '',
  );
  late String _savedRemark = widget.log?.remark ?? '';

  /// Taps whose write has not finished; while any are in flight the local
  /// optimistic state wins over whatever the (older) provider data says.
  int _pendingWrites = 0;
  Timer? _remarkDebounce;

  // Captured while mounted: a remark typed just before the card unmounts
  // (ticking collapses it, switching tabs) is still flushed in dispose(),
  // where `ref` can no longer be used.
  late ProviderContainer _container;
  DailyLogRepository? _repo;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _container = ProviderScope.containerOf(context);
  }

  @override
  void didUpdateWidget(_TodayEntry old) {
    super.didUpdateWidget(old);
    final log = widget.log;
    if (log == old.log || _pendingWrites > 0) return;
    // External change (notification action, another device, a refresh):
    // show it rather than the state copied at init.
    _completed = log?.completed ?? false;
    _count = log?.count ?? (_completed ? 1 : 0);
    final incoming = log?.remark ?? '';
    // Only adopt a new remark if the user has no unsaved edits in the field.
    if (_remark.text.trim() == _savedRemark && incoming != _savedRemark) {
      _remark.text = incoming;
      _savedRemark = incoming;
    }
  }

  @override
  void dispose() {
    _remarkDebounce?.cancel();
    final text = _remark.text.trim();
    final repo = _repo;
    if (repo != null && text != _savedRemark) {
      final taskId = widget.task.id;
      final container = _container;
      repo
          .setRemark(taskId, widget.dateKey, text)
          .then((_) {
            container.invalidate(todayLogProvider(taskId));
            container.invalidate(taskLogsProvider(taskId));
          })
          .catchError((Object e) => debugPrint('remark flush failed: $e'));
    }
    _remark.dispose();
    super.dispose();
  }

  int get _dayNumber =>
      fromDateKey(
        widget.dateKey,
      ).difference(fromDateKey(widget.task.startDate)).inDays +
      1;

  Future<void> _toggle(bool value) async {
    setState(() => _completed = value);
    final repo = ref.read(dailyLogRepositoryProvider);
    if (repo == null) return;
    // Ticking collapses this card: write any half-typed note first.
    unawaited(_saveRemark());
    _pendingWrites++;
    try {
      await repo.setCompleted(widget.task.id, widget.dateKey, completed: value);
      ref.invalidate(todayLogProvider(widget.task.id));
      ref.invalidate(taskLogsProvider(widget.task.id));
      if (value && mounted) _showEncouragement();
    } catch (_) {
      if (!mounted) return;
      setState(() => _completed = !value);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save. Try again.')),
      );
    } finally {
      _pendingWrites--;
    }
  }

  /// Intraday tasks count ticks instead of flipping a checkbox: +1 per
  /// glass of water, and the day completes when the target is reached —
  /// which, under the majority rule, can be short of the day's full count,
  /// so ticking continues past the tick mark.
  Future<void> _tick(int delta) async {
    final target = widget.task.targetPerDay;
    final max = widget.task.maxPerDay;
    final previous = _count;
    final optimistic = (_count + delta).clamp(0, max);
    setState(() {
      _count = optimistic;
      _completed = optimistic >= target;
    });
    final repo = ref.read(dailyLogRepositoryProvider);
    if (repo == null) return;
    unawaited(_saveRemark());
    _pendingWrites++;
    try {
      await repo.addTick(
        widget.task.id,
        widget.dateKey,
        target: target,
        max: max,
        delta: delta,
      );
      ref.invalidate(todayLogProvider(widget.task.id));
      ref.invalidate(taskLogsProvider(widget.task.id));
      if (delta > 0 && mounted) _showEncouragement();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _count = previous;
        _completed = previous >= target;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save. Try again.')),
      );
    } finally {
      _pendingWrites--;
    }
  }

  void _showEncouragement() {
    final quote = encouragementQuote();
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(milliseconds: 2500),
          content: Text(
            '✓ ${quote.text}'
            '${quote.author.isEmpty ? '' : ' — ${quote.author}'}',
          ),
        ),
      );
  }

  Future<void> _saveRemark() async {
    _remarkDebounce?.cancel();
    final text = _remark.text.trim();
    if (text == _savedRemark) return;
    final repo = ref.read(dailyLogRepositoryProvider);
    if (repo == null) return;
    try {
      await repo.setRemark(widget.task.id, widget.dateKey, text);
      _savedRemark = text;
      ref.invalidate(todayLogProvider(widget.task.id));
      ref.invalidate(taskLogsProvider(widget.task.id));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save the remark. Try again.')),
      );
    }
  }

  String get _subtitle =>
      'Day $_dayNumber of ${widget.task.durationDays}'
      '${widget.task.categoryLabel != null ? ' · ${widget.task.categoryLabel}' : ''}';

  /// Intraday tile: n/target with −1 and +1, and a check once the day's
  /// target is reached.
  Widget _counterTile(BuildContext context) {
    final theme = Theme.of(context);
    final target = widget.task.targetPerDay;
    final max = widget.task.maxPerDay;
    return ListTile(
      key: ValueKey('counter-${widget.task.id}'),
      leading: Icon(
        _completed ? Icons.check_circle : Icons.repeat,
        color: _completed ? theme.colorScheme.primary : null,
      ),
      title: Text(widget.task.title),
      subtitle: Text('$_subtitle · ${widget.task.recurrence.summary}'),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            key: ValueKey('untick-${widget.task.id}'),
            icon: const Icon(Icons.remove),
            tooltip: 'Undo one ${widget.task.title}',
            onPressed: _count == 0 ? null : () => _tick(-1),
          ),
          Text(
            // Read as "how far to done" until the day is done, then as
            // "how far to perfect" — the denominator that still means
            // something to the user at that moment.
            _completed ? '$_count/$max' : '$_count/$target',
            key: ValueKey('count-${widget.task.id}'),
            style: theme.textTheme.titleMedium,
          ),
          IconButton(
            key: ValueKey('tick-${widget.task.id}'),
            icon: const Icon(Icons.add),
            tooltip: 'Record one ${widget.task.title}',
            onPressed: _count >= max ? null : () => _tick(1),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    _repo = ref.read(dailyLogRepositoryProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.task.recurrence.isIntraday)
          _counterTile(context)
        else
          CheckboxListTile(
            key: ValueKey('tick-${widget.task.id}'),
            value: _completed,
            onChanged: (v) => _toggle(v ?? false),
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(widget.task.title),
            subtitle: Text(_subtitle),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Focus(
            onFocusChange: (focused) {
              if (!focused) _saveRemark();
            },
            child: TextField(
              key: ValueKey('remark-${widget.task.id}'),
              controller: _remark,
              // A compact pill rather than a bare underline repeated on every
              // card: it reads as one quiet "add a note" action until used.
              decoration: InputDecoration(
                hintText: 'Add note…',
                prefixIcon: const Icon(Icons.edit_note, size: 18),
                prefixIconConstraints: const BoxConstraints(minWidth: 36),
                isDense: true,
                filled: true,
                fillColor: Theme.of(
                  context,
                ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(20),
                  borderSide: BorderSide.none,
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
              ),
              textInputAction: TextInputAction.done,
              onChanged: (_) {
                _remarkDebounce?.cancel();
                _remarkDebounce = Timer(
                  const Duration(milliseconds: 700),
                  _saveRemark,
                );
              },
              onSubmitted: (_) => _saveRemark(),
            ),
          ),
        ),
      ],
    );
  }
}
