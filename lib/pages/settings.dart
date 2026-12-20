import 'dart:async';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flex_color_picker/flex_color_picker.dart';
import 'package:shizuku_apk_installer/shizuku_apk_installer.dart'
    hide InstallerMode;
import 'package:obtainium/components/category_editor.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/ui_widgets.dart';
import 'package:obtainium/components/generated_form_renderer.dart';
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/core/logging/app_logger.dart';
import 'package:obtainium/installers/root_installer.dart';
import 'package:obtainium/installers/shizuku_installer.dart';
import 'package:obtainium/main.dart';
import 'package:obtainium/pages/import_export.dart';
import 'package:obtainium/pages/pinned_certificates.dart';
import 'package:obtainium/utils/nav_helper.dart';
import 'package:path_provider/path_provider.dart';
import 'package:android_package_manager/android_package_manager.dart'
    show PackageInfo;
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/discoverium_repo.dart';
import 'package:obtainium/providers/external_install_bridge.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/theme.dart';
import 'package:obtainium/utils/update_health.dart';
import 'package:obtainium/utils/locale_utils.dart';
import 'package:obtainium/utils/native_features.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher_string.dart';

const _settingsSectionPadding = EdgeInsets.only(
  top: AppSpacings.xl,
  bottom: AppSpacings.sm,
);

/// Which settings screen to render. `null` shows the top-level menu.
enum SettingsSection {
  about,
  import,
  export,
  updates,
  updateHealth,
  repoApps,
  sourceSpecific,
  appearance,
  categories,
}

class SettingsPage extends StatefulWidget {
  final SettingsSection? section;

  const SettingsPage({super.key, this.section});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  /// Stable for the process lifetime, and each section is its own page, so
  /// hold it across States rather than re-probing on every navigation.
  static int? _cachedAndroidSdkInt;

  int? androidSdkInt = _cachedAndroidSdkInt;

  /// Stable for the process lifetime, like [_cachedAndroidSdkInt].
  static PackageInfo? _cachedOwnPackageInfo;
  int _installerCheckSeq = 0;
  bool _isRunningBgCheck = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final sp = context.read<SettingsProvider>();
      if (sp.prefs == null) sp.initializeSettings();
      initAndroidSdk();
    });
  }

  Future<void> _triggerManualBgCheck() async {
    if (_isRunningBgCheck) return;
    setState(() => _isRunningBgCheck = true);
    AppLogger.info('Manual BG update check triggered from settings');
    try {
      final taskId = 'manual_${DateTime.now().millisecondsSinceEpoch}';
      await bgUpdateCheck(taskId, null, forceAll: true);
      AppLogger.info('Manual BG update check completed successfully');
    } catch (e, stack) {
      AppLogger.error(
        e,
        stackTrace: stack,
        message: 'Manual BG update check crashed',
      );
    }
    if (!mounted) return;
    setState(() => _isRunningBgCheck = false);
  }

  Future<void> initAndroidSdk() async {
    if (_cachedAndroidSdkInt != null) {
      // Another page may have resolved it after this one was constructed.
      if (androidSdkInt != _cachedAndroidSdkInt && mounted) {
        setState(() => androidSdkInt = _cachedAndroidSdkInt);
      }
      return;
    }
    try {
      final info = await DeviceInfoPlugin().androidInfo;
      _cachedAndroidSdkInt = info.version.sdkInt;
      androidSdkInt = _cachedAndroidSdkInt;
      if (mounted) setState(() {});
    } catch (e) {
      if (!mounted) return;
      AppLogger.error(e, message: 'Failed to get Android SDK info');
    }
  }

  Future<bool> showColorPickerDialog(
    SettingsProvider settingsProvider,
    ColorSwatch<Object> obtainiumSwatch,
  ) async {
    final titleText = tr(
      'selectX',
      args: [lowerCaseUnlessLang(tr('colour'), 'de')],
    );
    if (settingsProvider.isTV) {
      final picked = await showTvColourPickerDialog(
        context,
        initialColor: settingsProvider.themeColor,
        title: titleText,
        extraColors: [obtainiumThemeColor],
        onColorChanged: (color) {
          settingsProvider.themeColor = color;
          setState(() {});
        },
      );
      return picked != null;
    }
    final Map<ColorSwatch<Object>, String> colorsNameMap =
        <ColorSwatch<Object>, String>{obtainiumSwatch: 'Discoverium'};
    return ColorPicker(
      color: settingsProvider.themeColor,
      onColorChanged: (Color color) {
        settingsProvider.themeColor = color;
        setState(() {});
      },
      actionButtons: const ColorPickerActionButtons(
        okButton: true,
        closeButton: true,
        dialogActionButtons: false,
      ),
      pickersEnabled: const <ColorPickerType, bool>{
        ColorPickerType.both: false,
        ColorPickerType.primary: false,
        ColorPickerType.accent: false,
        ColorPickerType.bw: false,
        ColorPickerType.custom: true,
        ColorPickerType.wheel: true,
      },
      pickerTypeLabels: <ColorPickerType, String>{
        ColorPickerType.custom: tr('standard'),
        ColorPickerType.wheel: tr('custom'),
      },
      title: Text(titleText, style: Theme.of(context).textTheme.titleLarge),
      wheelDiameter: 192,
      wheelSquareBorderRadius: 32,
      width: 48,
      height: 48,
      borderRadius: AppRadii.large,
      spacing: AppSpacings.elementGap,
      runSpacing: AppSpacings.elementGap,
      enableShadesSelection: false,
      customColorSwatchesAndNames: colorsNameMap,
      showMaterialName: true,
      showColorName: true,
      materialNameTextStyle: Theme.of(context).textTheme.bodySmall,
      colorNameTextStyle: Theme.of(context).textTheme.bodySmall,
      copyPasteBehavior: const ColorPickerCopyPasteBehavior(
        longPressMenu: true,
      ),
    ).showPickerDialog(
      context,
      transitionBuilder:
          (
            BuildContext context,
            Animation<double> a1,
            Animation<double> a2,
            Widget widget,
          ) {
            final double curvedValue = Curves.easeInOutCubicEmphasized
                .transform(a1.value);
            return Transform(
              alignment: Alignment.center,
              transform: Matrix4.diagonal3Values(curvedValue, curvedValue, 1),
              child: Opacity(opacity: a1.value, child: widget),
            );
          },
      transitionDuration: const Duration(milliseconds: 250),
    );
  }

  void handleColorPickerCancel(Color previousColor, SettingsProvider sp) {
    sp.themeColor = previousColor;
    setState(() {});
  }

  void handleInstallerModeChange(
    SettingsProvider settingsProvider,
    String mode,
    int currentSeq,
  ) {
    if (_installerCheckSeq != currentSeq) return;
    settingsProvider.selectionClick();
    if (mode == InstallerMode.shizuku.name) {
      _installerCheckSeq++;
      final seq = _installerCheckSeq;
      ShizukuApkInstaller()
          .setInstallerMode(
            ShizukuInstaller.modeForSetting(
              settingsProvider.shizukuInstallerMode,
            ),
          )
          .then((_) => ShizukuApkInstaller().checkPermission())
          .then((resCode) {
            if (_installerCheckSeq != seq) return;
            settingsProvider.installerMode =
                (resCode?.startsWith('granted') ?? false)
                ? InstallerMode.shizuku.name
                : InstallerMode.system.name;
            if (!context.mounted) return;
            final errorText = switch (resCode) {
              'services_not_found' => tr('shizukuBinderNotFound'),
              'old_shizuku' => tr('shizukuOld'),
              'old_android_with_adb' => tr('shizukuOldAndroidWithADB'),
              'denied' => tr('cancelled'),
              null => tr('unexpectedError'),
              _ => null,
            };
            if (errorText != null) {
              if (!mounted) return;
              showError(ObtainiumError(errorText), context);
            }
          })
          .catchError((e) {
            if (_installerCheckSeq != seq) return;
            settingsProvider.installerMode = InstallerMode.system.name;
            if (!mounted) return;
            showError(e, context);
          });
    } else if (mode == InstallerMode.root.name) {
      _installerCheckSeq++;
      final seq = _installerCheckSeq;
      RootInstaller(settingsProvider)
          .checkPermission()
          .then((rootGranted) {
            if (_installerCheckSeq != seq) return;
            settingsProvider.installerMode = rootGranted
                ? InstallerMode.root.name
                : InstallerMode.system.name;
            if (!mounted) return;
            if (!rootGranted) {
              showError(ObtainiumError(tr('rootNotGranted')), context);
            }
          })
          .catchError((e) {
            if (_installerCheckSeq != seq) return;
            settingsProvider.installerMode = InstallerMode.system.name;
            if (!mounted) return;
            showError(e, context);
          });
    } else {
      settingsProvider.installerMode = mode;
    }
  }

  Widget _caption(BuildContext context, String text) => CardTile(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
    child: Text(text, style: Theme.of(context).textTheme.labelSmall),
  );

  Widget _fieldTile(BuildContext context, Widget field) => ConnectedCard(
    color: Theme.of(context).colorScheme.surfaceContainerHighest,
    child: field,
  );

  Widget _settingsRow(
    BuildContext context, {
    required IconData icon,
    required String title,
    String? subtitle,
    required VoidCallback onTap,
  }) {
    final cs = Theme.of(context).colorScheme;
    return CardTile(
      padding: EdgeInsets.zero,
      child: TvFocusRing(
        borderRadius: AppRadii.small,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(AppRadii.small),
        ),
        child: ListTile(
          contentPadding: AppPaddings.rowHorizontal,
          leading: Icon(icon, color: cs.primary),
          title: Text(title),
          subtitle: subtitle == null ? null : Text(subtitle),
          trailing: Icon(Icons.chevron_right, color: cs.onSurfaceVariant),
          onTap: () {
            context.read<SettingsProvider>().selectionClick();
            onTap();
          },
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(AppRadii.small),
          ),
        ),
      ),
    );
  }

  /// The source-code, wiki and logs shortcuts shown under the settings menu.
  Widget _buildFooter(BuildContext context) => SliverToBoxAdapter(
    child: Column(
      children: [
        const Divider(height: 32),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            IconButton(
              onPressed: () {
                unawaited(
                  launchUrlString(
                    context.read<SettingsProvider>().sourceUrl,
                    mode: LaunchMode.externalApplication,
                  ),
                );
              },
              icon: const Icon(Icons.code),
              tooltip: tr('appSource'),
            ),
            IconButton(
              onPressed: () {
                unawaited(
                  launchUrlString(
                    'https://wiki.obtainium.imranr.dev/',
                    mode: LaunchMode.externalApplication,
                  ),
                );
              },
              icon: const Icon(Icons.help_outline_rounded),
              tooltip: tr('wiki'),
            ),
            IconButton(
              onPressed: () {
                unawaited(
                  AppLogger.getLogs().then((logs) {
                    if (!context.mounted) return;
                    if (logs.isEmpty) {
                      showMessage(ObtainiumError(tr('noLogs')), context);
                    } else {
                      NavHelper.pushLogsPage(context);
                    }
                  }),
                );
              },
              icon: const Icon(Icons.bug_report_outlined),
              tooltip: tr('appLogs'),
            ),
          ],
        ),
        SizedBox(height: MediaQuery.of(context).padding.bottom),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final SettingsProvider settingsProvider = context.watch<SettingsProvider>();
    final sourceProvider = context.read<SourceProvider>();
    final sdk = androidSdkInt ?? 0;

    final colorPicker = _ThemeColorPickerTile(
      showColorPickerDialog: showColorPickerDialog,
      handleColorPickerCancel: handleColorPickerCancel,
    );

    final sortDropdown = TvDropdownMenu<SortColumnSettings>(
      expandedInsets: EdgeInsets.zero,
      label: Text(tr('appSortBy')),
      initialSelection: settingsProvider.sortColumn,
      dropdownMenuEntries: [
        DropdownMenuEntry(
          value: SortColumnSettings.authorName,
          label: tr('authorName'),
        ),
        DropdownMenuEntry(
          value: SortColumnSettings.nameAuthor,
          label: tr('nameAuthor'),
        ),
        DropdownMenuEntry(
          value: SortColumnSettings.added,
          label: tr('asAdded'),
        ),
        DropdownMenuEntry(
          value: SortColumnSettings.releaseDate,
          label: tr('releaseDate'),
        ),
      ],
      onSelected: (value) {
        if (value != null) {
          settingsProvider.sortColumn = value;
        }
      },
    );

    final orderControl = CardTile(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(child: Text(tr('appSortOrder'))),
          const SizedBox(width: 12),
          SegmentedButton<SortOrderSettings>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                value: SortOrderSettings.ascending,
                icon: const Icon(Icons.arrow_upward_rounded),
                tooltip: tr('ascending'),
              ),
              ButtonSegment(
                value: SortOrderSettings.descending,
                icon: const Icon(Icons.arrow_downward_rounded),
                tooltip: tr('descending'),
              ),
            ],
            selected: {settingsProvider.sortOrder},
            onSelectionChanged: (selection) {
              settingsProvider.selectionClick();
              settingsProvider.sortOrder = selection.first;
            },
          ),
        ],
      ),
    );

    final allSourceConfigItems = sourceProvider.sources
        .expand((e) => e.sourceConfigSettingFormItems)
        .map((e) => e.clone())
        .toList();
    for (var item in allSourceConfigItems) {
      if (item is GeneratedFormSwitch) {
        item.value = settingsProvider.getSettingBool(item.key);
      } else {
        item.value = settingsProvider.getSettingString(item.key);
      }
    }
    final Widget? sourceSpecificForm = allSourceConfigItems.isEmpty
        ? null
        : GeneratedForm(
            tileMode: true,
            items: allSourceConfigItems.map((e) => [e]).toList(),
            onValueChanges: (values, valid, isBuilding) {
              if (valid && !isBuilding) {
                values.forEach((key, value) {
                  final formItem = allSourceConfigItems
                      .where((i) => i.key == key)
                      .firstOrNull;
                  if (formItem is GeneratedFormSwitch) {
                    settingsProvider.setSettingBool(key, value == true);
                  } else {
                    settingsProvider.setSettingString(key, value ?? '');
                  }
                });
              }
            },
          );

    final bool showBgSection =
        settingsProvider.updateInterval > 0 &&
        (sdk >= 30 || settingsProvider.useShizuku);

    List<Widget> childrenFor(SettingsSection section) {
      switch (section) {
        case SettingsSection.about:
          return _buildAppAboutSection(context);
        case SettingsSection.import:
          return const [ImportSection()];
        case SettingsSection.export:
          return const [ExportSection()];
        case SettingsSection.updates:
          return _buildUpdatesSection(context, showBgSection, sdk);
        case SettingsSection.updateHealth:
          // Opened as its own page from the menu, never as a section.
          return const [];
        case SettingsSection.repoApps:
          return _buildRepoAppsSection(context, settingsProvider);
        case SettingsSection.sourceSpecific:
          return sourceSpecificForm == null ? const [] : [sourceSpecificForm];
        case SettingsSection.appearance:
          return _buildAppearanceSection(
            context,
            colorPicker,
            sortDropdown,
            orderControl,
          );
        case SettingsSection.categories:
          return const [
            CardTile(
              padding: EdgeInsets.all(AppSpacings.md),
              child: CategoryManager(),
            ),
          ];
      }
    }

    final loading = settingsProvider.prefs == null;
    final section = widget.section;

    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      body: CustomScrollView(
        slivers: <Widget>[
          CustomAppBar(
            title: section == null ? tr('settings') : _sectionTitle(section),
          ),
          SliverPadding(
            padding: AppPaddings.page,
            sliver: SliverToBoxAdapter(
              child: loading
                  ? const Padding(
                      padding: EdgeInsets.symmetric(vertical: 48),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  : TvInitialFocus(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: AppSpacings.connectedGap,
                        children: section == null
                            ? _buildSectionMenu(
                                context,
                                hasSourceSpecific: sourceSpecificForm != null,
                              )
                            : shapeCardTiles(childrenFor(section)),
                      ),
                    ),
            ),
          ),
          // The source-code and logs shortcuts belong to the menu, not to an
          // individual section.
          if (section == null) _buildFooter(context),
        ],
      ),
    );
  }

  String _sectionTitle(SettingsSection section) => switch (section) {
    SettingsSection.about => tr('about'),
    SettingsSection.import => tr('obtainiumImport'),
    SettingsSection.export => tr('obtainiumExport'),
    SettingsSection.updates => tr('updates'),
    SettingsSection.updateHealth => tr('updateHealth'),
    SettingsSection.repoApps => tr('repoApps'),
    SettingsSection.sourceSpecific => tr('sourceSpecific'),
    SettingsSection.appearance => tr('appearance'),
    SettingsSection.categories => tr('categories'),
  };

  IconData _sectionIcon(SettingsSection section) => switch (section) {
    SettingsSection.about => Icons.info_outline,
    SettingsSection.import => Icons.download_outlined,
    SettingsSection.export => Icons.upload_outlined,
    SettingsSection.updates => Icons.update_outlined,
    SettingsSection.updateHealth => Icons.warning_amber_rounded,
    SettingsSection.repoApps => Icons.travel_explore_outlined,
    SettingsSection.sourceSpecific => Icons.source_outlined,
    SettingsSection.appearance => Icons.palette_outlined,
    SettingsSection.categories => Icons.category_outlined,
  };

  List<Widget> _buildSectionMenu(
    BuildContext context, {
    required bool hasSourceSpecific,
  }) {
    final sections =
        SettingsSection.values
            .where(
              (s) =>
                  s != SettingsSection.about &&
                  (s != SettingsSection.sourceSpecific || hasSourceSpecific),
            )
            .toList()
          // Alphabetical by the title actually shown, so the order follows the
          // active locale rather than the enum's declaration order.
          ..sort(
            (a, b) => _sectionTitle(
              a,
            ).toLowerCase().compareTo(_sectionTitle(b).toLowerCase()),
          );
    // Import and export are a pair, and sorting them by title splits them in
    // the wrong order (in English "Discoverium export" sorts ahead of
    // "Discoverium import"). Anchor the pair where export lands for the active
    // locale, with import leading it.
    sections.remove(SettingsSection.import);
    sections.insert(
      sections.indexOf(SettingsSection.export),
      SettingsSection.import,
    );
    // About is not a setting, so it sits after the rest rather than wherever
    // its translated title happens to sort.
    sections.add(SettingsSection.about);
    final settingsProvider = context.read<SettingsProvider>();
    final updateHealthAppCount = context
        .watch<AppsProvider>()
        .apps
        .values
        .map((e) => e.app)
        .where(
          (a) =>
              !isHiddenFromUpdateHealth(a, settingsProvider) &&
              hasUpdateHealthIssues(a, settingsProvider),
        )
        .length;
    return shapeCardTiles([
      for (final s in sections)
        ActionListTile(
          icon: _sectionIcon(s),
          label: _sectionTitle(s),
          subtitle:
              s == SettingsSection.updateHealth && updateHealthAppCount > 0
              ? plural('apps', updateHealthAppCount)
              : null,
          trailing: const Icon(Icons.chevron_right),
          onTap: () => s == SettingsSection.updateHealth
              ? NavHelper.pushUpdateHealthPage(context)
              : Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => SettingsPage(section: s)),
                ),
        ),
    ]);
  }

  /// This build's own identity: the package id the system knows it by, and its
  /// version. The id is worth showing because a fork ships several variants
  /// (`.debug`, `.fdroid`) that are otherwise indistinguishable in the UI, and
  /// it is the first thing needed when reporting a problem.
  List<Widget> _buildAppAboutSection(BuildContext context) {
    return [
      CardTile(
        child: FutureBuilder<PackageInfo?>(
          future: _ownPackageInfo(),
          builder: (context, snapshot) {
            final info = snapshot.data;
            final versionName = info?.versionName;
            final versionCode = info?.versionCode;
            final version = versionName == null
                ? null
                : versionCode == null
                ? versionName
                : '$versionName ($versionCode)';
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(tr('internalName')),
                  subtitle: Text(info?.packageName ?? obtainiumId),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(tr('version')),
                  subtitle: Text(version ?? kPackageVersion),
                ),
              ],
            );
          },
        ),
      ),
    ];
  }

  /// The [PackageInfo] of whichever variant of this app is running.
  ///
  /// The app cannot ask the platform for its own id through the plugins it
  /// has, so it reads the id out of its own data directory, which is
  /// `/data/user/<n>/<id>/...`. That is the only thing that tells the variants
  /// apart when more than one of them is installed side by side; probing the
  /// ids in order would answer with whichever happens to be installed first.
  /// Probing is still the fallback, for when the path does not name any of
  /// them.
  Future<PackageInfo?> _ownPackageInfo() async {
    if (_cachedOwnPackageInfo != null) return _cachedOwnPackageInfo;
    const candidates = [
      obtainiumId,
      '$obtainiumId.debug',
      '$obtainiumId.fdroid',
    ];
    final ordered = <String>[];
    try {
      final segments = (await getApplicationDocumentsDirectory()).path.split(
        '/',
      );
      ordered.addAll(candidates.where(segments.contains));
    } catch (e) {
      AppLogger.warn('Could not read the app data directory: ${e.toString()}');
    }
    ordered.addAll(candidates.where((id) => !ordered.contains(id)));
    for (final id in ordered) {
      final info = await getInstalledInfo(id);
      if (info != null) {
        _cachedOwnPackageInfo = info;
        return info;
      }
    }
    return null;
  }

  /// Controls for the curated app repo that backs the Search view.
  List<Widget> _buildRepoAppsSection(
    BuildContext context,
    SettingsProvider settingsProvider,
  ) {
    return [
      CardTile(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
        child: DropdownButtonFormField<String>(
          decoration: InputDecoration(labelText: tr('discoveriumBranch')),
          initialValue: settingsProvider.discoveriumBranch,
          items: const [
            DropdownMenuItem(value: 'main', child: Text('main')),
            DropdownMenuItem(value: 'test', child: Text('test')),
          ],
          onChanged: (value) {
            if (value == null) return;
            settingsProvider.discoveriumBranch = value;
            // The cached repo belongs to the previous branch.
            DiscoveriumRepo.invalidate();
          },
        ),
      ),
      ToggleTile(
        label: tr('allowUnverifiedApps'),
        value: settingsProvider.allowUnverifiedApps,
        onChanged: (value) => settingsProvider.allowUnverifiedApps = value,
      ),
      ToggleTile(
        label: tr('allowCommercialApps'),
        value: settingsProvider.allowCommercialApps,
        onChanged: (value) => settingsProvider.allowCommercialApps = value,
      ),
      _fieldTile(
        context,
        TvDropdownMenu<TvAppsMode>(
          expandedInsets: EdgeInsets.zero,
          label: Text(tr('showTvApps')),
          initialSelection: settingsProvider.showTvApps,
          dropdownMenuEntries: [
            DropdownMenuEntry(value: TvAppsMode.off, label: tr('off')),
            DropdownMenuEntry(value: TvAppsMode.on, label: tr('on')),
            DropdownMenuEntry(value: TvAppsMode.tvOnly, label: tr('tvOnly')),
          ],
          onSelected: (value) {
            if (value != null) {
              settingsProvider.showTvApps = value;
            }
          },
        ),
      ),
    ];
  }

  List<Widget> _buildUpdatesSection(
    BuildContext context,
    bool showBgSection,
    int sdk,
  ) {
    final settingsProvider = context.read<SettingsProvider>();
    final certStoreBlocked = settingsProvider.memoryDclRestricted;
    final certStoreEnabled =
        settingsProvider.useAndroidCertStore && !certStoreBlocked;
    return [
      SectionHeader(tr('backgroundChecks'), padding: _settingsSectionPadding),
      _fieldTile(
        context,
        TvDropdownMenu<int>(
          expandedInsets: EdgeInsets.zero,
          label: Text(tr('bgUpdateCheckInterval')),
          initialSelection: settingsProvider.updateInterval,
          dropdownMenuEntries: [
            for (final minutes in updateIntervalOptions)
              DropdownMenuEntry(
                value: minutes,
                label: updateIntervalLabel(minutes),
              ),
          ],
          onSelected: (value) {
            if (value != null) {
              settingsProvider.updateInterval = value;
            }
          },
        ),
      ),
      if (showBgSection) ...[
        ToggleTile(
          label: tr('enableBackgroundUpdates'),
          value: settingsProvider.enableBackgroundUpdates,
          onChanged: (value) =>
              settingsProvider.enableBackgroundUpdates = value,
          helpWidgets: [
            Text(tr('backgroundUpdateReqsExplanation')),
            const SizedBox(height: AppSpacings.elementGap),
            Text(tr('backgroundUpdateLimitsExplanation')),
          ],
        ),
        // The guards limit background checks as well as installs, so they
        // apply whether or not background updates are on.
        _fieldTile(
          context,
          TvDropdownMenu<BgGuardMode>(
            expandedInsets: EdgeInsets.zero,
            label: Text(tr('whenNotOnWiFi')),
            initialSelection: settingsProvider.bgGuardOnWiFi,
            dropdownMenuEntries: [
              DropdownMenuEntry(
                value: BgGuardMode.nothing,
                label: tr('bgGuardNothing'),
              ),
              DropdownMenuEntry(
                value: BgGuardMode.checksOnly,
                label: tr('bgGuardChecksOnly'),
              ),
              DropdownMenuEntry(
                value: BgGuardMode.checksAndUpdates,
                label: tr('bgGuardChecksAndUpdates'),
              ),
            ],
            onSelected: (value) {
              if (value != null) settingsProvider.bgGuardOnWiFi = value;
            },
          ),
        ),
        _fieldTile(
          context,
          TvDropdownMenu<BgGuardMode>(
            expandedInsets: EdgeInsets.zero,
            label: Text(tr('whenNotCharging')),
            initialSelection: settingsProvider.bgGuardWhileCharging,
            dropdownMenuEntries: [
              DropdownMenuEntry(
                value: BgGuardMode.nothing,
                label: tr('bgGuardNothing'),
              ),
              DropdownMenuEntry(
                value: BgGuardMode.checksOnly,
                label: tr('bgGuardChecksOnly'),
              ),
              DropdownMenuEntry(
                value: BgGuardMode.checksAndUpdates,
                label: tr('bgGuardChecksAndUpdates'),
              ),
            ],
            onSelected: (value) {
              if (value != null) {
                settingsProvider.bgGuardWhileCharging = value;
              }
            },
          ),
        ),
        if (settingsProvider.enableBackgroundUpdates)
          ToggleTile(
            label: tr('bgUpdatesWhileLockedOnly'),
            value: settingsProvider.bgUpdatesWhileLockedOnly,
            onChanged: (value) =>
                settingsProvider.bgUpdatesWhileLockedOnly = value,
            helpWidgets: [Text(tr('bgUpdatesWhileLockedOnlyExplanation'))],
          ),
        if (settingsProvider.enableBackgroundUpdates)
          CardTile(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.tonal(
                onPressed: _isRunningBgCheck ? null : _triggerManualBgCheck,
                child: _isRunningBgCheck
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(tr('runBgCheckNow')),
              ),
            ),
          ),
      ],
      SectionHeader(tr('updateChecks'), padding: _settingsSectionPadding),
      _settingsRow(
        context,
        icon: Icons.verified_user_outlined,
        title: tr('certificatePinning'),
        subtitle: tr(
          settingsProvider.enableCertificatePinning ? 'enabled' : 'disabled',
        ),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(
            traversalEdgeBehavior: traversalEdgeBehaviorFor(context),
            builder: (_) => const CertificatePinningPage(),
          ),
        ),
      ),
      ToggleTile(
        label: tr('androidCertStore'),
        value: certStoreEnabled,
        onChanged: certStoreBlocked
            ? null
            : (value) => settingsProvider.useAndroidCertStore = value,
        subtitle: Text(
          tr(
            certStoreBlocked
                ? 'androidCertStoreUnavailable'
                : certStoreEnabled
                ? 'enabled'
                : 'disabled',
          ),
        ),
        helpWidgets: [
          Text(tr('androidCertStoreHelp')),
          if (certStoreBlocked) ...[
            const SizedBox(height: AppSpacings.elementGap),
            Text(tr('androidCertStoreUnavailableHelp')),
            TextButton(
              onPressed: () => unawaited(openAppSettings()),
              child: Text(tr('openAppSettings')),
            ),
          ],
        ],
      ),
      ToggleTile(
        label: tr('checkOnStart'),
        value: settingsProvider.checkOnStart,
        onChanged: (value) => settingsProvider.checkOnStart = value,
      ),
      if (!settingsProvider.isTV)
        ToggleTile(
          label: tr('useRefreshButton'),
          value: settingsProvider.useRefreshButton,
          onChanged: (value) => settingsProvider.useRefreshButton = value,
        ),
      ToggleTile(
        label: tr('checkUpdateOnDetailPage'),
        value: settingsProvider.checkUpdateOnDetailPage,
        onChanged: (value) => settingsProvider.checkUpdateOnDetailPage = value,
      ),
      ToggleTile(
        label: tr('allowAddingAppsWithoutCheck'),
        value: settingsProvider.allowAddingAppsWithoutCheck,
        onChanged: (value) =>
            settingsProvider.allowAddingAppsWithoutCheck = value,
        helpWidgets: [Text(tr('allowAddingAppsWithoutCheckHelp'))],
      ),
      ToggleTile(
        label: tr('onlyCheckInstalledOrTrackOnlyApps'),
        value: settingsProvider.onlyCheckInstalledOrTrackOnlyApps,
        onChanged: (value) =>
            settingsProvider.onlyCheckInstalledOrTrackOnlyApps = value,
      ),
      ToggleTile(
        label: tr('checkSystemDisabledApps'),
        value: settingsProvider.checkSystemDisabledApps,
        onChanged: (value) => settingsProvider.checkSystemDisabledApps = value,
        helpWidgets: [Text(tr('checkSystemDisabledAppsHelp'))],
      ),
      SectionHeader(
        tr('filteringAndVersions'),
        padding: _settingsSectionPadding,
      ),
      GeneratedForm(
        tileMode: true,
        joinedTiles: false,
        items: [
          [
            GeneratedFormTextField(
              'globalApkFilterRegEx',
              label: tr('globalApkFilterRegEx'),
              required: false,
              additionalValidators: [regExValidator],
            )..value = settingsProvider.globalApkFilterRegEx,
          ],
          [
            GeneratedFormTextField(
              'globalVersionExtractionRegEx',
              label: tr('globalVersionExtractionRegEx'),
              required: false,
              additionalValidators: [regExValidator],
            )..value = settingsProvider.globalVersionExtractionRegEx,
          ],
          [
            GeneratedFormTextField(
              'globalMatchGroupToUse',
              label: tr(
                'matchGroupToUseForX',
                args: [tr('globalVersionExtractionRegEx')],
              ),
              required: false,
              hint: '\$0',
            )..value = settingsProvider.globalMatchGroupToUse,
          ],
        ],
        onValueChanges: (values, valid, isBuilding) {
          if (valid && !isBuilding) {
            settingsProvider.globalApkFilterRegEx =
                values['globalApkFilterRegEx'];
            settingsProvider.globalVersionExtractionRegEx =
                values['globalVersionExtractionRegEx'];
            settingsProvider.globalMatchGroupToUse =
                values['globalMatchGroupToUse'];
          }
        },
      ),
      ToggleTile(
        label: tr('removeOnExternalUninstall'),
        value: settingsProvider.removeOnExternalUninstall,
        onChanged: (value) =>
            settingsProvider.removeOnExternalUninstall = value,
      ),
      ToggleTile(
        label: tr('includePrereleasesByDefault'),
        value: settingsProvider.includePrereleasesByDefault,
        onChanged: (value) =>
            settingsProvider.includePrereleasesByDefault = value,
      ),
      ToggleTile(
        label: tr('showAppDowngradeError'),
        value: settingsProvider.showAppDowngradeError,
        onChanged: (value) => settingsProvider.showAppDowngradeError = value,
      ),
      ToggleTile(
        label: tr('hideDowngrades'),
        value: settingsProvider.hideDowngrades,
        onChanged: (value) => settingsProvider.hideDowngrades = value,
      ),
      ToggleTile(
        label: tr('skipBulkUpdateConfirmation'),
        value: settingsProvider.skipBulkUpdateConfirmation,
        onChanged: (value) =>
            settingsProvider.skipBulkUpdateConfirmation = value,
      ),
      _fieldTile(
        context,
        TvDropdownMenu<int>(
          expandedInsets: EdgeInsets.zero,
          label: Text(tr('minimumUpdateAge')),
          initialSelection: settingsProvider.minimumUpdateAgeHours,
          dropdownMenuEntries: [
            for (final hours in minimumUpdateAgeHourOptions)
              DropdownMenuEntry(
                value: hours,
                label: minimumUpdateAgeLabel(hours),
              ),
          ],
          onSelected: (value) {
            if (value != null) {
              settingsProvider.minimumUpdateAgeHours = value;
            }
          },
        ),
      ),
      SectionHeader(tr('installation'), padding: _settingsSectionPadding),
      ToggleTile(
        label: tr('parallelDownloads'),
        value: settingsProvider.parallelDownloads,
        onChanged: (value) => settingsProvider.parallelDownloads = value,
      ),
      ToggleTile(
        label: tr('verifySigningCertHashes'),
        value: settingsProvider.verifySigningCertHashes,
        onChanged: (value) => settingsProvider.verifySigningCertHashes = value,
        helpWidgets: [Text(tr('verifySigningCertHashesHelp'))],
      ),
      _fieldTile(
        context,
        TvDropdownMenu<String>(
          expandedInsets: EdgeInsets.zero,
          label: Text(tr('installMethod')),
          initialSelection: settingsProvider.installerMode,
          dropdownMenuEntries: [
            DropdownMenuEntry(
              value: InstallerMode.system.name,
              label: tr('installMethodSystem'),
            ),
            DropdownMenuEntry(
              value: InstallerMode.shizuku.name,
              label: tr('installMethodShizuku'),
            ),
            DropdownMenuEntry(
              value: InstallerMode.external.name,
              label: tr('installMethodExternal'),
            ),
            DropdownMenuEntry(
              value: InstallerMode.root.name,
              label: tr('installMethodRoot'),
            ),
          ],
          onSelected: (value) {
            if (value != null) {
              handleInstallerModeChange(
                settingsProvider,
                value,
                _installerCheckSeq,
              );
            }
          },
        ),
      ),
      if (settingsProvider.installerMode == InstallerMode.shizuku.name)
        _fieldTile(
          context,
          TvDropdownMenu<String>(
            expandedInsets: EdgeInsets.zero,
            label: Text(tr('shizukuBackend')),
            initialSelection: settingsProvider.shizukuInstallerMode,
            dropdownMenuEntries: [
              DropdownMenuEntry(value: 'auto', label: tr('shizukuBackendAuto')),
              DropdownMenuEntry(
                value: 'shizuku',
                label: tr('shizukuBackendShizuku'),
              ),
              DropdownMenuEntry(
                value: 'dhizuku',
                label: tr('shizukuBackendDhizuku'),
              ),
            ],
            onSelected: (value) {
              if (value != null) {
                settingsProvider.shizukuInstallerMode = value;
                settingsProvider.selectionClick();
              }
            },
          ),
        ),
      if (settingsProvider.installerMode == InstallerMode.shizuku.name ||
          settingsProvider.installerMode == InstallerMode.root.name)
        ToggleTile(
          label: tr('shizukuPretendToBeGooglePlay'),
          value: settingsProvider.shizukuPretendToBeGooglePlay,
          onChanged: (value) =>
              settingsProvider.shizukuPretendToBeGooglePlay = value,
        ),
      if (settingsProvider.installerMode == InstallerMode.external.name)
        const CardTile(child: _ExternalInstallerTile()),
      _fieldTile(
        context,
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TvDropdownMenu<VerificationShareMode>(
              expandedInsets: EdgeInsets.zero,
              label: Text(tr('shareForVerification')),
              initialSelection: settingsProvider.verificationShareMode,
              dropdownMenuEntries: [
                DropdownMenuEntry(
                  value: VerificationShareMode.verifiedApps,
                  label: tr('shareForVerificationVerifiedApps'),
                ),
                DropdownMenuEntry(
                  value: VerificationShareMode.anyApp,
                  label: tr('shareForVerificationAnyApp'),
                ),
                DropdownMenuEntry(
                  value: VerificationShareMode.none,
                  label: tr('none'),
                ),
              ],
              onSelected: (value) {
                if (value != null) {
                  settingsProvider.verificationShareMode = value;
                }
              },
            ),
            Padding(
              padding: AppPaddings.rowHorizontal.copyWith(
                top: AppSpacings.xs,
                bottom: AppSpacings.sm,
              ),
              child: LinkText(
                text: tr('about'),
                url: 'https://github.com/privacyguides/verified-apps-android',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ],
        ),
      ),
    ];
  }

  List<Widget> _buildAppearanceSection(
    BuildContext context,
    Widget colorPicker,
    Widget sortDropdown,
    Widget orderControl,
  ) {
    final settingsProvider = context.read<SettingsProvider>();
    final sdk = androidSdkInt ?? 0;
    return [
      SectionHeader(tr('theme'), padding: _settingsSectionPadding),
      CardTile(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(child: Text(tr('themeMode'))),
            const SizedBox(width: 12),
            SegmentedButton<ThemeSettings>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: ThemeSettings.system,
                  icon: const Icon(Icons.brightness_auto_outlined),
                  tooltip: tr('followSystem'),
                ),
                ButtonSegment(
                  value: ThemeSettings.light,
                  icon: const Icon(Icons.light_mode_outlined),
                  tooltip: tr('light'),
                ),
                ButtonSegment(
                  value: ThemeSettings.dark,
                  icon: const Icon(Icons.dark_mode_outlined),
                  tooltip: tr('dark'),
                ),
              ],
              selected: {settingsProvider.theme},
              onSelectionChanged: (selection) {
                settingsProvider.selectionClick();
                settingsProvider.theme = selection.first;
              },
            ),
          ],
        ),
      ),
      if (settingsProvider.theme == ThemeSettings.system &&
          (androidSdkInt ?? 30) < 29)
        _caption(context, tr('followSystemThemeExplanation')),
      if (settingsProvider.theme != ThemeSettings.light)
        ToggleTile(
          label: tr('useBlackTheme'),
          value: settingsProvider.useBlackTheme,
          onChanged: (value) => settingsProvider.useBlackTheme = value,
        ),
      _fieldTile(context, const _ColourSchemeDropdown()),
      if (settingsProvider.colourSchemeMode != ColourSchemeMode.materialYou &&
          settingsProvider.colourSchemeMode != ColourSchemeMode.monochrome)
        colorPicker,
      SectionHeader(tr('appListSection'), padding: _settingsSectionPadding),
      _fieldTile(context, sortDropdown),
      orderControl,
      _fieldTile(
        context,
        TvDropdownMenu<AppListDensity>(
          expandedInsets: EdgeInsets.zero,
          label: Text(tr('appListDensity')),
          initialSelection: settingsProvider.appListDensity,
          dropdownMenuEntries: [
            DropdownMenuEntry(
              value: AppListDensity.standard,
              label: tr('appListDensityStandard'),
            ),
            DropdownMenuEntry(
              value: AppListDensity.compact,
              label: tr('appListDensityCompact'),
            ),
            DropdownMenuEntry(
              value: AppListDensity.dense,
              label: tr('appListDensityDense'),
            ),
          ],
          onSelected: (value) {
            if (value != null) {
              settingsProvider.appListDensity = value;
            }
          },
        ),
      ),
      SectionHeader(tr('languageAndText'), padding: _settingsSectionPadding),
      _fieldTile(context, const _LocaleDropdown()),
      if (sdk >= 29)
        _fieldTile(
          context,
          TvDropdownMenu<AppFont>(
            expandedInsets: EdgeInsets.zero,
            label: Text(tr('appFont')),
            initialSelection: settingsProvider.appFont,
            dropdownMenuEntries: [
              DropdownMenuEntry(
                value: AppFont.montserrat,
                label: tr('fontMontserrat'),
              ),
              DropdownMenuEntry(
                value: AppFont.detectedSystem,
                label: tr('fontDetectedSystem'),
              ),
              DropdownMenuEntry(
                value: AppFont.flutterDefault,
                label: tr('fontFlutterDefault'),
              ),
            ],
            onSelected: (font) {
              if (font == null) return;
              if (font == AppFont.detectedSystem) {
                NativeFeatures.loadSystemFont()
                    .then((_) {
                      settingsProvider.appFont = font;
                    })
                    .catchError((e) {
                      if (!context.mounted) return;
                      showError(
                        ObtainiumError('${tr('unexpectedError')}: $e'),
                        context,
                      );
                    });
              } else {
                settingsProvider.appFont = font;
              }
            },
          ),
        ),
      SectionHeader(tr('appBehavior'), padding: _settingsSectionPadding),
      ToggleTile(
        label: tr('showWebInAppView'),
        value: settingsProvider.showAppWebpage,
        onChanged: (value) => settingsProvider.showAppWebpage = value,
      ),
      ToggleTile(
        label: tr('pinUpdates'),
        value: settingsProvider.pinUpdates,
        onChanged: (value) => settingsProvider.pinUpdates = value,
      ),
      ToggleTile(
        label: tr('moveNonInstalledAppsToBottom'),
        value: settingsProvider.buryNonInstalled,
        onChanged: (value) => settingsProvider.buryNonInstalled = value,
      ),
      _fieldTile(
        context,
        TvDropdownMenu<String>(
          expandedInsets: EdgeInsets.zero,
          label: Text(tr('groupBy')),
          initialSelection: settingsProvider.groupBy,
          dropdownMenuEntries: [
            DropdownMenuEntry(value: GroupByMode.none.name, label: tr('none')),
            DropdownMenuEntry(
              value: GroupByMode.category.name,
              label: tr('category'),
            ),
            DropdownMenuEntry(
              value: GroupByMode.source.name,
              label: tr('source'),
            ),
          ],
          onSelected: (value) {
            if (value != null) {
              settingsProvider.groupBy = value;
            }
          },
        ),
      ),
      ToggleTile(
        label: tr('dontShowTrackOnlyWarnings'),
        value: settingsProvider.hideTrackOnlyWarning,
        onChanged: (value) => settingsProvider.hideTrackOnlyWarning = value,
      ),
      ToggleTile(
        label: tr('collapseGroupsOnStartup'),
        value: settingsProvider.collapseGroupsOnStartup,
        onChanged: (value) => settingsProvider.collapseGroupsOnStartup = value,
      ),
      ToggleTile(
        label: tr('dontShowAPKOriginWarnings'),
        value: settingsProvider.hideAPKOriginWarning,
        onChanged: (value) => settingsProvider.hideAPKOriginWarning = value,
      ),
      ToggleTile(
        label: tr('highlightTouchTargets'),
        value: settingsProvider.highlightTouchTargets,
        onChanged: (value) => settingsProvider.highlightTouchTargets = value,
      ),
      ToggleTile(
        label: tr('disableSwipeActions'),
        value: settingsProvider.disableSwipeActions,
        onChanged: (value) => settingsProvider.disableSwipeActions = value,
      ),
      ToggleTile(
        label: tr('alwaysUsePhoneLayout'),
        value: settingsProvider.alwaysUsePhoneLayout,
        onChanged: (value) => settingsProvider.alwaysUsePhoneLayout = value,
      ),
      _fieldTile(
        context,
        TvDropdownMenu<ActionBannerMode>(
          expandedInsets: EdgeInsets.zero,
          label: Text(tr('actionBanner')),
          initialSelection: settingsProvider.actionBannerMode,
          dropdownMenuEntries: [
            DropdownMenuEntry(value: ActionBannerMode.all, label: tr('all')),
            DropdownMenuEntry(
              value: ActionBannerMode.updatesOnly,
              label: tr('updates'),
            ),
            DropdownMenuEntry(value: ActionBannerMode.none, label: tr('none')),
          ],
          onSelected: (value) {
            if (value != null) {
              settingsProvider.actionBannerMode = value;
            }
          },
        ),
      ),
      ToggleTile(
        label: tr('tactileFeedbackEnabled'),
        value: settingsProvider.tactileFeedbackEnabled,
        onChanged: (value) => settingsProvider.tactileFeedbackEnabled = value,
      ),
      ToggleTile(
        label: tr('removeDialogRemoveEntryDefault'),
        value: settingsProvider.removeDialogRemoveEntryDefault,
        onChanged: (value) =>
            settingsProvider.removeDialogRemoveEntryDefault = value,
      ),
      ToggleTile(
        label: tr('removeDialogUninstallDefault'),
        value: settingsProvider.removeDialogUninstallDefault,
        onChanged: (value) =>
            settingsProvider.removeDialogUninstallDefault = value,
      ),
    ];
  }
}

extension on Color {
  ColorSwatch<Object> toSwatch() => ColorTools.createPrimarySwatch(this);
}

class _ExternalInstallerTile extends StatefulWidget {
  const _ExternalInstallerTile();

  @override
  State<_ExternalInstallerTile> createState() => _ExternalInstallerTileState();
}

class _ExternalInstallerTileState extends State<_ExternalInstallerTile> {
  Future<List<InstallerTarget>>? _targetsFuture;

  @override
  void initState() {
    super.initState();
    _targetsFuture = ExternalInstallerBridge.instance.listTargets();
  }

  InstallerTarget? _findCurrent(
    List<InstallerTarget> targets,
    String? pkg,
    String? activity,
  ) {
    if (pkg == null) return null;
    for (final target in targets) {
      if (target.package == pkg && target.activity == activity) return target;
    }
    return null;
  }

  Widget _targetIcon(InstallerTarget? target, {double size = 40}) {
    final icon = target?.icon;
    if (icon != null && icon.isNotEmpty) {
      return Image.memory(icon, width: size, height: size);
    }
    return Icon(Icons.extension_outlined, size: size);
  }

  Future<void> _choose(
    List<InstallerTarget> targets,
    SettingsProvider settingsProvider,
  ) async {
    if (targets.isEmpty) return;
    final grouped = <String, List<InstallerTarget>>{};
    for (final t in targets) {
      grouped.putIfAbsent(t.package, () => []).add(t);
    }
    // Deduplicate intents with identical activity names
    for (final entry in grouped.entries) {
      final seen = <String>{};
      entry.value.removeWhere((t) => !seen.add(t.activity));
    }
    grouped.removeWhere((_, v) => v.isEmpty);
    int expandedIndex = -1;
    final entries = grouped.entries.toList();
    final picked = await showDialog<InstallerTarget>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          scrollable: true,
          title: Text(tr('chooseExternalInstaller')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: AppSpacings.elementGap,
            children: [
              for (var i = 0; i < entries.length; i++)
                ConnectedCard(
                  isFirst: true,
                  isLast: true,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ListTile(
                        onTap: () {
                          final entry = entries[i];
                          if (entry.value.length == 1) {
                            Navigator.of(ctx).pop(entry.value.first);
                          } else {
                            setDialogState(() {
                              expandedIndex = expandedIndex == i ? -1 : i;
                            });
                          }
                        },
                        shape: RoundedSuperellipseBorder(
                          borderRadius: BorderRadius.circular(
                            connectedTileBigRadius,
                          ),
                        ),
                        leading: _targetIcon(entries[i].value.first, size: 36),
                        title: Text(
                          entries[i].value.first.label,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        trailing: entries[i].value.length > 1
                            ? AnimatedRotation(
                                turns: expandedIndex == i ? 0.5 : 0,
                                duration: ExpressiveMotion.short,
                                child: const Icon(Icons.expand_more),
                              )
                            : null,
                      ),
                      if (expandedIndex == i)
                        ...entries[i].value.map(
                          (target) => ListTile(
                            onTap: () => Navigator.of(ctx).pop(target),
                            shape: RoundedSuperellipseBorder(
                              borderRadius: BorderRadius.circular(
                                connectedTileBigRadius,
                              ),
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 2,
                            ),
                            minTileHeight: 36,
                            visualDensity: VisualDensity.compact,
                            title: Text(
                              _shortActivityName(target, entries[i].value),
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked == null) return;
    settingsProvider.externalInstallerPackage = picked.package;
    settingsProvider.externalInstallerComponent = picked.activity;
    if (mounted) setState(() {});
  }

  String _shortActivityName(
    InstallerTarget target,
    List<InstallerTarget> siblings,
  ) {
    final short = target.activity.split('.').last;
    final duplicates = siblings.where(
      (s) => s.activity.split('.').last == short && s != target,
    );
    if (duplicates.isNotEmpty) {
      return target.activity;
    }
    return short;
  }

  @override
  Widget build(BuildContext context) {
    final settingsProvider = context.read<SettingsProvider>();
    final extPkg = context.select<SettingsProvider, String?>(
      (p) => p.externalInstallerPackage,
    );
    final extComp = context.select<SettingsProvider, String?>(
      (p) => p.externalInstallerComponent,
    );
    return FutureBuilder<List<InstallerTarget>>(
      future: _targetsFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const ListTile(
            contentPadding: EdgeInsets.symmetric(horizontal: 8),
            leading: SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(),
            ),
          );
        }
        final targets = snapshot.data ?? const <InstallerTarget>[];
        final current = _findCurrent(targets, extPkg, extComp);
        final intentCount = targets
            .where((t) => t.package == current?.package)
            .map((t) => t.activity)
            .toSet()
            .length;
        final subtitle = current != null
            ? intentCount > 1
                  ? '${current.label} · ${current.activity.split('.').last}'
                  : current.label
            : extPkg ?? tr('externalInstallerUnset');
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 8),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(connectedTileBigRadius),
          ),
          leading: _targetIcon(current),
          title: Text(tr('chooseExternalInstaller')),
          subtitle: Text(subtitle),
          trailing: const Icon(Icons.arrow_drop_down),
          onTap: () => _choose(targets, settingsProvider),
        );
      },
    );
  }
}

String _themeColourLabel(Color color) {
  final code = ColorTools.materialNameAndCode(color);
  return code.startsWith('(')
      ? '${ColorTools.nameThatColor(color)} $code'
      : code;
}

class _ThemeColorPickerTile extends StatelessWidget {
  final Future<bool> Function(SettingsProvider, ColorSwatch<Object>)
  showColorPickerDialog;
  final void Function(Color, SettingsProvider) handleColorPickerCancel;

  const _ThemeColorPickerTile({
    required this.showColorPickerDialog,
    required this.handleColorPickerCancel,
  });

  @override
  Widget build(BuildContext context) {
    final settingsProvider = context.read<SettingsProvider>();
    final themeColor = context.select<SettingsProvider, Color>(
      (p) => p.themeColor,
    );
    return CardTile(
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(connectedTileBigRadius),
        ),
        title: Text(
          tr('selectX', args: [lowerCaseUnlessLang(tr('colour'), 'de')]),
        ),
        subtitle: Text(_themeColourLabel(themeColor)),
        trailing: TvFocusRing(
          borderRadius: 20,
          shape: const CircleBorder(),
          child: ColorIndicator(
            width: 40,
            height: 40,
            borderRadius: 20,
            color: themeColor,
            onSelectFocus: false,
            onSelect: () async {
              final Color colorBeforeDialog = themeColor;
              if (!(await showColorPickerDialog(
                settingsProvider,
                obtainiumThemeColor.toSwatch(),
              ))) {
                handleColorPickerCancel(colorBeforeDialog, settingsProvider);
              }
            },
          ),
        ),
      ),
    );
  }
}

class _LocaleDropdown extends StatelessWidget {
  const _LocaleDropdown();

  @override
  Widget build(BuildContext context) {
    final settingsProvider = context.read<SettingsProvider>();
    final forcedLocale = context.select<SettingsProvider, Locale?>(
      (p) => p.forcedLocale,
    );
    return TvDropdownMenu<Locale?>(
      expandedInsets: EdgeInsets.zero,
      label: Text(tr('language')),
      initialSelection: forcedLocale,
      dropdownMenuEntries: [
        DropdownMenuEntry<Locale?>(value: null, label: tr('followSystem')),
        ...supportedLocales.map(
          (e) => DropdownMenuEntry<Locale?>(value: e.key, label: e.value),
        ),
      ],
      onSelected: (value) {
        settingsProvider.forcedLocale = value;
        if (value != null) {
          context.setLocale(value);
        } else {
          settingsProvider.resetLocaleSafe(context);
        }
      },
    );
  }
}

class _ColourSchemeDropdown extends StatelessWidget {
  const _ColourSchemeDropdown();

  @override
  Widget build(BuildContext context) {
    // tr() registers no dependency and a const widget is not rebuilt with its
    // parent, so depend on the locale to be relabelled by a language switch.
    context.locale;
    final colourSchemeMode = context.select<SettingsProvider, ColourSchemeMode>(
      (p) => p.colourSchemeMode,
    );
    final settingsProvider = context.read<SettingsProvider>();
    return TvDropdownMenu<ColourSchemeMode>(
      expandedInsets: EdgeInsets.zero,
      label: Text(tr('colourScheme')),
      initialSelection: colourSchemeMode,
      dropdownMenuEntries: [
        DropdownMenuEntry(
          value: ColourSchemeMode.standard,
          label: tr('standard'),
        ),
        DropdownMenuEntry(
          value: ColourSchemeMode.vibrant,
          label: tr('vibrant'),
        ),
        DropdownMenuEntry(
          value: ColourSchemeMode.expressive,
          label: tr('expressive'),
        ),
        DropdownMenuEntry(
          value: ColourSchemeMode.materialYou,
          label: tr('useMaterialYou'),
        ),
        DropdownMenuEntry(
          value: ColourSchemeMode.monochrome,
          label: tr('monochrome'),
        ),
      ],
      onSelected: (value) {
        if (value != null) {
          settingsProvider.colourSchemeMode = value;
        }
      },
    );
  }
}
