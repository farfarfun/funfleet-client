import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'common.dart';

List<String> _strings(Json data, String key) =>
    List<String>.from(data[key] as List);

String _origin(String input, bool loopback) {
  final url = Uri.tryParse(input);
  if (url == null ||
      !url.hasAuthority ||
      url.host.isEmpty ||
      url.userInfo.isNotEmpty ||
      url.hasQuery ||
      url.hasFragment ||
      url.path.isNotEmpty ||
      url.port < 1 ||
      url.port > 65535 ||
      (url.scheme != 'https' &&
          !(loopback && url.scheme == 'http' && url.host == '127.0.0.1')) ||
      input != url.origin) {
    throw const FormatException(
      '请输入精确的 HTTPS 来源，例如 https://models.example.com。不能带路径、末尾斜杠、账号、查询或片段。',
    );
  }
  return input;
}

Json modelPolicyInput(Json policy, Json values, {bool loopback = false}) {
  if (policy['can_manage'] != true) throw const TeamError(403);
  final models = _strings(values, 'models');
  final allowed = _strings(policy, 'available_models').toSet();
  if (!models.every(allowed.remove)) {
    throw const FormatException('所选模型不在当前 Hub 允许的清单中，或重复选择。');
  }
  final discussion = models.isNotEmpty && values['discussion'] == true;
  final gateway = policy['gateway'];
  if (discussion && gateway is! String) {
    throw const FormatException('Hub 尚未配置讨论网关。');
  }
  final runners = models.isEmpty
      ? <String>[]
      : const LineSplitter()
          .convert(values['runner_origins'] ?? '')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .map((s) => _origin(s, loopback))
          .toList();
  if (runners.length > 16 || runners.toSet().length != runners.length) {
    throw const FormatException('Runner 模型来源最多 16 个，不能重复。');
  }
  final result = <String, dynamic>{
    'version': policy['version'],
    'models': models,
    'discussion_origin': discussion ? _origin(gateway, loopback) : null,
    'allow_guests': discussion && values['allow_guests'] == true,
    'runner_origins': runners,
  };
  if (policy['version'] != 0 &&
      result.keys.every((k) => jsonEncode(result[k]) == jsonEncode(policy[k]))) {
    throw const FormatException('尚未修改模型策略。');
  }
  return result;
}

String modelPolicyDescription(Json policy, {bool preview = false}) {
  final inherited = !preview && policy['version'] == 0;
  final models = _strings(policy, 'models');
  final runners = _strings(policy, 'runner_origins');
  final origin = policy['discussion_origin'];
  return [
    if (inherited) '沿用默认策略',
    '模型 · ${models.isEmpty ? '全部禁用' : models.join('、')}',
    if (inherited) ...[
      '群讨论 · 由群内授权和 Hub 当前配置决定',
      '访客与项目只读成员发起讨论 · 仍受群内和角色权限限制',
      'Runner · 无额外来源限制，仍须逐次审批',
    ] else ...[
      '群讨论 · ${origin ?? '关闭'}',
      if (origin != null && !preview && origin != policy['gateway'])
        '已批准的地址与当前 Hub 网关不同，无法继续讨论。',
      '访客与项目只读成员发起讨论 · ${policy['allow_guests'] == true ? '允许' : '不允许'}',
      'Runner · ${runners.isEmpty ? '关闭项目模型执行' : runners.join('、')}',
    ],
  ].join('\n');
}

class ProjectModelPolicy extends StatefulWidget {
  const ProjectModelPolicy(this.api, this.project, {super.key});
  final TeamApi api;
  final Json project;
  @override
  State<ProjectModelPolicy> createState() => _ProjectModelPolicyState();
}

class _ProjectModelPolicyState extends State<ProjectModelPolicy> {
  TeamApi get api => widget.api;
  String get path => '/projects/${segment(idOf(widget.project))}/model-policy';
  final dialog = DialogScope();
  String? reviewing;
  bool busy = false;

  String signature(Json data) => jsonEncode([
    for (final key in [
      'version', 'can_manage', 'models', 'available_models',
      'gateway', 'discussion_origin', 'allow_guests', 'runner_origins',
    ])
      data[key],
  ]);

  void invalidate() {
    if (reviewing == null) return;
    reviewing = null;
    dialog.close();
    if (mounted && !api.closed) {
      notice(context, '策略、网关或管理权限已变化，请重新核对。');
    }
  }

  Future<Json> load() async {
    final data = await api.get(path);
    if (mounted && reviewing != null && reviewing != signature(data)) {
      invalidate();
    }
    return data;
  }

  Future<Json> save(Json input) async {
    final latest = await load();
    if (!mounted || api.closed || reviewing != signature(latest)) {
      api.refresh();
      throw const TeamError(409);
    }
    try {
      return await api.post(path, input);
    } on TeamError catch (e) {
      if (e.status == 409) {
        invalidate();
        api.refresh();
      }
      rethrow;
    }
  }

  Future<void> edit(Json policy) async {
    if (busy || policy['can_manage'] != true) return;
    setState(() => busy = true);
    reviewing = signature(policy);
    try {
      final available = _strings(policy, 'available_models');
      final gateway = policy['gateway'];
      final inherited = policy['version'] == 0;
      final input = await editTeam(
        context,
        api,
        '编辑模型策略',
        [
          Field(
            'models',
            '允许使用的模型',
            choices: {for (final id in available) id: id},
            multiple: true,
            initial: _strings(policy, 'models').where(available.contains).toList(),
            hint: '只列出当前 Hub 允许的模型。清空选择将关闭群讨论和项目模型执行。',
          ),
          if (gateway != null) ...[
            Field(
              'discussion',
              '允许群讨论使用当前 Hub 网关',
              initial: !inherited && policy['discussion_origin'] == gateway,
              hint: gateway,
              when: (v) => (v['models'] as List).isNotEmpty,
            ),
            Field(
              'allow_guests',
              '允许访客与项目只读成员发起讨论',
              hint: '仅限已在项目群中的用户，仍须满足群内和角色权限要求。',
              initial: !inherited &&
                  policy['discussion_origin'] == gateway &&
                  policy['allow_guests'] == true,
              when: (v) =>
                  (v['models'] as List).isNotEmpty && v['discussion'] == true,
            ),
          ],
          Field(
            'runner_origins',
            'Runner 模型来源',
            lines: 3,
            initial: _strings(policy, 'runner_origins').join('\n'),
            hint: '每行一个 HTTPS 来源，只写协议、域名及非默认端口，最多 16 个。留空将关闭项目模型执行。',
            when: (v) => (v['models'] as List).isNotEmpty,
          ),
        ],
        (v) async => modelPolicyInput(
          policy,
          v,
          loopback: api.origin.host == '127.0.0.1',
        ),
        note: inherited
            ? '首次保存将改为项目专属策略。请明确选择允许的网关和来源。'
            : '本次修改仅影响「${labelOf(widget.project)}」。',
        action: '预览更改',
        refresh: false,
        scope: dialog,
      );
      if (!mounted || api.closed || input == null || reviewing == null) return;
      await confirmTeam(
        context,
        api,
        '确认修改模型策略？',
        [
          '项目 · ${labelOf(widget.project)}',
          '当前配置\n${modelPolicyDescription(policy)}',
          '生效配置\n${modelPolicyDescription(input, preview: true)}',
          '修改后会中断相关讨论，撤销待审批的授权。旧群历史不再自动进入模型。Runner 调用仍需逐次审批。',
          '只有项目所有者可以保存，需要最近五分钟内完成认证。',
        ].join('\n\n'),
        () => save(input),
        action: '确认保存策略',
        scope: dialog,
      );
    } finally {
      reviewing = null;
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => TeamQuery(
    api,
    load,
    (policy) {
      final owner = policy['can_manage'] == true;
      final models = _strings(policy, 'available_models');
      return TeamList([
        Section(
          labelOf(widget.project),
          [
            ListTile(
              title: Text(
                policy['version'] == 0 ? '默认策略' : '项目策略 v${policy['version']}',
              ),
              subtitle: ReadableText(modelPolicyDescription(policy)),
            ),
          ],
          actions: [
            if (owner)
              FilledButton(
                onPressed: busy ? null : () => edit(policy),
                child: const Text('编辑模型策略'),
              ),
          ],
          note: owner
              ? '项目策略限制可用模型和数据发送地址，仍须满足群聊、角色和执行资源的权限要求。'
              : '只有项目所有者可修改模型策略。',
        ),
        Section('当前 Hub 配置', [
          ListTile(
            title: const Text('讨论网关'),
            subtitle: ReadableText(policy['gateway'] ?? '未配置'),
          ),
          ListTile(
            title: const Text('可选模型'),
            subtitle: ReadableText(models.isEmpty ? '暂无' : models.join('、')),
          ),
        ]),
      ]);
    },
    onDenied: () {
      dialog.close();
      Navigator.of(context).popUntil((r) => r.isFirst);
      api.refresh();
    },
  );
}
