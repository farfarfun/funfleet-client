import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

const chatDefaults = <String, String>{
  'send': 'alt+s',
  'permission': 'shift+Tab',
  'planMode': '',
  'model': 'mod+m',
  'dictation': 'mod+shift+d',
  'scratchlist': 'mod+shift+s',
  'sessionSearch': 'mod+k',
  'nextUnreadSession': 'mod+g',
  'effort': '',
  'effortDecrease': '',
  'effortIncrease': '',
};
const _names = {
  'send': '发送消息',
  'permission': '切换审批策略',
  'planMode': '切换计划模式',
  'model': '切换模型',
  'dictation': '听写',
  'scratchlist': '草稿清单',
  'sessionSearch': '搜索会话',
  'nextUnreadSession': '下一个待处理会话',
  'effort': '切换推理强度',
  'effortDecrease': '降低推理强度',
  'effortIncrease': '提高推理强度',
};
const _special = {
  'Tab': LogicalKeyboardKey.tab,
  'ArrowLeft': LogicalKeyboardKey.arrowLeft,
  'ArrowRight': LogicalKeyboardKey.arrowRight,
  'ArrowUp': LogicalKeyboardKey.arrowUp,
  'ArrowDown': LogicalKeyboardKey.arrowDown,
};

bool composerKey(String value) =>
    RegExp(r'^shift\+(Tab|Arrow(Up|Down|Left|Right))$').hasMatch(value);

bool _allowed(String value) {
  if (composerKey(value)) return true;
  if (RegExp(r'^mod\+([acvxyz0-9=\-]|shift\+[yz])$').hasMatch(value))
    return false;
  return RegExp(
    r"^(mod\+(alt\+)?|alt\+)(shift\+)?([a-z0-9,.;'/\[\]\\`=\-]|Arrow(Up|Down|Left|Right))$",
  ).hasMatch(value);
}

Map<String, String> readChatKeys(String? raw) {
  if (raw == null) return chatDefaults;
  try {
    final data = jsonDecode(raw);
    if (data is! Map) return chatDefaults;
    final keys = {...chatDefaults};
    final used = <String>{};
    for (final action in keys.keys.toList()) {
      final value = data.containsKey(action)
          ? data[action] ?? ''
          : keys[action];
      if (value is! String ||
          value.isNotEmpty && (!_allowed(value) || !used.add(value)))
        return chatDefaults;
      keys[action] = value;
    }
    return keys;
  } on FormatException {
    return chatDefaults;
  }
}

Map<ShortcutActivator, VoidCallback> bindChatKey(
  String value,
  VoidCallback action,
) {
  if (value.isEmpty) return {};
  final parts = value.split('+');
  final key =
      _special[parts.last] ?? LogicalKeyboardKey(parts.last.codeUnitAt(0));
  final mod = parts.contains('mod');
  return {
    for (final meta in [false, if (mod) true])
      SingleActivator(
        key,
        control: mod && !meta,
        meta: meta,
        alt: parts.contains('alt'),
        shift: parts.contains('shift'),
        includeRepeats: false,
      ): action,
  };
}

String _display(String value) => value.isEmpty
    ? '未设置'
    : value
          .replaceFirst('mod+', 'Ctrl/Cmd + ')
          .replaceFirst('alt+', 'Alt + ')
          .replaceFirst('shift+', 'Shift + ');

Future<Map<String, String>?> editChatKeys(
  BuildContext context,
  Map<String, String> current,
) {
  var keys = {...current};
  return showDialog<Map<String, String>>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: const Text('键盘快捷键'),
        content: SizedBox(
          width: 390,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final action in keys.keys)
                  ListTile(
                    title: Text(_names[action]!),
                    subtitle: Text(_display(keys[action]!)),
                    trailing: keys[action]!.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清除${_names[action]}',
                            onPressed: () => update(() => keys[action] = ''),
                            icon: const Icon(Icons.clear),
                          ),
                    onTap: () async {
                      String? error;
                      final result = await showDialog<String>(
                        context: context,
                        builder: (context) => StatefulBuilder(
                          builder: (context, redraw) => Focus(
                            autofocus: true,
                            onKeyEvent: (_, event) {
                              if (event is! KeyDownEvent)
                                return KeyEventResult.ignored;
                              final key = event.logicalKey;
                              if (key == LogicalKeyboardKey.escape)
                                return KeyEventResult.ignored;
                              final keyboard = HardwareKeyboard.instance;
                              final name =
                                  _special.entries
                                      .where((e) => e.value == key)
                                      .firstOrNull
                                      ?.key ??
                                  key.keyLabel.toLowerCase();
                              final value = [
                                if (keyboard.isControlPressed ||
                                    keyboard.isMetaPressed)
                                  'mod',
                                if (keyboard.isAltPressed) 'alt',
                                if (keyboard.isShiftPressed) 'shift',
                                name,
                              ].join('+');
                              if (name.length > 1 &&
                                  !_special.containsKey(name))
                                return KeyEventResult.ignored;
                              if (!_allowed(value) ||
                                  keyboard.isControlPressed &&
                                      keyboard.isMetaPressed) {
                                redraw(
                                  () =>
                                      error = '请使用 Ctrl/Cmd 或 Alt 组合，避开常用编辑键。',
                                );
                              } else if (keys.entries.any(
                                (entry) =>
                                    entry.key != action && entry.value == value,
                              )) {
                                redraw(() => error = '该快捷键已分配给其他操作。');
                              } else {
                                Navigator.pop(context, value);
                              }
                              return KeyEventResult.handled;
                            },
                            child: AlertDialog(
                              title: Text('请按下快捷键 · ${_names[action]}'),
                              content: Text(
                                error ?? '可使用 Ctrl/Cmd、Alt、Shift 组合。按 Esc 取消。',
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(context),
                                  child: const Text('取消'),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                      if (context.mounted && result != null)
                        update(() => keys[action] = result);
                    },
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => update(() => keys = {...chatDefaults}),
            child: const Text('恢复默认'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, keys),
            child: const Text('保存'),
          ),
        ],
      ),
    ),
  );
}
