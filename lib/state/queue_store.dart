import 'package:flutter/foundation.dart';

import '../core/constants.dart';
import '../core/storage/json_store.dart';
import '../data/models/queue_entry.dart';
import '../data/models/vod_source.dart';

/// 播放队列：手动加入的「接下来要看」的批次。
///
/// 与「自动下一集」的关系：当前集播完时，若队列非空则先按队列走；
/// 队列为空时回到原来的「同一片下一集」逻辑。两条路共用同一套降级，
/// 队列跳集失败不会卡死 —— [QueueStore] 只负责"下一条是什么"，
/// 真正打开失败仍走 [PlayerController] 的降级链。
///
/// 持久化走项目统一的 [JsonStore]（整文件 JSON）：队列是百条级的小数据，
/// 与收藏 / 历史 / 源同一套机制，零代码生成。队列是**本机**的播放意图，
/// 不参与多设备同步（别的设备同步过来不该替你决定接下来看什么）。
class QueueStore extends ChangeNotifier {
  QueueStore({Future<List<QueueEntry>> Function()? factory})
      : _load = factory ?? _loadDefault;

  /// 测试注入点：换成纯内存实现，不碰 [JsonStore]。
  static final Future<List<QueueEntry>> Function() _loadDefault = _readDisk;

  Future<List<QueueEntry>> Function()? _load;

  List<QueueEntry> _entries = <QueueEntry>[];
  bool _loading = false;
  bool _disposed = false;

  bool get loading => _loading;

  /// 队列内容（先进先出）。
  List<QueueEntry> get entries => _entries;

  int get length => _entries.length;

  bool get isEmpty => _entries.isEmpty;

  void _emit() {
    if (_disposed) return;
    notifyListeners();
  }

  Future<void> load() async {
    _loading = true;
    _emit();
    try {
      final Future<List<QueueEntry>> Function()? loader = _load;
      _entries = loader != null ? await loader() : await _readDisk();
    } finally {
      _loading = false;
      _emit();
    }
  }

  /// 加入一条。已存在同 key 的不重复加入，返回是否**新加入**。
  Future<bool> add(QueueEntry entry) async {
    if (_entries.any((QueueEntry e) => e.key == entry.key)) {
      await _save();
      return false;
    }
    _entries.add(entry);
    // 按加入时间裁剪最旧的，与收藏 / 历史同一套上限习惯。
    if (_entries.length > K.queueMaxEntries) {
      _entries.removeRange(0, _entries.length - K.queueMaxEntries);
    }
    await _save();
    _emit();
    return true;
  }

  /// 移除一条（按 key）。
  Future<void> remove(String key) async {
    final int index = _entries.indexWhere((QueueEntry e) => e.key == key);
    if (index < 0) return;
    _entries.removeAt(index);
    await _save();
    _emit();
  }

  /// 清空。
  Future<void> clear() async {
    if (_entries.isEmpty) return;
    _entries = <QueueEntry>[];
    await _save();
    _emit();
  }

  /// 取并弹出队首；队列空时返回 null。
  Future<QueueEntry?> pop() async {
    if (_entries.isEmpty) return null;
    final QueueEntry head = _entries.removeAt(0);
    await _save();
    _emit();
    return head;
  }

  /// 队首的下一条，不弹出（界面显示「接下来」用）。
  QueueEntry? get peek => _entries.isEmpty ? null : _entries.first;

  Future<void> _save() =>
      JsonStore.writeList(
        K.boxQueue,
        _entries.map((QueueEntry e) => e.toJson()).toList(),
      );

  static Future<List<QueueEntry>> _readDisk() async {
    final List<Map<String, dynamic>> raw = await JsonStore.readList(K.boxQueue);
    return raw.map(QueueEntry.fromJson).toList();
  }

  /// 从「某源某影片某线路某集」直接构造一条。
  ///
  /// 收藏 / 历史 / 详情页的「加入队列」都走这里，避免各处拼 key。
  static QueueEntry of({
    required VodSource source,
    required String vodId,
    required String vodName,
    required int lineIndex,
    required int episodeIndex,
    String lineName = '',
    String episodeName = '',
  }) {
    final String id = vodId;
    return QueueEntry(
      key: '${source.id}|$id|$lineIndex|$episodeIndex',
      sourceId: source.id,
      sourceName: source.name,
      vodId: id,
      vodName: vodName,
      lineIndex: lineIndex,
      episodeIndex: episodeIndex,
      lineName: lineName,
      episodeName: episodeName,
      addedAt: DateTime.now(),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
