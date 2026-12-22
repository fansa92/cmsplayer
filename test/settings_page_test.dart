import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:cms_player/core/storage/settings_store.dart';
import 'package:cms_player/core/utils/responsive.dart';
import 'package:cms_player/state/app_state.dart';
import 'package:cms_player/state/favorites_store.dart';
import 'package:cms_player/state/history_store.dart';
import 'package:cms_player/state/source_store.dart';
import 'package:cms_player/state/sync_store.dart';
import 'package:cms_player/ui/pages/settings_page.dart';

import 'helpers/fakes.dart';

void main() {
  useIsolatedStores();

  Future<void> mount(WidgetTester tester,
      {Size size = const Size(1400, 6000)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final SettingsStore settings = SettingsStore();
    final HistoryStore history = HistoryStore();
    final FavoritesStore favorites = FavoritesStore();
    final SourceStore sources = SourceStore(settings);
    await tester.pumpWidget(
      MultiProvider(
        providers: <ChangeNotifierProvider<ChangeNotifier>>[
          ChangeNotifierProvider<AppState>.value(value: AppState(settings)),
          ChangeNotifierProvider<SourceStore>.value(value: sources),
          ChangeNotifierProvider<HistoryStore>.value(value: history),
          ChangeNotifierProvider<FavoritesStore>.value(value: favorites),
          ChangeNotifierProvider<SyncStore>.value(
            value: SyncStore(settings, history, favorites, sources),
          ),
        ],
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    await tester.pump();
  }

  testWidgets('设置按组排列，每组的项在自己的标题下面', (WidgetTester tester) async {
    await mount(tester);
    final List<String> groups = <String>[
      '外观',
      '播放',
      '片头片尾',
      '线路与解码',
      '字幕与音轨',
      '隐私',
      if (PlatformInfo.isDesktop) '桌面',
      '搜索',
      '数据与同步',
      '存储与清理',
      '关于',
    ];
    double y(String t) => tester.getTopLeft(find.text(t).first).dy;
    for (int i = 1; i < groups.length; i++) {
      expect(y(groups[i - 1]) < y(groups[i]), isTrue,
          reason: '${groups[i - 1]} 应在 ${groups[i]} 之前');
    }
    // 抽查几项落在正确的组里。
    void inGroup(String item, String group, String next) {
      expect(y(item) > y(group) && y(item) < y(next), isTrue,
          reason: '$item 应在「$group」组');
    }

    inGroup('默认倍速', '播放', '片头片尾');
    inGroup('自动跳过片头', '片头片尾', '线路与解码');
    inGroup('播放失败时自动换源', '线路与解码', '字幕与音轨');
    inGroup('硬件解码', '线路与解码', '字幕与音轨');
    inGroup('沿用字幕选择', '字幕与音轨', '隐私');
    inGroup('导出完整备份', '数据与同步', '存储与清理');
    inGroup('清空收藏', '存储与清理', '关于');
  });

  testWidgets('宽屏下内容限宽居中', (WidgetTester tester) async {
    await mount(tester);
    final Size list = tester.getSize(find.byType(ListView));
    expect(list.width, 760);
    expect(tester.getTopLeft(find.byType(ListView)).dx, (1400 - 760) / 2);
  });

  testWidgets('窄屏下铺满', (WidgetTester tester) async {
    await mount(tester, size: const Size(400, 6000));
    expect(tester.getSize(find.byType(ListView)).width, 400);
  });
}
