import 'play_line.dart';
import 'vod_item.dart';
import 'vod_source.dart';

/// 交给播放页的完整上下文。
class PlayTask {
  const PlayTask({
    required this.source,
    required this.item,
    required this.lineIndex,
    required this.episodeIndex,
  });

  final VodSource source;
  final VodItem item;
  final int lineIndex;
  final int episodeIndex;

  List<PlayLine> get lines => item.playLines;

  PlayLine? get line {
    if (lineIndex < 0 || lineIndex >= lines.length) return null;
    return lines[lineIndex];
  }

  PlayEpisode? get episode {
    final PlayLine? l = line;
    if (l == null) return null;
    if (episodeIndex < 0 || episodeIndex >= l.episodes.length) return null;
    return l.episodes[episodeIndex];
  }

  bool get isValid => line != null && episode != null;

  String get recordKey => '${source.id}|${item.id}';

  String get title => item.name;

  String get subtitle {
    final PlayLine? l = line;
    final PlayEpisode? e = episode;
    if (l == null || e == null) return '';
    return '${l.name} · ${e.name}';
  }

  bool get hasNext =>
      episodeIndex >= 0 && episodeIndex < (line?.episodes.length ?? 0) - 1;
  bool get hasPrev => episodeIndex > 0;

  /// 同一线路的下一集。没有下一集时为 null。
  ///
  /// 只做「同线路 + 下一集」这一种：跨线路 / 跨源的下一集依赖用户在
  /// 选集面板里的选择，提前算大概率白算，反而给资源站添一堆无谓请求。
  PlayEpisode? get nextEpisode {
    final PlayLine? l = line;
    if (l == null) return null;
    if (!hasNext) return null;
    return l.episodes[episodeIndex + 1];
  }

  /// 复制一份，允许换源 / 换影片（跨源降级时用）。
  PlayTask copyWith({
    VodSource? source,
    VodItem? item,
    int? lineIndex,
    int? episodeIndex,
  }) =>
      PlayTask(
        source: source ?? this.source,
        item: item ?? this.item,
        lineIndex: lineIndex ?? this.lineIndex,
        episodeIndex: episodeIndex ?? this.episodeIndex,
      );

  @override
  String toString() => 'PlayTask(${item.name} [$lineIndex/$episodeIndex])';
}
