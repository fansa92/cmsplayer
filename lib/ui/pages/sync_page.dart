import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/constants.dart';
import '../../data/sync/lan_transport.dart';
import '../../data/sync/sync_service.dart';
import '../../state/app_state.dart';
import '../../state/sync_store.dart';
import '../widgets/hint_paragraph.dart';

/// 数据同步设置页。
///
/// 两条通路：WebDAV（跨网络、异步）和局域网（同网段、可直连）。
/// 两者共用同一套合并规则，区别只在传输层，所以界面上的"同步"语义一致。
class SyncPage extends StatefulWidget {
  const SyncPage({super.key});

  @override
  State<SyncPage> createState() => _SyncPageState();
}

class _SyncPageState extends State<SyncPage> {
  late final TextEditingController _url;
  late final TextEditingController _user;
  late final TextEditingController _pass;
  late final TextEditingController _path;
  late final TextEditingController _host;
  late final TextEditingController _port;
  late final TextEditingController _device;
  late final TextEditingController _pair;

  @override
  void initState() {
    super.initState();
    // 页面打开时 app.dart 的 _bootstrap 已经调过 load()，配置是就绪的。
    final SyncStore s = context.read<SyncStore>();
    _url = TextEditingController(text: s.webdavUrl);
    _user = TextEditingController(text: s.webdavUser);
    _pass = TextEditingController(text: s.webdavPass);
    _path = TextEditingController(text: s.webdavPath);
    _host = TextEditingController(text: s.lanHost);
    _port = TextEditingController(text: '${s.lanPort}');
    _device = TextEditingController(
      text: s.deviceName.isEmpty ? s.defaultDeviceName : s.deviceName,
    );
    _pair = TextEditingController(text: s.lanPairCodeInput);
  }

  @override
  void dispose() {
    _url.dispose();
    _user.dispose();
    _pass.dispose();
    _path.dispose();
    _host.dispose();
    _port.dispose();
    _device.dispose();
    _pair.dispose();
    super.dispose();
  }

  /// WebDAV 字段改动后保存。逐个字段保存而不是攒着提交：这一页没有"提交"
  /// 按钮，攒着的话用户中途退出就全丢了。
  Future<void> _saveWebDav() => context.read<SyncStore>().saveWebDav(
        url: _url.text,
        user: _user.text,
        pass: _pass.text,
        path: _path.text,
      );

  Future<void> _saveLan() => context.read<SyncStore>().saveLanTarget(
        _host.text,
        int.tryParse(_port.text.trim()) ?? 0,
      );

  /// 配对码不落盘：跟着主机走，每次开启都换新的。
  ///
  /// 存进 SharedPreferences 反而危险 —— 用户在某台机器上手输过一次，
  /// 那个码会一直躺在配置文件里，而主机早就关机换码了。
  Future<void> _savePair() =>
      context.read<SyncStore>().saveLanPairCode(_pair.text);

  @override
  Widget build(BuildContext context) {
    final SyncStore sync = context.watch<SyncStore>();
    final ThemeData theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('数据同步')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: <Widget>[
          _StatusCard(sync: sync, theme: theme),
          const _SectionLabel('WebDAV'),
          const _Hint('适合跨网络同步。坚果云、Nextcloud 等支持 WebDAV 的服务都可以。'),
          _field(
            controller: _url,
            label: '服务地址',
            hint: 'https://dav.example.com/dav',
            keyboard: TextInputType.url,
            onSubmitted: (_) => _saveWebDav(),
          ),
          _field(
            controller: _user,
            label: '用户名',
            onSubmitted: (_) => _saveWebDav(),
          ),
          _field(
            controller: _pass,
            label: '应用密码',
            obscure: true,
            onSubmitted: (_) => _saveWebDav(),
          ),
          _field(
            controller: _path,
            label: '存储路径',
            hint: K.defaultWebDavPath,
            onSubmitted: (_) => _saveWebDav(),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: FilledButton.tonal(
                    onPressed: sync.busy
                        ? null
                        : () async {
                            await _saveWebDav();
                            if (!context.mounted) return;
                            await context.read<SyncStore>().testWebDav();
                          },
                    child: const Text('测试连接'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: sync.busy || sync.webdavUrl.trim().isEmpty
                        ? null
                        : () async {
                            await _saveWebDav();
                            if (!context.mounted) return;
                            await context.read<SyncStore>().syncWebDav();
                          },
                    child: const Text('同步'),
                  ),
                ),
              ],
            ),
          ),
          const _SectionLabel('局域网'),
          const _Hint('两台设备在同一个网络下直连，不需要服务器。'),
          _field(
            controller: _device,
            label: '本设备名称',
            hint: sync.defaultDeviceName,
            onSubmitted: (String v) =>
                context.read<SyncStore>().saveDeviceName(v),
          ),
          _field(
            controller: _host,
            label: '对方地址',
            hint: '192.168.1.8',
            keyboard: TextInputType.url,
            onSubmitted: (String v) => _saveLan(),
          ),
          _field(
            controller: _port,
            label: '端口',
            hint: '${K.defaultLanPort}',
            keyboard: TextInputType.number,
            onSubmitted: (String v) => _saveLan(),
          ),
          _field(
            controller: _pair,
            label: '配对码',
            hint: '对方开启主机时显示的 6 位数字',
            keyboard: TextInputType.number,
            onSubmitted: (String v) => _savePair(),
          ),
          if (sync.peers.isNotEmpty)
            _PeerList(
              sync: sync,
              onPick: (LanPeer p) {
                // 配对码一起带过来：自动发现已经拿到了，
                // 不让用户再手输一遍。
                sync.pickPeerWithCode(p);
                _host.text = p.ip;
                _port.text = '${p.port}';
                _pair.text = p.pairCode;
              },
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: FilledButton.tonal(
                    onPressed: sync.busy || sync.discovering
                        ? null
                        : () async {
                            await _saveLan();
                            if (!context.mounted) return;
                            await context.read<SyncStore>().discover();
                          },
                    child: Text(sync.discovering ? '查找中…' : '查找设备'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: sync.busy || sync.lanHost.trim().isEmpty
                        ? null
                        : () async {
                            await _saveLan();
                            if (!context.mounted) return;
                            await context.read<SyncStore>().syncLan();
                          },
                    child: const Text('同步'),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          ListTile(
            leading: Icon(
              sync.hostingRunning
                  ? Icons.stop_circle_outlined
                  : Icons.wifi_tethering,
            ),
            title: Text(sync.hostingRunning ? '关闭局域网主机' : '开启局域网主机'),
            subtitle: Text(
              sync.hostingRunning
                  ? '其他设备连接 ${sync.hostingAddress}，配对码 ${sync.lanPairCode}'
                  : '开启后，别的设备可以主动连到本机拉取数据',
            ),
            onTap: sync.busy
                ? null
                : () => sync.hostingRunning
                    ? context.read<SyncStore>().stopHost()
                    : context.read<SyncStore>().startHost(),
          ),
          const _SectionLabel('说明'),
          const HintParagraph(
            '同步的是播放记录、收藏和源列表三样，不含账号与密码。\n\n'
            '两边都有改动时按时间取新，删除会保留为"墓碑"，'
            '不会被对方的旧数据复活。\n\n'
            '本机的 WebDAV 密码以明文存在本机，请只在信任的设备上使用。',
          ),
          _AutoSyncCard(),
          const _BackupCard(),
        ],
      ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    String? hint,
    bool obscure = false,
    TextInputType? keyboard,
    required ValueChanged<String> onSubmitted,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: TextField(
        controller: controller,
        obscureText: obscure,
        keyboardType: keyboard,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          isDense: true,
          border: const OutlineInputBorder(),
        ),
        onSubmitted: (_) => onSubmitted(controller.text),
      ),
    );
  }
}

// ---------------------------------------------------------------- 子组件

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.sync, required this.theme});

  final SyncStore sync;
  final ThemeData theme;

  /// 阶段 -> 一句话。null 表示不在同步中。
  static String? phaseText(SyncStore sync) => switch (sync.phase) {
        SyncPhase.readingLocal => '正在读取本地数据…',
        SyncPhase.downloading => '正在从 ${sync.transportLabel} 拉取…',
        SyncPhase.uploading => '正在推送到 ${sync.transportLabel} …',
        SyncPhase.writingLocal => '正在写回本地…',
        SyncPhase.done || null => null,
      };

  @override
  Widget build(BuildContext context) {
    final String? error = sync.lastError;
    final String? message = sync.lastMessage;
    final String? phase = phaseText(sync);

    // 同步中没有结果可显示、也没有历史记录时，整块不占位。
    if (error == null && message == null && sync.lastSyncAt == null &&
        phase == null) {
      return const SizedBox.shrink();
    }

    final Color tint =
        error != null ? theme.colorScheme.error : theme.colorScheme.primary;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: tint.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: tint.withValues(alpha: 0.25)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (sync.busy)
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2, color: tint),
                ),
              )
            else
              Icon(
                error != null
                    ? Icons.error_outline
                    : Icons.check_circle_outline,
                size: 18,
                color: tint,
              ),
            const SizedBox(width: 10),
            Expanded(
              // 优先显示错误；其次阶段（同步中）；最后才是上轮结果。
              // 用户点完「同步」最想看到的是现在卡在哪，而不是上次的总结。
              child: Text(
                error ?? phase ?? message ?? '',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: tint,
                  height: 1.5,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PeerList extends StatelessWidget {
  const _PeerList({required this.sync, required this.onPick});

  final SyncStore sync;
  final ValueChanged<LanPeer> onPick;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Container(
        decoration: BoxDecoration(
          border:
              Border.all(color: Theme.of(context).colorScheme.outlineVariant),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          children: <Widget>[
            for (int i = 0; i < sync.peers.length; i++)
              ListTile(
                dense: true,
                leading: const Icon(Icons.lan_outlined, size: 20),
                title: Text(sync.peers[i].label),
                // 副标题带上配对码：用户能立刻看出"选它就用这个码"，
                // 不用再猜那个空文本框该填什么。
                subtitle: Text(
                  sync.peers[i].pairCode.isEmpty
                      ? '${sync.peers[i].ip}:${sync.peers[i].port}'
                      : '${sync.peers[i].ip}:${sync.peers[i].port}'
                          ' · 配对码 ${sync.peers[i].pairCode}',
                ),
                trailing: const Icon(Icons.chevron_right, size: 20),
                onTap: () => onPick(sync.peers[i]),
              ),
          ],
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: Theme.of(context).colorScheme.primary,
            ),
      ),
    );
  }
}

/// 自动同步卡片：开关 + 间隔选择 + 当前状态。
///
/// 只有 WebDAV 地址填了才有意义，没填时整块置灰并提示先填 WebDAV。
class _AutoSyncCard extends StatelessWidget {
  const _AutoSyncCard();

  @override
  Widget build(BuildContext context) {
    final SyncStore sync = context.watch<SyncStore>();
    final AppState app = context.watch<AppState>();
    final ThemeData theme = Theme.of(context);
    final bool hasWebDav = sync.webdavUrl.trim().isNotEmpty;
    final bool enabled = app.autoSyncEnabled && hasWebDav;
    final int minutes = app.autoSyncIntervalMinutes;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: Container(
        decoration: BoxDecoration(
          color: hasWebDav
              ? (enabled ? theme.colorScheme.primaryContainer : null)
              : theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14),
        ),
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    '自动同步',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Switch(
                  value: enabled,
                  onChanged: (bool v) async {
                    await app.setAutoSyncEnabled(v);
                    if (v) {
                      final int m = minutes > 0 ? minutes : 30;
                      await app.setAutoSyncIntervalMinutes(m);
                    }
                    await sync.startAutoSync(intervalMinutes: minutes);
                  },
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (hasWebDav) ...<Widget>[
              Text(
                '每 $minutes 分钟自动拉一次 WebDAV，失败静默，不打扰播放。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  for (final int m in K.autoSyncIntervals)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(m < 60 ? '$m 分钟' : '${m ~/ 60} 小时'),
                        selected: minutes == m,
                        onSelected: (bool sel) async {
                          if (!sel) return;
                          await app.setAutoSyncIntervalMinutes(m);
                          if (app.autoSyncEnabled) {
                            await sync.startAutoSync(intervalMinutes: m);
                          }
                        },
                      ),
                    ),
                ],
              ),
            ] else
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '还没填 WebDAV 地址，自动同步不可用。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            if (enabled && sync.retryInSeconds > 0)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  children: <Widget>[
                    Icon(Icons.schedule,
                        size: 14, color: theme.colorScheme.error),
                    const SizedBox(width: 6),
                    Text(
                      '上次同步失败，${sync.retryInSeconds} 秒后重试',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 同步快照卡片：列出最近的本地快照，提供一键恢复。
///
/// 只在真的同步过（有快照文件）时才出现，避免给从没同步过的用户
/// 看一个空面板。恢复是不可逆操作，弹确认框。
class _BackupCard extends StatefulWidget {
  const _BackupCard();

  @override
  State<_BackupCard> createState() => _BackupCardState();
}

class _BackupCardState extends State<_BackupCard> {
  List<SyncBackupInfo>? _items;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final List<SyncBackupInfo> items =
        await context.read<SyncStore>().listBackups();
    if (!mounted) return;
    setState(() => _items = items);
  }

  Future<void> _restore(SyncBackupInfo info) async {
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('恢复快照'),
        content: Text(
          '将用 ${info.label} 的本地数据覆盖当前记录、收藏和源列表。\n'
          '此操作不可撤销，确定继续？',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('恢复'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final SyncStore sync = context.read<SyncStore>();
    final bool ok2 = await sync.restoreBackup(info);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(ok2 ? '已恢复' : (sync.lastError ?? '恢复失败'))),
    );
    if (ok2) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final List<SyncBackupInfo>? items = _items;
    if (items == null || items.isEmpty) return const SizedBox.shrink();
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Container(
        decoration: BoxDecoration(
          border: Border.all(color: theme.colorScheme.outlineVariant),
          borderRadius: BorderRadius.circular(14),
        ),
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.history, size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Text(
                  '同步前快照',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '每次同步前自动把本机数据存一份，最多留 5 份。'
              '合并出错或远端被覆盖时，可以从中恢复。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            for (final SyncBackupInfo info in items)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.restore, size: 20),
                title: Text(info.label),
                trailing: const Icon(Icons.chevron_right, size: 20),
                onTap: () => _restore(info),
              ),
          ],
        ),
      ),
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
      child: Text(
        text,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
      ),
    );
  }
}
