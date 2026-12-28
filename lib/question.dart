import 'dart:convert';

import 'package:material_ui/material_ui.dart';

class QuestionDialog extends StatefulWidget {
  const QuestionDialog(this.request, {super.key});
  final Map request;

  @override
  State<QuestionDialog> createState() => _QuestionDialogState();
}

class _QuestionDialogState extends State<QuestionDialog> {
  late String question;
  bool multiple = false, optional = false, freeText = true;
  String? formStep;
  final options = <String, String>{};
  final selected = <String>{};
  String text = '';
  String? header, placeholder;
  final input = TextEditingController();
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    question = widget.request['details'];
    try {
      final data = jsonDecode(question);
      if (data is! Map || data['question'] is! String) return;
      question = data['question'];
      if (data['header'] is String) header = data['header'];
      if (data['placeholder'] is String) placeholder = data['placeholder'];
      final prefill = data['prefill'];
      if (prefill is String &&
          prefill.length <= 1000 &&
          data['isSecret'] != true) {
        input.text = prefill;
        text = prefill.trim();
      }
      optional = data['isBlocking'] == false;
      if (['opencode', 'antigravity'].contains(widget.request['agent'])) {
        freeText = data['allowFreeText'] != false;
        final count = data['formCount'], index = data['formIndex'];
        if (count is int &&
            count > 1 &&
            index is int &&
            index > 0 &&
            index <= count) {
          formStep = '第 $index / $count 题，取消会放弃整份回答';
        }
      }
      multiple =
          widget.request['agent'] == 'claude' && data['multiSelect'] == true;
      if (data['options'] is List) {
        for (final option in data['options']) {
          if (option is! Map || option['label'] is! String) continue;
          final label = option['label'] as String;
          if (label.trim().isEmpty || utf8.encode(label).length > 4096)
            continue;
          options[label] = option['description'] is String
              ? option['description']
              : '';
        }
      }
    } on FormatException {
      // Plain-text prompts need no decoding.
    }
  }

  @override
  Widget build(BuildContext context) {
    final request = widget.request;
    final answer = [
      for (final label in options.keys)
        if (selected.contains(label)) label,
      if (text.isNotEmpty) text,
    ].join(', ');
    final tooLong = utf8.encode(answer).length > 4096;
    return AlertDialog(
      title: Text("${request['machine']} · ${request['agent']} 提问"),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text("会话 ${request['thread']}"),
            if (request['afterTurn'] == 1)
              const Text('当前轮已结束。回答会在原会话排队发起新一轮，可能产生费用。')
            else if (optional)
              const Text('可选回答，当前任务仍在进行'),
            if (formStep != null) Text(formStep!),
            if (header != null && header!.trim().isNotEmpty)
              Text(header!, style: Theme.of(context).textTheme.titleSmall),
            SelectableText(question),
            for (final item in options.entries)
              if (multiple)
                CheckboxListTile(
                  title: Text(item.key),
                  subtitle: item.value.isEmpty ? null : Text(item.value),
                  value: selected.contains(item.key),
                  onChanged: (value) => setState(() {
                    if (value == true) {
                      selected.add(item.key);
                    } else {
                      selected.remove(item.key);
                    }
                  }),
                )
              else if (request['afterTurn'] == 1)
                ListTile(
                  title: Text(item.key),
                  subtitle: item.value.isEmpty ? null : Text(item.value),
                  selected: text == item.key,
                  onTap: () => setState(() {
                    text = item.key;
                    input.text = text;
                  }),
                )
              else
                ListTile(
                  title: Text(item.key),
                  subtitle: item.value.isEmpty ? null : Text(item.value),
                  onTap: () => Navigator.pop(context, item.key),
                ),
            if (freeText)
              TextField(
                controller: input,
                maxLength: 1000,
                decoration: InputDecoration(
                  hintText: placeholder,
                  labelText: multiple ? '补充回答（请勿输入凭据）' : '回答（请勿输入凭据）',
                  errorText: tooLong ? '回答过长，请减少选项或文字' : null,
                ),
                onChanged: (value) => setState(() => text = value.trim()),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, ''),
          child: Text(formStep == null ? '跳过' : '取消整份回答'),
        ),
        if (freeText)
          FilledButton(
            onPressed: answer.isEmpty || tooLong
                ? null
                : () => Navigator.pop(context, answer),
            child: const Text('提交回答'),
          ),
      ],
    );
  }
}
