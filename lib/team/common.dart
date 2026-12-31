import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'api.dart';

const roleNames = {
  'owner': '所有者',
  'admin': '管理员',
  'member': '成员',
  'guest': '访客',
  'developer': '开发成员',
  'viewer': '只读成员',
};

String roleName(Json item) => roleNames[item['role']] ?? '成员';
String dateOf(dynamic seconds) {
  if (seconds is! int) return '未设置';
  final time = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
  return time.toString().split('.').first.substring(0, 16);
}

String shortId(String id) => id.length > 8 ? id.substring(0, 8) : id;
String person(Json row) => '${labelOf(row)} · ${shortId(idOf(row))}';
Map<String, String> options(Iterable<Json> items) => {
  for (final item in items) idOf(item): person(item),
};

void notice(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

Future<void> openPage(BuildContext context, String title, Widget child) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: Text(title, overflow: TextOverflow.ellipsis)),
          body: SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 960),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );

/// Flutter Web exposes the default selectable content as a read-only
/// editor, whose value is not announced until focus on some browsers.
/// Expose the visible text as its name without changing copy/selection.
class ReadableText extends StatelessWidget {
  const ReadableText(this.text, {super.key, this.style});
  final String text;
  final TextStyle? style;
  @override
  Widget build(BuildContext context) =>
      SelectableText(text, semanticsLabel: text, style: style);
}

class Blank extends StatelessWidget {
  const Blank(
    this.text, {
    super.key,
    this.icon = Icons.inbox_outlined,
    this.retry,
  });
  final IconData icon;
  final String text;
  final VoidCallback? retry;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Mark(icon),
          const SizedBox(height: 12),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 14,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          if (retry != null) ...[
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: retry,
              icon: const Icon(Icons.refresh),
              label: const Text('重试'),
            ),
          ],
        ],
      ),
    ),
  );
}

/// Only the newest authorized data is renderable. Coalesce updates while a
/// previous request is still loading, including events raised by other tabs.
class TeamQuery extends StatefulWidget {
  const TeamQuery(
    this.api,
    this.load,
    this.builder, {
    super.key,
    this.onDenied,
  });
  final TeamApi api;
  final Future<Json> Function() load;
  final Widget Function(Json) builder;
  final VoidCallback? onDenied;
  @override
  State<TeamQuery> createState() => _TeamQueryState();
}

class _TeamQueryState extends State<TeamQuery> {
  Json? data;
  String? error;
  bool pending = false, again = false;

  @override
  void initState() {
    super.initState();
    widget.api.addListener(load);
    load();
  }

  @override
  void dispose() {
    widget.api.removeListener(load);
    super.dispose();
  }

  Future<void> load() async {
    if (!mounted || widget.api.closed) return;
    if (pending) {
      again = true;
      return;
    }
    pending = true;
    if (error != null) setState(() => error = null);
    try {
      final value = await widget.load();
      if (mounted && !widget.api.closed) setState(() => data = value);
    } catch (e) {
      if (!mounted || widget.api.closed) return;
      setState(() {
        data = null;
        error = explain(e);
      });
      if (e is TeamError && e.denied) widget.onDenied?.call();
    } finally {
      pending = false;
      if (again) {
        again = false;
        load();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (error != null)
      return Blank(error!, icon: Icons.cloud_off_outlined, retry: load);
    if (data == null) return const Center(child: CircularProgressIndicator());
    return widget.builder(data!);
  }
}

class TeamList extends StatelessWidget {
  const TeamList(this.children, {super.key});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 960),
      child: ListView.separated(
        padding: EdgeInsets.all(
          MediaQuery.sizeOf(context).width < 600 ? 12 : 20,
        ),
        itemCount: children.length,
        itemBuilder: (_, i) => children[i],
        separatorBuilder: (_, _) => const SizedBox(height: 16),
      ),
    ),
  );
}

class Section extends StatelessWidget {
  const Section(
    this.title,
    this.children, {
    super.key,
    this.actions = const [],
    this.note,
  });
  final String title;
  final String? note;
  final List<Widget> children, actions;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surface,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: theme.colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(10),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
            child: Wrap(
              spacing: 12,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (actions.isNotEmpty)
                  Wrap(spacing: 8, runSpacing: 4, children: actions),
              ],
            ),
          ),
          if (note != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
              child: Text(
                note!,
                style: theme.textTheme.bodySmall?.copyWith(
                  height: 1.5,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          if (children.isNotEmpty) const Divider(height: 1),
          ...children,
        ],
      ),
    );
  }
}

class Mark extends StatelessWidget {
  const Mark(this.icon, {super.key});
  final IconData icon;
  @override
  Widget build(BuildContext context) => Container(
    width: 34,
    height: 34,
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(9),
    ),
    child: Icon(
      icon,
      size: 18,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    ),
  );
}

InputDecoration searchDecoration(BuildContext context, String label) {
  final colors = Theme.of(context).colorScheme;
  const border = OutlineInputBorder(
    borderRadius: BorderRadius.all(Radius.circular(20)),
    borderSide: BorderSide.none,
  );
  return InputDecoration(
    labelText: label,
    floatingLabelBehavior: FloatingLabelBehavior.never,
    labelStyle: TextStyle(fontSize: 14, color: colors.onSurfaceVariant),
    prefixIcon: const Icon(Icons.search, size: 19),
    prefixIconConstraints: const BoxConstraints.tightFor(width: 38, height: 40),
    isDense: true,
    contentPadding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
    filled: true,
    fillColor: colors.surfaceContainerLow,
    enabledBorder: border,
    focusedBorder: border.copyWith(
      borderSide: BorderSide(color: colors.onSurfaceVariant),
    ),
  );
}

class Field {
  const Field(
    this.key,
    this.label, {
    this.initial = '',
    this.choices,
    this.choicesFor,
    this.searchText,
    this.searchLabel = '搜索已加载的消息',
    this.required = false,
    this.secret = false,
    this.lines = 1,
    this.hint,
    this.when,
    this.multiple = false,
  });
  final String key, label, searchLabel;
  final dynamic initial;
  final Map<String, String>? choices;
  final Map<String, String> Function(Json)? choicesFor;
  final Map<String, String>? searchText;
  Map<String, String>? optionsFor(Json values) =>
      choicesFor?.call(values) ?? choices;
  final bool required, secret, multiple;
  final int lines;
  final String? hint;
  final bool Function(Json values)? when;
}

/// A source review can be invalidated even while the current form is busy.
/// Drop its own route immediately, including any dropdown above it.
class DialogScope {
  ModalRoute<dynamic>? route;

  Future<Json?> show(BuildContext context, WidgetBuilder builder) async {
    final navigator = Navigator.of(context, rootNavigator: true);
    // Register exactly once, before the first frame. A dismissed editor can
    // rebuild during its exit animation after the confirmation has opened.
    // Its builder must never take back the active route.
    final next = DialogRoute<Json>(
      context: context,
      builder: builder,
      barrierDismissible: false,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
    );
    route = next;
    try {
      return await navigator.push(next);
    } finally {
      if (route == next) route = null;
    }
  }

  void close() {
    final dialog = route;
    route = null;
    if (dialog == null || !dialog.isActive) return;
    final navigator = dialog.navigator!;
    navigator.popUntil((r) => r == dialog || r.isFirst);
    if (dialog.isActive) navigator.removeRoute(dialog);
  }
}

Future<Json?> editTeam(
  BuildContext context,
  TeamApi api,
  String title,
  List<Field> fields,
  Future<Json> Function(Json fields) submit, {
  String? note,
  String action = '保存',
  bool danger = false,
  bool refresh = true,
  DialogScope? scope,
}) async {
  Widget builder(BuildContext context) =>
      _Editor(title, fields, submit, note, action, danger);
  final result = scope == null
      ? await showDialog<Json>(
          context: context,
          barrierDismissible: false,
          builder: builder,
        )
      : await scope.show(context, builder);
  if (result != null && refresh) api.refresh();
  return result;
}

Future<Json?> confirmTeam(
  BuildContext context,
  TeamApi api,
  String title,
  String note,
  Future<Json> Function() submit, {
  String action = '确认',
  bool danger = true,
  DialogScope? scope,
}) => editTeam(
  context,
  api,
  title,
  const [],
  (_) => submit(),
  note: note,
  action: action,
  danger: danger,
  scope: scope,
);

class _Editor extends StatefulWidget {
  const _Editor(
    this.title,
    this.fields,
    this.submit,
    this.note,
    this.action,
    this.danger,
  );
  final String title, action;
  final List<Field> fields;
  final Future<Json> Function(Json) submit;
  final String? note;
  final bool danger;
  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  final filters = <String, String>{};
  late final Json values = {
    for (final f in widget.fields)
      f.key: f.multiple
          ? List<String>.from(f.initial is List ? f.initial : const [])
          : f.initial,
  };
  String? error;
  bool busy = false;

  Future<void> save() async {
    if (busy) return;
    final selected = <String, dynamic>{};
    for (final f in widget.fields) {
      if (f.when?.call(values) == false) continue;
      final current = values[f.key];
      final allowed = f.optionsFor(values);
      final raw = f.multiple && allowed != null
          ? List<String>.from(current).where(allowed.containsKey).toList()
          : allowed != null && !allowed.containsKey(current)
          ? ''
          : current;
      final value = raw is String && f.lines == 1 ? raw.trim() : raw;
      if (f.required &&
          (value == null ||
              value is String && value.trim().isEmpty ||
              value is List && value.isEmpty)) {
        setState(() => error = '请填写${f.label}');
        return;
      }
      selected[f.key] = value;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result = await widget.submit(selected);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, result);
      }
    } catch (e) {
      if (mounted)
        setState(() {
          busy = false;
          error = explain(e);
        });
    }
  }

  Widget input(Field field) {
    final key = field.key;
    final value = values[key];
    void update(dynamic next) => setState(() => values[key] = next);
    final choices = field.optionsFor(values);
    if (value is bool) {
      return SwitchListTile(
        title: Text(field.label),
        subtitle: field.hint == null ? null : Text(field.hint!),
        value: value,
        onChanged: busy ? null : update,
      );
    }
    if (choices != null && field.multiple) {
      final selected = (value as List<String>)
          .where(choices.containsKey)
          .toList();
      void toggle(String id, bool add) => update(
        add ? [...selected, id] : selected.where((v) => v != id).toList(),
      );
      final search = field.searchText;
      if (search != null) {
        final filter = choices.length > 5 ? filters[key] ?? '' : '';
        final matches = choices.entries
            .where(
              (choice) =>
                  filter.isEmpty ||
                  choice.value.toLowerCase().contains(filter) ||
                  (search[choice.key]?.toLowerCase().contains(filter) ?? false),
            )
            .toList();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${field.label} · 已选 ${selected.length} 条',
              style: Theme.of(context).textTheme.labelLarge,
            ),
            if (field.hint != null) Text(field.hint!),
            if (choices.length > 5)
              TextField(
                enabled: !busy,
                decoration: InputDecoration(
                  labelText: field.searchLabel,
                  prefixIcon: const Icon(Icons.search),
                ),
                onChanged: (value) =>
                    setState(() => filters[key] = value.trim().toLowerCase()),
              ),
            if (matches.isEmpty)
              const Text('没有匹配项。')
            else
              SizedBox(
                height: (matches.length * 76.0).clamp(76.0, 228.0),
                child: ListView.builder(
                  key: ValueKey(filter),
                  primary: false,
                  itemCount: matches.length,
                  itemBuilder: (context, index) {
                    final entry = matches[index];
                    return CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text(
                        entry.value,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                      value: selected.contains(entry.key),
                      onChanged: busy
                          ? null
                          : (v) => toggle(entry.key, v == true),
                    );
                  },
                ),
              ),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(field.label, style: Theme.of(context).textTheme.labelLarge),
          if (field.hint != null) Text(field.hint!),
          Wrap(
            spacing: 8,
            children: [
              for (final choice in choices.entries)
                FilterChip(
                  label: Text(
                    choice.value,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  selected: selected.contains(choice.key),
                  onSelected: busy ? null : (add) => toggle(choice.key, add),
                ),
            ],
          ),
        ],
      );
    }
    if (choices != null) {
      final selected = choices.containsKey(value) ? value as String : null;
      return DropdownButtonFormField<String>(
        key: field.choicesFor == null ? null : ValueKey(selected),
        decoration: InputDecoration(
          labelText: field.label,
          helperText: field.hint,
          helperMaxLines: 4,
        ),
        initialValue: selected,
        isExpanded: true,
        items: [
          for (final e in choices.entries)
            DropdownMenuItem(
              value: e.key,
              child: Text(e.value, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: busy ? null : update,
      );
    }
    return TextFormField(
      enabled: !busy,
      initialValue: value?.toString() ?? '',
      decoration: InputDecoration(
        labelText: field.label,
        helperText: field.hint,
        helperMaxLines: 5,
      ),
      obscureText: field.secret,
      autocorrect: false,
      enableSuggestions: false,
      minLines: field.lines,
      maxLines: field.lines == 1 ? 1 : field.lines + 5,
      onChanged: (value) {
        values[key] = value;
        if (widget.fields.any((f) => f.when != null)) setState(() {});
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        title: Text(widget.title),
        content: SizedBox(
          width: 480,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.note != null) ReadableText(widget.note!),
              for (final f in widget.fields)
                if (f.when?.call(values) != false)
                  Padding(
                    key: ValueKey(f.key),
                    padding: const EdgeInsets.only(top: 16),
                    child: input(f),
                  ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(error!, style: TextStyle(color: colors.error)),
                  ),
                ),
              if (busy) const LinearProgressIndicator(),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            style: widget.danger
                ? FilledButton.styleFrom(backgroundColor: colors.error)
                : null,
            onPressed: busy ? null : save,
            child: Text(widget.action),
          ),
        ],
      ),
    );
  }
}

Future<void> showSecret(BuildContext context, String title, String value) =>
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('仅显示这一次。请通过可信渠道交给指定接收人。'),
            const SizedBox(height: 16),
            SelectableText(value),
          ],
        ),
        actions: [
          TextButton.icon(
            icon: const Icon(Icons.copy_outlined),
            label: const Text('复制'),
            onPressed: () async {
              try {
                await Clipboard.setData(ClipboardData(text: value));
                if (context.mounted) notice(context, '已复制，请及时清空剪贴板。');
              } catch (_) {
                if (context.mounted) notice(context, '无法自动复制，请手动选取。');
              }
            },
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('完成'),
          ),
        ],
      ),
    );
