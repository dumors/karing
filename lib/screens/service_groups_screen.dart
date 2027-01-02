// Service-group page: edit groups (domains/region/preference/
// manual exit), and manage the exit pool (home / WARP / Proton).
// Saving applies immediately: manual-exit changes go through the
// selector PUT, structural changes mark settings dirty so the home
// screen reloads the core config once on return.
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:material_ui/material_ui.dart';
import 'package:karing/app/local_services/vpn_service.dart';
import 'package:karing/app/modules/service_group_engine.dart';
import 'package:karing/app/modules/setting_manager.dart';
import 'package:karing/app/utils/exit_pool.dart';
import 'package:karing/app/utils/service_groups.dart';

class ServiceGroupsScreen extends StatefulWidget {
  static RouteSettings routeSettings() =>
      const RouteSettings(name: 'ServiceGroupsScreen');

  const ServiceGroupsScreen({super.key});

  @override
  State<ServiceGroupsScreen> createState() => _ServiceGroupsScreenState();
}

class _ServiceGroupsScreenState extends State<ServiceGroupsScreen> {
  List<GroupStatus> _statuses = [];
  bool _busy = false;
  String _progress = '';

  SettingConfig get _setting => SettingManager.getConfig();

  @override
  void initState() {
    super.initState();
    ServiceGroupEngine.onProgress = (message) {
      if (mounted) setState(() => _progress = message);
      if (message.isEmpty) _loadStatuses();
    };
    _loadStatuses();
  }

  @override
  void dispose() {
    ServiceGroupEngine.onProgress = null;
    super.dispose();
  }

  Future<void> _loadStatuses() async {
    final statuses = await ServiceGroupEngine.statuses();
    if (mounted) setState(() => _statuses = statuses);
  }

  void _markDirty() {
    SettingManager.setDirty(true);
    SettingManager.save();
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _runBusy(Future<String?> Function() action, String ok) async {
    setState(() => _busy = true);
    final error = await action();
    if (!mounted) return;
    setState(() => _busy = false);
    _toast(error ?? ok);
    if (error == null) {
      _markDirty();
      await _loadStatuses();
    }
  }

  Future<void> _oneTapSetup() async {
    await _runBusy(() async {
      final pool = _setting.exitPool;
      final notes = <String>[];
      if (!pool.homeEnabled || pool.homeSlots.isEmpty) {
        final e = await ServiceGroupEngine.refreshHomeExits(
          keepAlive: false,
        );
        if (e != null) notes.add('家宽：$e');
      }
      if (!pool.masqueFreeRegistered) {
        final e = await ServiceGroupEngine.registerFreeMasque();
        if (e != null) notes.add('MASQUE：$e');
      }
      if (pool.warpFree == null) {
        final e = await ServiceGroupEngine.registerFreeWarp();
        if (e != null) notes.add('WARP：$e');
      }
      await ServiceGroupEngine.refreshAll(manual: true);
      _markDirty();
      return notes.isEmpty ? null : '部分未完成：${notes.join('；')}';
    }, '一键设置完成，已按最新测速选择出口');
  }

  @override
  Widget build(BuildContext context) {
    final pool = _setting.exitPool;
    return Scaffold(
      appBar: AppBar(
        title: const Text('服务分流'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '立即测速并选最快',
            onPressed: _busy
                ? null
                : () => _runBusy(() async {
                    await ServiceGroupEngine.refreshAll(manual: true);
                    return null;
                  }, '已按最新测速选择出口'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            '每个服务单独选出口：Copilot/Gemini 用 Proton 与家宽竞速，'
            'YouTube/PornHub/Eporner 全出口竞速、以持续带宽为准、不频繁换节点。'
            '域名、地区、偏好建好后也能改，保存即生效。'
            '连接后会自动测带宽选最快，不用手动测；右上角按钮只是可选的立即重测。',
          ),
          const SizedBox(height: 12),
          // One tap does the whole setup a new user needs: home
          // exits on, free MASQUE + free WARP registered (skipped
          // when already done), then measure and pick fastest.
          // Team login / Proton import stay manual below (they
          // need the user's own account).
          FilledButton.icon(
            icon: const Icon(Icons.auto_fix_high),
            label: const Text('一键自动设置（开家宽＋注册 MASQUE/WARP＋选最快）'),
            onPressed: _busy ? null : _oneTapSetup,
          ),
          if (_progress.isNotEmpty) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(_progress)),
              ],
            ),
          ],
          const SizedBox(height: 16),
          for (final group in _setting.serviceGroups) _groupCard(group),
          OutlinedButton.icon(
            icon: const Icon(Icons.add),
            label: const Text('新建自定义组'),
            onPressed: _addGroup,
          ),
          const SizedBox(height: 24),
          Text('出口', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          _exitCard(
            title: 'Proton（解决 Copilot / Gemini）',
            subtitle: pool.protonExits.isEmpty
                ? '未导入。去 Proton 官网登录后导出 .ovpn 或 WireGuard .conf，'
                      '再在这里粘贴或选文件导入；凭据只存本机。'
                : pool.protonExits
                      .map((p) => '${p.label}${p.enabled ? '' : '（已停用）'}')
                      .join('、'),
            actions: [
              FilledButton(
                onPressed: _busy ? null : _importProton,
                child: const Text('导入 Proton 配置'),
              ),
              for (final proton in pool.protonExits)
                TextButton(
                  onPressed: () {
                    setState(() => proton.enabled = !proton.enabled);
                    _markDirty();
                  },
                  child: Text(
                    '${proton.enabled ? '停用' : '启用'} ${proton.label}',
                  ),
                ),
            ],
          ),
          _exitCard(
            title: '家宽出口（VPNGate 志愿者）',
            subtitle: !pool.homeEnabled
                ? '未开启。开启后拉取志愿者列表，6-8 个槽位，死槽自动换。'
                : pool.homeSlots.isEmpty
                ? '已开启但暂无槽位，点刷新拉取。'
                : pool.homeSlots
                      .map(
                        (s) =>
                            '${s.label}${s.latencyMs != null ? ' ${s.latencyMs}ms' : ''}'
                            '${s.failures >= 3 ? '（失效待换）' : ''}',
                      )
                      .join('、'),
            actions: [
              FilledButton(
                onPressed: _busy
                    ? null
                    : () => _runBusy(
                        () => ServiceGroupEngine.refreshHomeExits(
                          keepAlive: false,
                        ),
                        '家宽槽位已刷新，返回首页自动生效',
                      ),
                child: const Text('开启/刷新家宽'),
              ),
              if (pool.homeEnabled)
                TextButton(
                  onPressed: () {
                    setState(() => pool.homeEnabled = false);
                    _markDirty();
                  },
                  child: const Text('关闭家宽'),
                ),
            ],
          ),
          _exitCard(
            title: 'MASQUE 出口（usque，播视频专用）',
            subtitle:
                '免费：${pool.masqueFreeRegistered ? '已注册' : '未注册'}'
                ' · 团队：${pool.masqueTeamRegistered ? '已注册' : '未注册'}'
                ' · 当前：${pool.masqueEnabled ? pool.masqueLabel : '已停用'}。'
                '所有服务组（含自定义组，如 Telegram）出口列表里都能手动选 MASQUE，'
                '选谁走 MASQUE 就走 MASQUE，手动选择不会被自动竞速改掉；'
                'YouTube 等流媒体组还会自动竞速，测得快才用、慢了退订阅节点，不拖快路；'
                '没手动选的组该走家宽走家宽、该走节点走节点，互不干扰。',
            actions: [
              FilledButton(
                onPressed: _busy
                    ? null
                    : () => _runBusy(
                        ServiceGroupEngine.registerFreeMasque,
                        '免费 MASQUE 已注册，返回首页自动生效',
                      ),
                child: const Text('注册免费 MASQUE'),
              ),
              FilledButton(
                onPressed: _busy ? null : _teamMasqueLogin,
                child: const Text('团队 MASQUE 登录'),
              ),
              if (pool.masqueFreeRegistered && pool.masqueTeamRegistered)
                TextButton(
                  onPressed: () {
                    setState(() => pool.masqueUseTeam = !pool.masqueUseTeam);
                    _markDirty();
                  },
                  child: Text(pool.masqueUseTeam ? '改用免费' : '改用团队'),
                ),
              if (pool.masqueFreeRegistered || pool.masqueTeamRegistered)
                TextButton(
                  onPressed: () {
                    setState(() => pool.masqueEnabled = !pool.masqueEnabled);
                    _markDirty();
                  },
                  child: Text(pool.masqueEnabled ? '停用 MASQUE' : '启用 MASQUE'),
                ),
            ],
          ),
          _exitCard(
            title: 'WARP（WireGuard）',
            subtitle:
                '免费：${pool.warpFree == null ? '未注册' : (pool.warpFreeEnabled ? '已注册并启用' : '已注册（停用）')}'
                ' · 团队：${pool.warpTeam == null ? '未登录' : '${pool.warpTeamName} ${pool.warpTeamEnabled ? '已启用' : '（停用）'}'}'
                '。36 个端点竞速；WG 在当前网络全失败时会自动退到其他出口，不霸位。',
            actions: [
              FilledButton(
                onPressed: _busy
                    ? null
                    : () => _runBusy(
                        ServiceGroupEngine.registerFreeWarp,
                        '免费 WARP 已注册，返回首页自动生效',
                      ),
                child: const Text('注册免费 WARP'),
              ),
              FilledButton(
                onPressed: _busy ? null : _teamLogin,
                child: const Text('团队 WARP 登录'),
              ),
              if (pool.warpFree != null)
                TextButton(
                  onPressed: () {
                    setState(
                      () => pool.warpFreeEnabled = !pool.warpFreeEnabled,
                    );
                    _markDirty();
                  },
                  child: Text(pool.warpFreeEnabled ? '停用免费' : '启用免费'),
                ),
              if (pool.warpTeam != null)
                TextButton(
                  onPressed: () {
                    setState(
                      () => pool.warpTeamEnabled = !pool.warpTeamEnabled,
                    );
                    _markDirty();
                  },
                  child: Text(pool.warpTeamEnabled ? '停用团队' : '启用团队'),
                ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            '电视说明：团队登录需要浏览器填验证码，电视上没有浏览器时，'
            '请先在手机/电脑版 EasyLink 登录团队；电视端可用下方粘贴入口'
            '粘贴登录链接（兜底），或只用免费 WARP + 家宽 + Proton。',
          ),
          TextButton(
            onPressed: _busy ? null : _teamPasteFallback,
            child: const Text('粘贴团队登录链接（兜底）'),
          ),
        ],
      ),
    );
  }

  Widget _exitCard({
    required String title,
    required String subtitle,
    required List<Widget> actions,
  }) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(subtitle),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: actions),
          ],
        ),
      ),
    );
  }

  Widget _groupCard(ServiceGroup group) {
    final status = _statuses.where((s) => s.group.id == group.id).firstOrNull;
    return Card(
      child: ListTile(
        leading: Icon(
          Icons.circle,
          color: !group.enabled
              ? Colors.grey
              : status == null
              ? Colors.grey
              : status.ok
              ? (status.warn ? Colors.amber : Colors.green)
              : Colors.red,
          size: 14,
        ),
        title: Text(
          '${group.name}${group.streaming ? '（流媒体·最快）' : ''}'
          '${group.region.isNotEmpty ? ' · ${group.region}' : ''}',
        ),
        subtitle: Text(
          !group.enabled
              ? '已关闭'
              : status == null
              ? group.domains.join(', ')
              : '当前出口：${status.currentLabel}'
                    '${status.latencyMs != null ? ' · ${status.latencyMs}ms' : ''}'
                    '${status.bandwidthMbps != null ? ' · 约${status.bandwidthMbps!.toStringAsFixed(0)}Mbps' : ''}'
                    '${status.note.isNotEmpty ? '\n${status.note}' : ''}',
        ),
        trailing: Switch(
          value: group.enabled,
          activeThumbColor: Colors.green,
          inactiveThumbColor: Colors.red,
          onChanged: (value) {
            setState(() => group.enabled = value);
            _markDirty();
            _loadStatuses();
          },
        ),
        onTap: () => _editGroup(group),
      ),
    );
  }

  Future<void> _addGroup() async {
    final name = await _textDialog('新建组', '组名', '');
    if (name == null || name.trim().isEmpty) return;
    setState(() {
      _setting.serviceGroups.add(
        ServiceGroup(
          id: 'custom-${DateTime.now().millisecondsSinceEpoch}',
          name: name.trim(),
        ),
      );
    });
    _markDirty();
    await _loadStatuses();
  }

  Future<String?> _textDialog(
    String title,
    String label,
    String initial, {
    bool multiline = false,
    bool obscure = false,
  }) async {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          obscureText: obscure,
          maxLines: multiline ? 8 : 1,
          decoration: InputDecoration(labelText: label),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  Future<void> _editGroup(ServiceGroup group) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => _ServiceGroupEditScreen(group: group),
      ),
    );
    if (mounted) {
      setState(() {});
      await _loadStatuses();
    }
  }

  Future<void> _importProton() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('导入 Proton 配置'),
        children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              '1. 去 Proton 官网登录，下载 OpenVPN（.ovpn）或 WireGuard（.conf）配置，'
              '选好国家/服务器。\n'
              '2. 回到这里粘贴内容或选文件。\n'
              '3. 导入后自动加入 Copilot/Gemini 竞速，凭据只存本机、诊断导出会脱敏。',
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'paste'),
            child: const Text('粘贴配置内容'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'file'),
            child: const Text('选择 .ovpn / .conf 文件'),
          ),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    String content = '';
    var fileName = '';
    if (choice == 'paste') {
      content =
          await _textDialog(
            '粘贴 Proton 配置',
            '.ovpn 或 .conf 全文',
            '',
            multiline: true,
          ) ??
          '';
    } else {
      final result = await FilePicker.pickFiles(
        type: Platform.isAndroid ? FileType.any : FileType.custom,
        allowedExtensions: Platform.isAndroid ? null : ['ovpn', 'conf'],
      );
      if (result.isEmpty) return;
      fileName = result.first.name;
      final path = result.first.path;
      if (path != null) {
        content = await File(path).readAsString();
      } else {
        content = utf8.decode(await result.first.xFile.readAsBytes());
      }
    }
    if (content.trim().isEmpty || !mounted) return;
    var username = '';
    var password = '';
    if (content.contains('auth-user-pass') &&
        !content.contains('<auth-user-pass>')) {
      username =
          await _textDialog('Proton OpenVPN 用户名', '用户名（官网配置页可见）', '') ?? '';
      if (!mounted) return;
      password =
          await _textDialog(
            'Proton OpenVPN 密码',
            '密码（只存本机）',
            '',
            obscure: true,
          ) ??
          '';
      if (!mounted) return;
    }
    final region =
        await _textDialog(
          '出口国家（可空，从文件名猜）',
          '如 NL / US / JP',
          guessProtonRegion(fileName),
        ) ??
        '';
    if (!mounted) return;
    try {
      final pool = _setting.exitPool;
      final exit = importProtonConfig(
        content,
        tag: 'proton-${DateTime.now().millisecondsSinceEpoch}',
        fileName: fileName,
        region: region.trim(),
        username: username.trim(),
        password: password,
      );
      setState(() => pool.protonExits.add(exit));
      _markDirty();
      _toast('Proton 已导入（${exit.label}），返回首页自动生效');
      await _loadStatuses();
    } catch (e) {
      _toast(e.toString());
    }
  }

  Future<void> _teamLogin() async {
    final team =
        await _textDialog(
          '团队 WARP 登录',
          '团队名（xxx.cloudflareaccess.com 的 xxx）',
          _setting.exitPool.warpTeamName,
        ) ??
        '';
    if (team.trim().isEmpty || !mounted) return;
    final token = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (context) => _WarpTeamLoginScreen(team: team.trim()),
      ),
    );
    if (token == null || !mounted) return;
    await _runBusy(
      () => ServiceGroupEngine.registerTeamWarp(token, team.trim()),
      '团队 WARP 已登录，返回首页自动生效',
    );
  }

  /// Team MASQUE login: same in-app WebView flow as team WARP
  /// (auto-returns the ~60s enrollment token, no copy-paste);
  /// the token registers the usque team config.
  Future<void> _teamMasqueLogin() async {
    final team =
        await _textDialog(
          '团队 MASQUE 登录',
          '团队名（xxx.cloudflareaccess.com 的 xxx）',
          _setting.exitPool.warpTeamName,
        ) ??
        '';
    if (team.trim().isEmpty || !mounted) return;
    final token = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (context) => _WarpTeamLoginScreen(team: team.trim()),
      ),
    );
    if (token == null || !mounted) return;
    await _runBusy(
      () => ServiceGroupEngine.registerTeamMasque(token),
      '团队 MASQUE 已注册，返回首页自动生效',
    );
  }

  Future<void> _teamPasteFallback() async {
    final input =
        await _textDialog(
          '粘贴团队登录链接',
          'com.cloudflare.warp://...',
          '',
          multiline: true,
        ) ??
        '';
    final enrollment = parseWarpTeamEnrollment(input);
    if (enrollment == null) {
      _toast('链接里没找到登录令牌');
      return;
    }
    await _runBusy(
      () => ServiceGroupEngine.registerTeamWarp(
        enrollment.token,
        enrollment.team ?? '',
      ),
      '团队 WARP 已登录，返回首页自动生效',
    );
  }
}

/// Team sign-in inside the app: intercept the com.cloudflare.warp://
/// redirect (and read the success button) so the ~60s enrollment
/// token returns automatically — no copy-paste.
class _WarpTeamLoginScreen extends StatefulWidget {
  final String team;
  const _WarpTeamLoginScreen({required this.team});

  @override
  State<_WarpTeamLoginScreen> createState() => _WarpTeamLoginScreenState();
}

class _WarpTeamLoginScreenState extends State<_WarpTeamLoginScreen> {
  bool _done = false;

  void _finish(String? input) {
    if (_done || input == null) return;
    final enrollment = parseWarpTeamEnrollment(input);
    if (enrollment == null) return;
    _done = true;
    Navigator.of(context).pop(enrollment.token);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('团队登录 ${widget.team}')),
      body: InAppWebView(
        initialUrlRequest: URLRequest(
          url: WebUri('https://${widget.team}.cloudflareaccess.com/warp'),
        ),
        shouldOverrideUrlLoading: (controller, action) async {
          final url = action.request.url?.toString() ?? '';
          if (url.startsWith('com.cloudflare.warp://')) {
            _finish(url);
            return NavigationActionPolicy.CANCEL;
          }
          return NavigationActionPolicy.ALLOW;
        },
        onLoadStop: (controller, url) async {
          final onclick = await controller.evaluateJavascript(
            source:
                "document.getElementById('redirect-button')"
                "?.getAttribute('onclick') ?? ''",
          );
          _finish(onclick?.toString());
        },
      ),
    );
  }
}

class _ServiceGroupEditScreen extends StatefulWidget {
  final ServiceGroup group;
  const _ServiceGroupEditScreen({required this.group});

  @override
  State<_ServiceGroupEditScreen> createState() =>
      _ServiceGroupEditScreenState();
}

class _ServiceGroupEditScreenState extends State<_ServiceGroupEditScreen> {
  late final TextEditingController _name;
  late final TextEditingController _domains;
  late final TextEditingController _keywords;
  late final TextEditingController _ipCidrs;
  late final TextEditingController _region;

  ServiceGroup get group => widget.group;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: group.name);
    _domains = TextEditingController(text: group.domains.join('\n'));
    _keywords = TextEditingController(text: group.keywords.join('\n'));
    _ipCidrs = TextEditingController(text: group.ipCidrs.join('\n'));
    _region = TextEditingController(text: group.region);
  }

  List<String> _lines(TextEditingController controller) => controller.text
      .split(RegExp(r'[\n,，\s]+'))
      .map((e) => e.trim().toLowerCase())
      .where((e) => e.isNotEmpty)
      .toList();

  Future<void> _save() async {
    group.name = _name.text.trim().isEmpty ? group.name : _name.text.trim();
    group.domains = _lines(_domains);
    group.keywords = _lines(_keywords);
    group.ipCidrs = _lines(_ipCidrs);
    group.region = _region.text.trim().toUpperCase();
    SettingManager.setDirty(true);
    await SettingManager.save();
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final planGroup = VPNService.lastServicePlan?.byId(group.id);
    return Scaffold(
      appBar: AppBar(
        title: Text('编辑 ${group.name}'),
        actions: [
          IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: '删除组',
            onPressed: () async {
              SettingManager.getConfig().serviceGroups.remove(group);
              SettingManager.setDirty(true);
              await SettingManager.save();
              if (context.mounted) Navigator.pop(context);
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _name,
            decoration: const InputDecoration(labelText: '组名'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _domains,
            maxLines: 6,
            decoration: const InputDecoration(
              labelText: '域名（每行一个，含子域名）',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _keywords,
            maxLines: 2,
            decoration: const InputDecoration(
              labelText: '域名关键词（可选，每行一个）',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _ipCidrs,
            maxLines: 3,
            decoration: const InputDecoration(
              labelText: 'IP 段（可选，每行一个，如 149.154.160.0/20）',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _region,
            decoration: const InputDecoration(
              labelText: '目标地区（JP/US/SG…，空=不限）',
            ),
          ),
          const SizedBox(height: 16),
          Text('出口偏好（靠前优先）', style: Theme.of(context).textTheme.titleMedium),
          if (group.streaming) const Text('流媒体组：全部出口竞速，以持续带宽为准，不按偏好排。'),
          for (var i = 0; i < group.exitPreference.length; i++)
            ListTile(
              dense: true,
              title: Text(
                '${i + 1}. ${_prefLabel(group.exitPreference[i])}'
                '${group.raceKinds.contains(group.exitPreference[i]) ? '（与同级竞速）' : ''}',
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_upward),
                    onPressed: i == 0
                        ? null
                        : () => setState(() {
                            final item = group.exitPreference.removeAt(i);
                            group.exitPreference.insert(i - 1, item);
                          }),
                  ),
                  IconButton(
                    icon: const Icon(Icons.arrow_downward),
                    onPressed: i == group.exitPreference.length - 1
                        ? null
                        : () => setState(() {
                            final item = group.exitPreference.removeAt(i);
                            group.exitPreference.insert(i + 1, item);
                          }),
                  ),
                ],
              ),
            ),
          SwitchListTile(
            title: const Text('流媒体最快模式（全出口竞速、带宽为准）'),
            value: group.streaming,
            activeThumbColor: Colors.green,
            inactiveThumbColor: Colors.red,
            onChanged: (value) => setState(() => group.streaming = value),
          ),
          const SizedBox(height: 16),
          Text('手动出口', style: Theme.of(context).textTheme.titleMedium),
          RadioGroup<String>(
            groupValue: group.manualExitTag,
            onChanged: (value) async {
              setState(() => group.manualExitTag = value ?? '');
              if (value != null && value.isNotEmpty) {
                await VPNService.switchSelector(
                  group.selectorTag,
                  value,
                  why: 'manual exit pick',
                );
              }
            },
            child: Column(
              children: [
                const RadioListTile<String>(
                  title: Text('自动（按测速选最快）'),
                  value: '',
                ),
                if (planGroup == null) const Text('连接后这里会列出可选出口（带延迟/地区/类型）。'),
                // Special exits first (MASQUE/家宽/Proton/WARP):
                // with hundreds of subscription nodes the cap must
                // never squeeze MASQUE out of the manual list —
                // YouTube 手动选 MASQUE 播视频 is a headline use.
                for (final member in _manualMembers(planGroup))
                  RadioListTile<String>(
                    title: Text(member.label),
                    subtitle: Text(
                      '${member.kind.label}'
                      '${member.region.isNotEmpty ? ' · ${member.region}${member.regionVerified ? '' : '（按节点名）'}' : ''}'
                      '${member.latencyMs != null ? ' · ${member.latencyMs}ms' : ''}',
                    ),
                    value: member.tag,
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          FilledButton(onPressed: _save, child: const Text('保存并生效')),
        ],
      ),
    );
  }

  List<ExitCandidate> _manualMembers(ServicePlanGroup? planGroup) {
    final members = planGroup?.members ?? const <ExitCandidate>[];
    final special = members
        .where((m) => m.kind != ExitKind.subscription)
        .toList();
    final subs = members
        .where((m) => m.kind == ExitKind.subscription)
        .take(60)
        .toList();
    // Keep the current manual pick visible even past the cap.
    final manual = members.where((m) => m.tag == group.manualExitTag);
    return [
      ...special,
      for (final m in manual)
        if (!special.contains(m) && !subs.contains(m)) m,
      ...subs,
    ];
  }

  String _prefLabel(String pref) => switch (pref) {
    'proton' => 'Proton',
    'home' => '家宽',
    'masque' => 'MASQUE',
    'warp' => 'WARP（团队/免费/MASQUE）',
    'subscription' => '订阅节点',
    _ => pref,
  };
}
