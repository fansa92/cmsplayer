import 'package:flutter/material.dart';

import '../../data/models/vod_item.dart';
import 'cached_image.dart';
import '../../core/theme/app_theme.dart';

/// 海报卡片。
class VodCard extends StatelessWidget {
  const VodCard({
    super.key,
    required this.item,
    required this.onTap,
    this.onLongPress,
    this.headers = const <String, String>{},
    this.progress = 0,
    this.sourceLabel,
    this.updateLabel,
  });

  final VodItem item;
  final VoidCallback onTap;

  /// 长按回调（收藏页用：加入播放队列）。null 时不可长按。
  final VoidCallback? onLongPress;
  final Map<String, String> headers;

  /// 0~1 的续播进度，大于 0 时在海报底部画进度条。
  final double progress;

  /// 多源搜索时展示来源站点名。
  final String? sourceLabel;

  /// 左下角的更新提示（如「更新至 12 集」），收藏页用。
  final String? updateLabel;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final String badgeRaw = item.badgeText;
    final String? badge = badgeRaw.isEmpty ? null : _trimBadge(badgeRaw);
    final String score = item.scoreLabel;
    final double ratio = progress.clamp(0.0, 1.0);
    final String semanticLabel = <String>[
      item.name,
      if (badge != null) badge,
      if (score.isNotEmpty) '评分 $score',
      if (item.hitsLabel.isNotEmpty) '播放 ${item.hitsLabel}',
      if (item.endLabel != null) item.endLabel!,
      if (updateLabel != null) updateLabel!,
      if (sourceLabel != null) sourceLabel!,
    ].join('，');

    return Tooltip(
      message: item.name,
      child: Semantics(
        button: true,
        label: semanticLabel,
        child: ExcludeSemantics(
          child: InkWell(
            onTap: onTap,
            onLongPress: onLongPress,
            hoverColor: theme.colorScheme.primary.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      CachedImage(
                        url: item.pic,
                        headers: headers,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      if (score.isNotEmpty)
                        Positioned(
                          top: 6,
                          left: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.badgeScrim,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              score,
                              style: TextStyle(
                                fontSize: AppTheme.badgeFontSize,
                                height: 1.3,
                                color: Colors.amber.shade300,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      if (badge != null)
                        Positioned(
                          top: 6,
                          right: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: AppTheme.badgeScrim,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              badge,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: AppTheme.badgeFontSize,
                                height: 1.3,
                                color: Colors.white,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                      if (updateLabel != null)
                        Positioned(
                          left: 6,
                          bottom: 8,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.primary,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              updateLabel!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: AppTheme.badgeFontSize,
                                height: 1.3,
                                color: theme.colorScheme.onPrimary,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      if (ratio > 0)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: ClipRRect(
                            borderRadius: const BorderRadius.vertical(
                              bottom: Radius.circular(10),
                            ),
                            child: LinearProgressIndicator(
                              value: ratio,
                              minHeight: 3,
                              backgroundColor: Colors.black45,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (sourceLabel != null || item.typeName.isNotEmpty)
                  Text(
                    sourceLabel ?? item.typeName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontSize: 11,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 徽标文本太长会盖住海报，做一次截断。
  static String _trimBadge(String raw) {
    final String text = raw.replaceAll('\n', ' ').trim();
    return text.length > 8 ? '${text.substring(0, 8)}…' : text;
  }
}

/// 历史记录卡片：额外显示"看到第几集"。
///
/// [selecting] 为真时进入多选态：海报压一层遮罩并在右上角显示勾选圆点，
/// [selected] 决定该圆点是否打勾。
class HistoryCard extends StatelessWidget {
  const HistoryCard({
    super.key,
    required this.pic,
    required this.title,
    required this.subtitle,
    required this.progressLabel,
    required this.progress,
    required this.onTap,
    this.onLongPress,
    this.headers = const <String, String>{},
    this.selecting = false,
    this.selected = false,
  });

  final String pic;
  final String title;
  final String subtitle;
  final String progressLabel;
  final double progress;
  final VoidCallback onTap;

  /// 长按回调，用来进入多选模式。
  final VoidCallback? onLongPress;
  final Map<String, String> headers;
  final bool selecting;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final String semanticLabel = <String>[
      title,
      subtitle,
      progressLabel,
    ].join('，');

    return Tooltip(
      message: title,
      child: Semantics(
        button: true,
        selected: selecting ? selected : null,
        label: semanticLabel,
        child: ExcludeSemantics(
          child: InkWell(
            onTap: onTap,
            onLongPress: onLongPress,
            hoverColor: theme.colorScheme.primary.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      CachedImage(
                        url: pic,
                        headers: headers,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: ClipRRect(
                          borderRadius: const BorderRadius.vertical(
                            bottom: Radius.circular(10),
                          ),
                          child: LinearProgressIndicator(
                            value: progress.clamp(0.0, 1.0),
                            minHeight: 3,
                            backgroundColor: Colors.black45,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      ),
                      Positioned(
                        left: 6,
                        bottom: 10,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: AppTheme.badgeScrim,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            progressLabel,
                            style: const TextStyle(
                              fontSize: AppTheme.badgeFontSize,
                              color: Colors.white,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                      if (selecting) ...<Widget>[
                        Positioned.fill(
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: selected
                                    ? theme.colorScheme.primary
                                        .withValues(alpha: 0.28)
                                    : Colors.black.withValues(alpha: 0.32),
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),
                        ),
                        Positioned.fill(
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: selected
                                      ? theme.colorScheme.primary
                                      : Colors.white70,
                                  width: selected ? 2 : 1,
                                ),
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          top: 6,
                          right: 6,
                          child: IgnorePointer(
                            child: Container(
                              width: 22,
                              height: 22,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: selected
                                    ? theme.colorScheme.primary
                                    : Colors.black38,
                                border: Border.all(
                                  color: Colors.white,
                                  width: 1.5,
                                ),
                              ),
                              child: selected
                                  ? Icon(
                                      Icons.check,
                                      size: 14,
                                      color: theme.colorScheme.onPrimary,
                                    )
                                  : null,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 11,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 把年份 / 地区 / 类型拼成一行元信息。
String describeMeta(VodItem item) {
  final List<String> parts = <String>[
    if (item.year.isNotEmpty) item.year,
    if (item.area.isNotEmpty) item.area,
    if (item.typeName.isNotEmpty) item.typeName,
  ];
  return parts.join(' · ');
}
