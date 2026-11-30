import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flowrite/providers/settings_provider.dart';
import 'package:flowrite/providers/sync_provider.dart';
import 'package:flowrite/providers/theme_provider.dart';
import 'package:flowrite/widgets/settings_panel.dart';

void main() {
  testWidgets(
      'SettingsPanel updates its theme colors immediately when theme mode changes (#7)',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final themeProvider = ThemeProvider();
    final settingsProvider = SettingsProvider();
    final syncProvider = SyncProvider();
    addTearDown(themeProvider.dispose);
    addTearDown(settingsProvider.dispose);
    addTearDown(syncProvider.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: themeProvider),
          ChangeNotifierProvider.value(value: settingsProvider),
          ChangeNotifierProvider.value(value: syncProvider),
        ],
        child: Consumer<ThemeProvider>(
          builder: (context, tp, _) => MaterialApp(
            themeMode: tp.materialThemeMode,
            theme: tp.lightTheme,
            darkTheme: tp.darkTheme,
            home: const Scaffold(
              body: SingleChildScrollView(
                child: SettingsPanel(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // Select Light mode first
    await tester.tap(find.text('Light'));
    await tester.pump();
    expect(themeProvider.themeMode, AppThemeMode.light);

    final lightThemeWidget = tester.widget<Theme>(
      find.ancestor(
        of: find.text('Your Atmosphere'),
        matching: find.byType(Theme),
      ).first,
    );
    expect(lightThemeWidget.data.brightness, Brightness.light);

    // Select Dark mode while SettingsPanel remains open
    await tester.tap(find.text('Dark'));
    await tester.pump();
    expect(themeProvider.themeMode, AppThemeMode.dark);

    final darkThemeWidget = tester.widget<Theme>(
      find.ancestor(
        of: find.text('Your Atmosphere'),
        matching: find.byType(Theme),
      ).first,
    );
    expect(darkThemeWidget.data.brightness, Brightness.dark);
    expect(
      darkThemeWidget.data.colorScheme.surface,
      isNot(equals(lightThemeWidget.data.colorScheme.surface)),
    );
  });
}
