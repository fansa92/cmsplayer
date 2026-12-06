import '../../core/utils/text_utils.dart';

/// 播放队列里的一条：要看的「某部片子的某一条线路的某一集」。
///
/// 用 [key] 去重：同一部片子同一条线路的同一集只保留一条。
/// 位置信息（线路名 / 集名）存进去是为了队列弹层里不用回查详情
/// 也能把「繁花 · 线路A · 第03集」画出来。
class QueueEntry {
  const QueueEntry({
    required this.key,
    required this.sourceId,
    required this.sourceName,
    required this.vodId,
    required this.vodName,
    required this.lineIndex,
    required this.episodeIndex,
    this.lineName = '',
    this.episodeName = '',
    required this.addedAt,
  });

  /// `sourceId|vodId|lineIndex|episodeIndex`。
  final String key;
  final String sourceId;
  final String sourceName;
  final String vodId;
  final String vodName;
  final int lineIndex;
  final int episodeIndex;
  final String lineName;
  final String episodeName;
  final DateTime addedAt;

  factory QueueEntry.fromJson(Map<String, dynamic> json) {
    final String sourceId = strOf(json['sourceId']);
    final String vodId = strOf(json['vodId']);
    final int lineIndex = intOf(json['lineIndex']);
    final int episodeIndex = intOf(json['episodeIndex']);
    return QueueEntry(
      key: strOf(
        json['key'],
        '$sourceId|$vodId|$lineIndex|$episodeIndex',
      ),
      sourceId: sourceId,
      sourceName: strOf(json['sourceName']),
      vodId: vodId,
      vodName: strOf(json['vodName']),
      lineIndex: lineIndex,
      episodeIndex: episodeIndex,
      lineName: strOf(json['lineName']),
      episodeName: strOf(json['episodeName']),
      addedAt: DateTime.tryParse(strOf(json['addedAt'])) ?? DateTime.now(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'key': key,
        'sourceId': sourceId,
        'sourceName': sourceName,
        'vodId': vodId,
        'vodName': vodName,
        'lineIndex': lineIndex,
        'episodeIndex': episodeIndex,
        'lineName': lineName,
        'episodeName': episodeName,
        'addedAt': addedAt.toIso8601String(),
      };

  /// 弹层里的一行文案：`片名 · 线路 · 集名`，空段省略。
  String get label {
    final StringBuffer buf = StringBuffer(vodName);
    if (lineName.isNotEmpty) buf.write(' · $lineName');
    if (episodeName.isNotEmpty) buf.write(' · $episodeName');
    return buf.toString();
  }
}
