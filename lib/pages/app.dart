import 'dart:async';

import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/app_sources/github.dart';
import 'package:obtainium/components/app_list_tile.dart';
import 'package:obtainium/components/app_markdown.dart';
import 'package:obtainium/components/category_editor.dart';
import 'package:obtainium/components/qr_code_image.dart';
import 'package:obtainium/pages/app_additional_options.dart';
import 'package:obtainium/components/ui_widgets.dart';
import 'package:obtainium/components/app_detail_widgets.dart';
import 'package:obtainium/components/auto_disabled_setting_notice.dart';
import 'package:obtainium/theme.dart';
import 'package:obtainium/models/version_plan.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/utils/format_utils.dart';
import 'package:obtainium/providers/notifications_provider.dart';
import 'package:obtainium/core/logging/app_logger.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/providers/web_view_theme_bridge.dart';
import 'package:obtainium/utils/update_health.dart';
import 'package:obtainium/utils/locale_utils.dart';
import 'package:obtainium/main.dart';
import 'package:obtainium/utils/nav_helper.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher_string.dart';

/// Whether opening the detail page should resolve the selected APK's size.
///
/// The probe makes network requests, so it must follow the same
/// "check for updates on opening an app detail page" setting as the update
/// check itself.
bool shouldProbeDownloadSize({
  required bool checkUpdateOnDetailPage,
  required bool hasDownload,
  required bool updating,
  required bool areDownloadsRunning,
}) =>
    checkUpdateOnDetailPage &&
    !hasDownload &&
    !updating &&
    !areDownloadsRunning;

class AppPage extends StatefulWidget {
  const AppPage({
    super.key,
    required this.appId,
    this.showOppositeOfPreferredView = false,
    this.onClose,
  });

  final String appId;
  final bool showOppositeOfPreferredView;

  /// When provided, the page is being shown embedded in a detail pane (two-pane
  /// layout); "back" and post-action dismissals clear the pane via this instead
  /// of popping a route.
  final VoidCallback? onClose;

  @override
  State<AppPage> createState() => _AppPageState();
}

class _AppPageState extends State<AppPage> {
  late final AppsProvider appsProvider;
  late final SettingsProvider settingsProvider;
  late String appId;
  bool _initialized = false;

  late final SourceProvider _sourceProvider;
  WebViewController? webViewController;
  bool webViewLoaded = false;
  bool _webViewReady = false;
  bool get webViewReady => _webViewReady;
  String? _webViewError;
  final WebViewThemeTracker _webViewTheme = WebViewThemeTracker();
  bool _pendingAppIdChange = false;
  AppInMemory? prevApp;
  bool updating = false;

  int? _appCacheSig;
  AppInMemory? _appCache;

  /// How long the page waits for release notes it has to fetch before giving
  /// up and drawing without them. The page is held back until this resolves,
  /// so it must not be able to hang.
  static const Duration _releaseNotesTimeout = Duration(seconds: 15);

  /// Release notes for the sections below the app details, resolved in full
  /// before any of them is drawn. Null means not resolved yet, and nothing is
  /// drawn at all: filling the cards in afterwards makes them change height
  /// under the reader.
  List<_ReleaseNotesSection>? _releaseNotes;
  String? _releaseNotesKey;
  String? _releaseNotesAppId;

  String? _aboutCacheKey;
  Widget? _aboutCache;

  /// The details scroll view, which [_handleTvScrollKey] scrolls on TV.
  final ScrollController _tvScrollController = ScrollController();

  final GlobalKey _scrollViewKey = GlobalKey();

  /// The whole details pane (the details and the action bar), on TV.
  final FocusNode _tvPaneFocus = FocusNode(debugLabel: 'details pane');

  // Best-effort download-size probe for the currently-selected APK URL.
  String? _sizeProbeKey;
  int? _probedDownloadSize;

  void _maybeProbeDownloadSize(AppInMemory app) {
    final int apkIndex =
        (app.app.preferredApkIndex >= 0 &&
            app.app.preferredApkIndex < app.app.apkUrls.length)
        ? app.app.preferredApkIndex
        : 0;
    final List<String> urls = app.app.apkUrls.isNotEmpty
        ? splitMultiApkUrl(
            app.app.apkUrls[apkIndex].value,
          ).where((u) => u.isNotEmpty && u != 'placeholder').toList()
        : const [];
    if (urls.isEmpty) {
      // Track-only sources resolve the size during update checks.
      final storedSize = app.app.apkSizeBytes;
      final key = '${app.app.id}|size';
      if (key == _sizeProbeKey && _probedDownloadSize == storedSize) return;
      _sizeProbeKey = key;
      if (mounted) {
        setState(() => _probedDownloadSize = storedSize);
      }
      return;
    }
    final key = '${app.app.id}|${app.app.apkUrls[apkIndex].value}';
    if (key == _sizeProbeKey) return;
    _sizeProbeKey = key;
    _probedDownloadSize = null;
    () async {
      try {
        final source = _sourceProvider.getSource(
          app.app.url,
          overrideSource: app.app.overrideSource,
        );
        // A split set is downloaded in full, so report the combined size.
        final sizes = await Future.wait(
          urls.map((url) async {
            final resolvedUrl = await source.assetUrlPrefetchModifier(
              url,
              app.app.url,
              app.app.additionalSettings,
            );
            final headers = await source.getRequestHeaders(
              app.app.additionalSettings,
              resolvedUrl,
              forAPKDownload: true,
            );
            return getDownloadSize(
              resolvedUrl,
              headers: headers,
              allowInsecure: app.app.settings.getBool('allowInsecure'),
              enableCertificatePinning:
                  settingsProvider.enableCertificatePinning,
            );
          }),
        );
        final knownSizes = sizes.whereType<int>();
        if (mounted && _sizeProbeKey == key && knownSizes.isNotEmpty) {
          setState(
            () => _probedDownloadSize = knownSizes.reduce((a, b) => a + b),
          );
        }
      } catch (e) {
        // Best-effort only: leave the size unknown when it can't be resolved.
        AppLogger.info('Size probe failed: $e');
      }
    }();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      appId = widget.appId;
      appsProvider = context.read<AppsProvider>();
      settingsProvider = context.read<SettingsProvider>();
      _sourceProvider = context.read<SourceProvider>();
      _initialized = true;
    }
    _syncWebViewTheme();
  }

  void _syncWebViewTheme() {
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (_webViewTheme.dark == dark) return;
    if (_webViewTheme.update(dark)) {
      webViewController = null;
      webViewLoaded = false;
    }
    unawaited(WebViewThemeBridge.instance.setDark(dark));
  }

  @override
  void didUpdateWidget(covariant AppPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // React to appId changes even before the WebView is ready, but defer
    // UI updates until the WebView has finished loading to avoid
    // predictive-back crashes.
    if (_initialized && oldWidget.appId != widget.appId) {
      // This state object can be reused for a different app (two-pane layout
      // and list reuse); keep actions pointed at the currently shown app.
      appId = widget.appId;
      prevApp = null;
      _sizeProbeKey = null;
      _probedDownloadSize = null;
      webViewLoaded = false;
      _webViewError = null;
      _pendingAppIdChange = true;
      if (webViewReady) {
        _pendingAppIdChange = false;
        setState(() {});
      }
    }
  }

  @override
  void dispose() {
    webViewController = null;
    _tvScrollController.dispose();
    _tvPaneFocus.dispose();
    super.dispose();
  }

  void onWebViewLoaded() {
    if (!mounted) return;
    _webViewReady = true;
    if (_pendingAppIdChange) {
      _pendingAppIdChange = false;
      setState(() {});
    }
  }

  AppSource? get source {
    final aim = appsProvider.apps[appId];
    if (aim == null) return null;
    return _sourceProvider.getSource(
      aim.app.url,
      overrideSource: aim.app.overrideSource,
    );
  }

  WebViewController ensureWebViewController(String url) {
    var wvc = webViewController;
    if (wvc == null) {
      wvc = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..setNavigationDelegate(
          NavigationDelegate(
            onPageFinished: (String url) {
              onWebViewLoaded();
            },
            onWebResourceError: (WebResourceError error) {
              if (error.isForMainFrame == true && mounted) {
                setState(() {
                  _webViewError = error.description;
                });
              }
            },
            onNavigationRequest: (NavigationRequest request) =>
                !(request.url.startsWith('http://') ||
                    request.url.startsWith('https://') ||
                    request.url.startsWith('ftp://') ||
                    request.url.startsWith('ftps://'))
                ? NavigationDecision.prevent
                : NavigationDecision.navigate,
          ),
        );
      webViewController = wvc;
    }
    if (!webViewLoaded) {
      webViewLoaded = true;
      wvc.loadRequest(Uri.parse(url));
    }
    return wvc;
  }

  int appSignature(AppInMemory a) {
    final app = a.app;
    return Object.hashAll([
      identityHashCode(a.icon),
      identityHashCode(a.installedInfo),
      app.id,
      a.name,
      a.author,
      app.installedVersion,
      app.installedVersionCode,
      app.latestVersion,
      app.latestVersionCode,
      app.latestVersionName,
      app.url,
      app.overrideSource,
      app.releaseDate?.microsecondsSinceEpoch,
      app.lastUpdateCheck?.microsecondsSinceEpoch,
      Object.hashAll(app.categories),
      app.pinned,
      app.hasPendingRepoRename,
      app.pendingRepoRenameUrl,
      app.apkUrls.length,
      app.otherAssetUrls.length,
      app.preferredApkIndex,
      identityHashCode(app.additionalSettings),
    ]);
  }

  AppInMemory? cachedApp(AppInMemory? source) {
    if (source == null) {
      _appCache = null;
      _appCacheSig = null;
      return null;
    }
    final sig = appSignature(source);
    if (sig == _appCacheSig && _appCache != null) {
      return _appCache;
    }
    final copy = source.deepCopy();
    _appCache = copy;
    _appCacheSig = sig;
    return copy;
  }

  Future<void> getUpdate(BuildContext context) {
    return refreshAppMetadata(
      context,
      appId: appId,
      allowDisabled: true,
      onBusyChanged: (busy) {
        updating = busy;
        if (mounted) setState(() {});
      },
    );
  }

  Future<Map<String, dynamic>?> showAdditionalOptionsDialog(
    BuildContext context,
    AppInMemory? app,
  ) {
    return showAdditionalOptionsPage(context, source, app);
  }

  void handleAdditionalOptionChanges(
    Map<String, dynamic>? values,
    BuildContext context,
    AppInMemory? app,
  ) {
    if (app == null || values == null) return;
    unawaited(
      applyAdditionalOptionChanges(
        context,
        source,
        app,
        values,
        onBusyChanged: (busy) {
          updating = busy;
          if (mounted) setState(() {});
        },
      ),
    );
  }

  Future<List<String>> installOrUpdate(
    BuildContext context,
    AppInMemory? app,
  ) async {
    try {
      final trackOnly = app?.app.settings.getBool('trackOnly') == true;
      final successMessage = app?.app.installedVersion == null
          ? tr('installed')
          : tr('appsUpdated');
      final np = Provider.of<NotificationsProvider>(context, listen: false);
      settingsProvider.heavyImpact();
      final res = await appsProvider.downloadAndInstallLatestApps([
        appId,
      ], appNavigatorKey.currentContext);
      if (res.isNotEmpty && !trackOnly && context.mounted) {
        showMessage(successMessage, context);
      }
      if (res.isNotEmpty) {
        unawaited(np.cancel(updateNotificationId));
        unawaited(
          np.cancel(
            SilentUpdateAttemptNotification([], id: res[0].hashCode).id,
          ),
        );
      }
      return res;
    } catch (e) {
      if (context.mounted) showError(e, context);
      return <String>[];
    }
  }

  void resetInstallStatus(AppInMemory? app) {
    if (app == null) return;
    app.app = app.app.copyWith(installedVersion: null);
    unawaited(appsProvider.saveApps([app.app]));
  }

  void toggleAppDisabled(AppInMemory? app) {
    if (app == null) return;
    settingsProvider.selectionClick();
    app.app = app.app.copyWith(disabled: !app.app.disabled);
    unawaited(appsProvider.saveApps([app.app]));
  }

  void toggleSkippedVersion(AppInMemory app) {
    settingsProvider.selectionClick();
    final skipped = app.app.skippedVersion == app.app.latestVersion;
    app.app = app.app.copyWith(
      skippedVersion: skipped ? null : app.app.latestVersion,
    );
    unawaited(appsProvider.saveApps([app.app]));
  }

  Future<bool> removeApp(BuildContext context, AppInMemory? app) async {
    if (app == null) return false;
    return await appsProvider.removeAppsWithModal(context, [app.app]) == true;
  }

  void openAppSettings(AppInMemory? app) {
    if (app == null) return;
    appsProvider.openAppSettings(app.app.id);
  }

  void updateAppIcon() {
    appsProvider.updateAppIcon(appId, ignoreCache: true);
  }

  void _closePage() {
    if (!mounted) return;
    if (widget.onClose != null) {
      widget.onClose!();
    } else if (ModalRoute.of(context)?.isCurrent ?? false) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _handleInstallOrUpdate(
    BuildContext context,
    AppInMemory? app,
  ) async {
    final res = await installOrUpdate(context, app);
    if (res.isNotEmpty && mounted) {
      _closePage();
    }
  }

  Widget _getAppWebView(BuildContext context, AppInMemory? app) {
    if (app == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_webViewError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacings.xxl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 48),
              const SizedBox(height: 16),
              Text(tr('webviewLoadError')),
              Text(
                _webViewError!,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () {
                  setState(() {
                    _webViewError = null;
                    webViewLoaded = false;
                  });
                },
                child: Text(tr('retry')),
              ),
            ],
          ),
        ),
      );
    }
    final webController = ensureWebViewController(app.app.url)
      ..setBackgroundColor(Theme.of(context).colorScheme.surface);
    return WebViewWidget(
      key: ObjectKey(webController),
      controller: webController,
    );
  }

  AppBar _appScreenAppBar({String? title}) => AppBar(
    automaticallyImplyLeading: widget.onClose == null,
    leading: widget.onClose != null
        ? IconButton(
            icon: const Icon(Icons.close_rounded),
            onPressed: _closePage,
          )
        : null,
    title: title == null ? null : Text(title),
  );

  Widget _getPrimaryButton(
    BuildContext context,
    AppInMemory? app,
    bool areDownloadsRunning,
  ) {
    final installed = app?.app.installedVersion;
    final hasAction =
        app != null &&
        !updating &&
        (installed == null ||
            appHasOfferableUpdate(app.app, settingsProvider)) &&
        !areDownloadsRunning;
    final trackOnly = app?.app.settings.getBool('trackOnly') == true;
    return FilledButton.icon(
      onPressed: hasAction ? () => _handleInstallOrUpdate(context, app) : null,
      autofocus:
          hasAction &&
          widget.onClose == null &&
          context.read<SettingsProvider>().isTV,
      icon: Icon(
        installed == null
            ? Icons.download_outlined
            : Icons.system_update_alt_rounded,
      ),
      label: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            installed == null
                ? (!trackOnly ? tr('install') : tr('markInstalled'))
                : !trackOnly
                ? tr('update')
                : tr('markUpdated'),
          ),
          if (_probedDownloadSize != null)
            Builder(
              builder: (context) => Text(
                formatBytes(_probedDownloadSize!),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: DefaultTextStyle.of(context).style.color,
                ),
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _getSecondaryActions(
    BuildContext context,
    AppInMemory? app,
    AppSource? source,
    AppsProvider appsProvider,
    SettingsProvider settingsProvider,
    bool showAppWebpageFinal,
    bool trackOnly,
  ) {
    return <Widget>[
      if (source != null && source.hasAppSpecificSettings)
        IconButton(
          onPressed: app?.downloadProgress != null || updating
              ? null
              : () async {
                  final values = await showAdditionalOptionsDialog(
                    context,
                    app,
                  );
                  if (context.mounted) {
                    handleAdditionalOptionChanges(values, context, app);
                  }
                },
          tooltip: tr('additionalOptions'),
          icon: const Icon(Icons.edit),
        ),
      if (app != null && app.installedInfo != null)
        IconButton(
          onPressed: () {
            openAppSettings(app);
          },
          icon: const Icon(Icons.settings),
          tooltip: tr('settings'),
        ),
      // On TV the app icon is not a remote stop, so opening the app gets a
      // button here.
      if (settingsProvider.isTV && app != null && app.installedInfo != null)
        IconButton(
          onPressed: () {
            settingsProvider.lightImpact();
            packageManager.openApp(app.app.id);
          },
          icon: const Icon(Icons.play_arrow_rounded),
          tooltip: tr('open'),
        ),
      if (app != null && showAppWebpageFinal)
        IconButton(
          onPressed: () async {
            updateAppIcon();
            if (!context.mounted) return;
            unawaited(
              showDialog(
                context: context,
                builder: (BuildContext ctx) =>
                    AppInfoDialog(app: app, appsProvider: appsProvider),
              ),
            );
          },
          icon: const Icon(Icons.more_horiz),
          tooltip: tr('more'),
        ),
      // On TV the release date is not a remote stop, so its changelog gets a
      // button here. A changelog that is just the release page is already the
      // next button.
      if (settingsProvider.isTV &&
          app?.app.changeLog?.trim().isNotEmpty == true)
        IconButton(
          onPressed: getChangeLogFn(context, app!.app),
          tooltip: tr('changes'),
          icon: const Icon(Icons.notes_rounded),
        ),
      if (app?.app.releaseUrl?.isNotEmpty == true)
        IconButton(
          onPressed: () => unawaited(
            launchUrlString(
              app!.app.releaseUrl!,
              mode: LaunchMode.externalApplication,
            ),
          ),
          tooltip: tr('openReleasePage'),
          icon: const Icon(Icons.open_in_new),
        ),
      if (app != null &&
          !trackOnly &&
          canSkipLatestVersion(app.app, settingsProvider))
        IconButton(
          onPressed: app.downloadProgress != null || updating
              ? null
              : () => toggleSkippedVersion(app),
          tooltip: app.app.skippedVersion == app.app.latestVersion
              ? tr('stopSkippingVersion')
              : tr('skipThisVersion'),
          icon: Icon(
            app.app.skippedVersion == app.app.latestVersion
                ? Icons.undo_rounded
                : Icons.skip_next_rounded,
          ),
        ),
      if (trackOnly &&
          app?.app.installedVersion != null &&
          app?.app.installedVersion == app?.app.latestVersion)
        IconButton(
          onPressed: updating
              ? null
              : () {
                  settingsProvider.selectionClick();
                  resetInstallStatus(app);
                },
          icon: const Icon(Icons.restore_rounded),
          tooltip: tr('resetInstallStatus'),
        ),
      if (app != null)
        IconButton(
          onPressed: app.downloadProgress != null || updating
              ? null
              : () => toggleAppDisabled(app),
          tooltip: app.app.disabled ? tr('enableApp') : tr('disableApp'),
          icon: Icon(
            app.app.disabled ? Icons.play_arrow_rounded : Icons.block_outlined,
          ),
        ),
      IconButton(
        onPressed: app == null || app.downloadProgress != null || updating
            ? null
            : () {
                removeApp(context, app).then((removed) {
                  if (removed) {
                    _closePage();
                  }
                });
              },
        tooltip: tr('remove'),
        icon: const Icon(Icons.delete_outline),
      ),
    ];
  }

  /// One card of the page. On TV a card is a remote stop of its own unless
  /// [hasControls], in which case its controls are the stops instead.
  Widget _buildSection(
    bool isFirst,
    bool isLast, {
    required List<Widget> children,
    EdgeInsetsGeometry? padding,
    bool hasControls = false,
  }) {
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
    return SliverToBoxAdapter(
      child: Padding(
        padding: AppPaddings.page,
        child: hasControls
            ? ConnectedCard(
                isFirst: isFirst,
                isLast: isLast,
                padding: padding ?? AppPaddings.cardInner,
                child: content,
              )
            : TvStopCard(
                isFirst: isFirst,
                isLast: isLast,
                padding: padding ?? AppPaddings.cardInner,
                child: content,
              ),
      ),
    );
  }

  Widget _repoRenameInfoRow(IconData icon, String title, String subtitle) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Row(
      spacing: AppSpacings.md,
      children: [
        Icon(icon, size: 24, color: cs.onSurfaceVariant),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: tt.bodyLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: cs.onSurface,
                ),
              ),
              Text(
                subtitle,
                style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Banner shown when a repository rename was detected, letting the user adopt
  /// the new URL (which resumes update checks) or dismiss it. Returns no slivers
  /// when there is no pending rename.
  List<Widget> _buildRepoRenameSection(
    AppInMemory? app,
    AppsProvider appsProvider,
  ) {
    if (app?.app.hasPendingRepoRename != true) return const [];
    final appId = app!.app.id;
    final pendingUrl = app.app.pendingRepoRenameUrl!;
    return [
      const SliverToBoxAdapter(child: SizedBox(height: AppSpacings.sectionGap)),
      SliverToBoxAdapter(
        child: Padding(
          padding: AppPaddings.page,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: AppSpacings.connectedGap,
            children: [
              ConnectedCard(
                isFirst: true,
                isLast: false,
                child: _repoRenameInfoRow(
                  Icons.info_outline_rounded,
                  tr('repoRenamed'),
                  tr('repoRenamedExplanation'),
                ),
              ),
              ConnectedCard(
                isFirst: false,
                isLast: false,
                child: _repoRenameInfoRow(
                  Icons.link_rounded,
                  tr('newUrl'),
                  pendingUrl,
                ),
              ),
              ConnectedCard(
                isFirst: false,
                isLast: true,
                child: Row(
                  spacing: AppSpacings.md,
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () =>
                            appsProvider.updatePendingRepoRename(appId, null),
                        child: Text(tr('dismiss')),
                      ),
                    ),
                    Expanded(
                      child: FilledButton.tonal(
                        onPressed: () async {
                          await appsProvider.acceptRepoRename(
                            appId,
                            pendingUrl,
                          );
                          if (mounted) unawaited(getUpdate(context));
                        },
                        child: Text(tr('updateUrl')),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ];
  }

  Widget _buildHeaderSection(AppInMemory? app) {
    final installed = app?.installedInfo != null;
    return _buildSection(
      true,
      true,
      padding: EdgeInsets.zero,
      children: [
        // Not a remote stop on TV, matching the app list's rows: the action
        // bar has its own Open button there.
        ExcludeFocus(
          excluding: settingsProvider.isTV,
          child: AppHeaderCard(
            icon: AppIcon(bytes: app?.icon, size: 56, radius: 14),
            name: app?.name ?? tr('app'),
            author: app?.author ?? tr('unknown'),
            isTV: settingsProvider.isTV,
            onOpen: installed
                ? () {
                    settingsProvider.lightImpact();
                    packageManager.openApp(app!.app.id);
                  }
                : null,
          ),
        ),
      ],
    );
  }

  /// Acts on a notice that a version setting was turned off automatically:
  /// [enable] turns it back on (and checks again), otherwise it stays off and
  /// the notice is dismissed. Only reading the version from the APK is turned
  /// off this way here; Discoverium has no installed-version matching to turn
  /// off.
  Future<void> _setAutoDisabledSetting(String setting, bool enable) async {
    final aim = appsProvider.apps[appId];
    if (aim == null) return;
    try {
      final settings = Map<String, dynamic>.from(aim.app.additionalSettings);
      if (setting == extractVersionFromApkSetting) {
        final source = enable ? VersionSource.apk : VersionSource.pseudo;
        settings[versionSourceSetting] = source.name;
        syncVersionSourceSettings(
          settings,
          source,
          SourceProvider()
              .getSource(aim.app.url, overrideSource: aim.app.overrideSource)
              .versionCapabilities,
        );
      }
      removeAutoDisabledSettingNotice(settings, setting);
      await appsProvider.saveApps(
        [aim.app.copyWith(additionalSettings: settings)],
        attemptToCorrectInstallStatus: false,
        reuseInstalledInfo: true,
      );
      if (!enable || !mounted) return;
      await refreshAppMetadata(
        context,
        appId: appId,
        allowDisabled: true,
        onBusyChanged: (busy) {
          updating = busy;
          if (mounted) setState(() {});
        },
      );
    } catch (e) {
      if (mounted) showError(e, context);
    }
  }

  List<Widget> _buildVersionInfoSections(AppInMemory? app) {
    final settingsProvider = context.read<SettingsProvider>();
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final trackOnly = app?.app.settings.getBool('trackOnly') == true;
    final heldUntil = app?.app == null
        ? null
        : appHeldUntil(app!.app, settingsProvider);
    final apkCount = app?.app.apkUrls.length ?? 0;
    final changeLogFn = app != null ? getChangeLogFn(context, app.app) : null;
    final appData = app?.app;
    final UpdateHealthConfig? updateHealthConfig =
        appData == null || appData.disabled
        ? null
        : resolveUpdateHealthConfig(
            appData.additionalSettings,
            settingsProvider,
          );
    final updateHealthReasons = updateHealthConfig == null
        ? const <UpdateHealthReason>[]
        : evaluateUpdateHealthReasons(appData!, updateHealthConfig);
    final updateHealthIgnored =
        updateHealthConfig != null && isUpdateHealthIgnored(appData!);
    return [
      _buildSection(
        true,
        false,
        children: [
          if (trackOnly) _detailNote(tr('xIsTrackOnly', args: [tr('app')])),
          if (heldUntil != null)
            _detailNote(
              tr(
                'updateHeldUntilX',
                args: [
                  app!.app.heldVersion!,
                  heldUntil.toLocal().toString().split('.').first,
                ],
              ),
            ),
          if (app?.app != null)
            AutoDisabledSettingNotice(
              app: app!.app,
              onTurnOn: (setting) =>
                  unawaited(_setAutoDisabledSetting(setting, true)),
              onKeepOff: (setting) =>
                  unawaited(_setAutoDisabledSetting(setting, false)),
            ),
          () {
            String l = appInstalledVersionText(app?.app, settingsProvider);
            final upToDate =
                app == null ||
                !appHasOfferableUpdate(app.app, settingsProvider);
            // A skipped release is still named, so it can be told apart from
            // there being none.
            final skipped =
                app != null &&
                app.app.skippedVersion != null &&
                app.app.skippedVersion == app.app.latestVersion &&
                canSkipLatestVersion(app.app, settingsProvider);
            if (!upToDate || skipped) {
              l +=
                  '\n${app.app.latestVersionName ?? app.app.latestVersion} ${tr('latest')}';
              if (skipped) l += ' (${tr('versionSkipped')})';
            }
            return Text(
              l,
              style: tt.bodyMedium?.copyWith(fontWeight: FontWeight.bold),
            );
          }(),
          if (apkCount > 0)
            _detailNote(
              apkCount == 1 ? app!.app.apkUrls[0].key : plural('apk', apkCount),
            ),
          if (changeLogFn != null || app?.app.releaseDate != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              // Not a remote stop on TV, matching the app list's rows.
              child: ExcludeFocus(
                excluding: settingsProvider.isTV,
                child: InkWell(
                  onTap: changeLogFn,
                  borderRadius: BorderRadius.circular(AppRadii.inline),
                  child: Text(
                    app?.app.releaseDate == null
                        ? tr('changes')
                        : app!.app.releaseDate!
                              .toLocal()
                              .toString()
                              .split('.')
                              .first,
                    style: tt.bodyMedium?.copyWith(
                      color: changeLogFn != null
                          ? cs.primary
                          : cs.onSurfaceVariant,
                      fontStyle: changeLogFn != null ? FontStyle.italic : null,
                      decoration: changeLogFn != null
                          ? TextDecoration.underline
                          : null,
                    ),
                  ),
                ),
              ),
            ),
          if (updateHealthReasons.isNotEmpty || updateHealthIgnored)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: InkWell(
                onTap: () => NavHelper.pushUpdateHealthPage(context),
                borderRadius: BorderRadius.circular(AppRadii.inline),
                child: Row(
                  children: [
                    Icon(
                      updateHealthIgnored
                          ? Icons.info_outline
                          : Icons.warning_amber_rounded,
                      size: 16,
                      color: updateHealthIgnored
                          ? cs.onSurfaceVariant
                          : cs.error,
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        tr(
                          updateHealthLinkLabelKey(
                            ignored: updateHealthIgnored,
                            reasons: updateHealthReasons,
                          ),
                        ),
                        style: tt.bodyMedium?.copyWith(
                          color: cs.primary,
                          decoration: TextDecoration.underline,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
      const SliverToBoxAdapter(child: SizedBox(height: AppSpacings.xs)),
      _buildSection(
        false,
        true,
        children: [
          Text(
            tr(
              'lastUpdateCheckX',
              args: [
                app?.app.lastUpdateCheck
                        ?.toLocal()
                        .toString()
                        .split('.')
                        .first ??
                    tr('never'),
              ],
            ),
            style: tt.bodyMedium,
          ),
        ],
      ),
    ];
  }

  Widget _detailNote(String text) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        text,
        style: Theme.of(
          context,
        ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
      ),
    );
  }

  /// GitHub's release notes for the installed version paired with its
  /// neighbour: the update ahead of it when one is pending, otherwise the
  /// release before it.
  ///
  /// The app record only carries the notes of the release the source last
  /// selected, so the other section is fetched. Only GitHub is handled: it is
  /// the source whose notes are structured markdown.
  List<Widget> _buildReleaseNotesSections(
    AppInMemory? app,
    SettingsProvider settingsProvider,
  ) {
    final installed = app?.app.installedVersion;
    if (app == null || installed == null) return const [];
    final source = SourceProvider().getSource(
      app.app.url,
      overrideSource: app.app.overrideSource,
    );
    if (source is! GitHub) return const [];
    // The same question the version row above asks, so the two never disagree:
    // a latest that differs from the installed version is not an update when
    // it is older and downgrades are hidden.
    final hasNext = appHasOfferableUpdate(app.app, settingsProvider);
    _ensureReleaseNotes(app.app, source, installed, hasNext);
    final sections = _releaseNotes;
    if (sections == null) return const [];
    return [
      const SliverToBoxAdapter(child: SizedBox(height: AppSpacings.sectionGap)),
      for (var i = 0; i < sections.length; i++) ...[
        if (i > 0) const SliverToBoxAdapter(child: SizedBox(height: 2)),
        _buildSection(
          i == 0,
          i == sections.length - 1,
          children: [
            _releaseNotesHeader(context, sections[i].label),
            sections[i].notes == null
                ? _releaseNotesPlaceholder(context, sections[i].placeholder)
                : AppMarkdown(
                    data: sections[i].notes!,
                    resolveLink: (href) =>
                        resolveChangeLogLink(app.app, source, href),
                    softLineBreak: true,
                  ),
          ],
        ),
      ],
    ];
  }

  /// Whether the release-notes sections are ready to be drawn, starting their
  /// lookup if it has not begun. False only before the first resolution for
  /// this page: a later reload keeps the notes already on screen, so a routine
  /// update check cannot blank the page out from under the reader.
  bool _releaseNotesReady(AppInMemory? app, SettingsProvider settingsProvider) {
    final installed = app?.app.installedVersion;
    if (app == null || installed == null) return true;
    final source = SourceProvider().getSource(
      app.app.url,
      overrideSource: app.app.overrideSource,
    );
    if (source is! GitHub) return true;
    _ensureReleaseNotes(
      app.app,
      source,
      installed,
      appHasOfferableUpdate(app.app, settingsProvider),
    );
    return _releaseNotes != null;
  }

  /// Resolves the release notes for [app] if that has not been done for these
  /// versions yet. Everything the update check already cached is used as-is,
  /// which is the usual case and costs nothing; anything missing is fetched,
  /// and until it arrives the page holds off drawing.
  void _ensureReleaseNotes(
    App app,
    GitHub source,
    String installed,
    bool hasNext,
  ) {
    final key = '${app.id}|$installed|${app.latestVersion}|$hasNext';
    if (key == _releaseNotesKey) return;
    // Notes belonging to a different app must never stay on screen, so this
    // page waits again when it is pointed at another app. Only a version
    // change within the same app keeps what is already drawn.
    if (_releaseNotesAppId != app.id) _releaseNotes = null;
    _releaseNotesAppId = app.id;
    _releaseNotesKey = key;
    final cached = _cachedReleaseNotes(app, installed, hasNext);
    if (cached != null) {
      // Assigning during build is safe and deliberate: this same build then
      // renders the sections, so a fully cached app never waits a frame.
      _releaseNotes = cached;
      return;
    }
    unawaited(_loadReleaseNotes(key, app, source, installed, hasNext));
  }

  /// Both sections built purely from what the update check stored, or null
  /// when any part of it is missing.
  List<_ReleaseNotesSection>? _cachedReleaseNotes(
    App app,
    String installed,
    bool hasNext,
  ) {
    final cache = app.recentReleases;
    if (cache.isEmpty) return null;
    final latest = app.latestVersion;
    ReleaseNotes? entryFor(String version) {
      for (final entry in cache) {
        if (entry.version == version) return entry;
      }
      return null;
    }

    _ReleaseNotesSection sectionFor(String label, ReleaseNotes entry) =>
        _ReleaseNotesSection(
          label: '$label - ${entry.version}',
          notes: entry.notes == null
              ? null
              : GitHub.linkIssueReferences(entry.notes!, app.url),
          placeholder: tr('noReleaseNotes'),
        );

    final installedEntry = entryFor(installed);
    if (installedEntry == null) return null;
    if (hasNext) {
      final latestEntry = entryFor(latest);
      if (latestEntry == null) return null;
      return [
        sectionFor(tr('releaseNotesForNextVersion'), latestEntry),
        sectionFor(tr('releaseNotes'), installedEntry),
      ];
    }
    final index = cache.indexOf(installedEntry);
    // The release before the installed one is the next entry down. The last
    // cached entry has no known successor, so that case is not cached.
    if (index + 1 >= cache.length) return null;
    return [
      sectionFor(tr('releaseNotes'), installedEntry),
      sectionFor(tr('releaseNotesForPreviousVersion'), cache[index + 1]),
    ];
  }

  Future<void> _loadReleaseNotes(
    String key,
    App app,
    GitHub source,
    String installed,
    bool hasNext,
  ) async {
    final latest = app.latestVersion;
    // The stored changelog belongs to the latest release, so it describes the
    // installed version only when the two are literally the same release.
    final changeLog = app.changeLog?.trim();
    final storedNotes = changeLog == null || changeLog.isEmpty
        ? null
        : GitHub.linkIssueReferences(changeLog, app.url);
    final sections = <_ReleaseNotesSection>[];

    Future<_ReleaseNotesSection> notesFor(String label, String version) async {
      try {
        final notes = await source
            .getReleaseNotesForVersion(app.url, app.additionalSettings, version)
            .timeout(_releaseNotesTimeout);
        return _ReleaseNotesSection(
          label: '$label - $version',
          notes: notes == null
              ? null
              : GitHub.linkIssueReferences(notes, app.url),
          placeholder: tr('noReleaseNotes'),
        );
      } catch (e) {
        return _ReleaseNotesSection(
          label: '$label - $version',
          notes: null,
          placeholder: tr('releaseNotesLoadFailed'),
        );
      }
    }

    if (hasNext) {
      sections.add(
        _ReleaseNotesSection(
          label: '${tr('releaseNotesForNextVersion')} - $latest',
          notes: storedNotes,
          placeholder: tr('noReleaseNotes'),
        ),
      );
      sections.add(await notesFor(tr('releaseNotes'), installed));
    } else if (latest == installed) {
      sections.add(
        _ReleaseNotesSection(
          label: '${tr('releaseNotes')} - $installed',
          notes: storedNotes,
          placeholder: tr('noReleaseNotes'),
        ),
      );
      sections.add(await _previousSection(app, source, installed));
    } else {
      // Nothing to offer, but the latest release is not the installed one
      // either (a downgrade the app is hiding), so the changelog on hand
      // describes neither section.
      sections.add(await notesFor(tr('releaseNotes'), installed));
      sections.add(await _previousSection(app, source, installed));
    }

    if (!mounted || key != _releaseNotesKey) return;
    setState(() => _releaseNotes = sections);
  }

  Future<_ReleaseNotesSection> _previousSection(
    App app,
    GitHub source,
    String installed,
  ) async {
    final label = tr('releaseNotesForPreviousVersion');
    try {
      final previous = await source
          .getPreviousRelease(app.url, app.additionalSettings, installed)
          .timeout(_releaseNotesTimeout);
      if (previous == null) {
        return _ReleaseNotesSection(
          label: label,
          notes: null,
          placeholder: tr('noPreviousRelease'),
        );
      }
      final notes = previous.notes;
      return _ReleaseNotesSection(
        label: '$label - ${previous.version}',
        notes: notes == null
            ? null
            : GitHub.linkIssueReferences(notes, app.url),
        placeholder: tr('noReleaseNotes'),
      );
    } catch (e) {
      return _ReleaseNotesSection(
        label: label,
        notes: null,
        placeholder: tr('releaseNotesLoadFailed'),
      );
    }
  }

  /// Renders the source-provided "about" markdown, when present, as its own
  /// section so it fits the sectioned detail layout.
  List<Widget> _buildAboutSection(AppInMemory? app) {
    final about = app?.app.additionalSettings['about'];
    if (about is! String || about.isEmpty) return const [];
    // Reuse the built AppMarkdown while the content is unchanged: returning
    // the identical widget instance lets Flutter skip re-parsing it on every
    // rebuild (download ticks, probes, etc.).
    if (_aboutCacheKey != about || _aboutCache == null) {
      _aboutCacheKey = about;
      _aboutCache = AppMarkdown(data: about);
    }
    return [
      const SliverToBoxAdapter(child: SizedBox(height: AppSpacings.sectionGap)),
      _buildSection(true, true, children: [_aboutCache!]),
    ];
  }

  List<Widget> _buildSourceInfoSections(
    AppInMemory? app,
    AppsProvider appsProvider,
    bool certs,
    bool hasAssets,
  ) {
    final theme = Theme.of(context);
    final widgets = <Widget>[
      _buildSection(
        true,
        certs || hasAssets ? false : true,
        children: [
          // Not a remote stop on TV, like the app icon and release date.
          ExcludeFocus(
            excluding: settingsProvider.isTV,
            child: Tooltip(
              message: tr('copyToClipboard'),
              child: GestureDetector(
                onLongPress: () {
                  copyToClipboard(context, app?.app.url ?? '');
                },
                child: LinkText(
                  text: app?.app.url ?? '',
                  url: app?.app.url ?? '',
                  style: const TextStyle(fontStyle: FontStyle.italic),
                ),
              ),
            ),
          ),
          // On TV the link is not a remote stop, so offer it to a phone instead.
          if (settingsProvider.isTV && (app?.app.url ?? '').isNotEmpty) ...[
            const SizedBox(height: 12),
            QrCodeImage(data: app!.app.url),
            const SizedBox(height: 8),
          ],
          const SizedBox(height: 4),
          Text(
            app?.app.id ?? '',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    ];
    if (certs) {
      final a = app!;
      widgets.addAll([
        const SliverToBoxAdapter(child: SizedBox(height: AppSpacings.xs)),
        _buildSection(
          false,
          !hasAssets,
          children: [
            Text(
              '${plural('certificateHash', a.certificateHashes.length)}'
              '${a.hasMultipleSigners ? " (${tr('multipleSigners')})" : ""}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            ...a.certificateHashes.map(
              (h) => CertificateHashText(packageName: a.app.id, hash: h),
            ),
          ],
        ),
      ]);
    }
    if (hasAssets) {
      widgets.addAll([
        const SliverToBoxAdapter(child: SizedBox(height: AppSpacings.xs)),
        _buildSection(
          false,
          true,
          padding: const EdgeInsets.all(0),
          hasControls: true,
          children: [
            Center(
              child: TextButton.icon(
                onPressed: app?.app == null || updating
                    ? null
                    : () async {
                        try {
                          await appsProvider.downloadAppAssets([
                            app!.app.id,
                          ], context);
                        } catch (e) {
                          if (mounted) {
                            showError(e, context);
                          }
                        }
                      },
                icon: const Icon(Icons.download_outlined, size: 18),
                label: Text(
                  tr(
                    'downloadX',
                    args: [lowerCaseIfEnglish(tr('releaseAsset'))],
                  ),
                ),
              ),
            ),
          ],
        ),
      ]);
    }
    return widgets;
  }

  Widget _buildCategorySection(AppInMemory? app, AppsProvider appsProvider) {
    return _buildSection(
      true,
      true,
      hasControls: true,
      children: [
        CategorySelector(
          alignment: WrapAlignment.start,
          selected: app?.app.categories.toSet() ?? {},
          onManage: context.read<SettingsProvider>().isTV
              ? () => showCategoryManagerDialog(context)
              : null,
          onChanged: (categories) {
            if (app != null) {
              app.app = app.app.copyWith(categories: categories.toList());
              unawaited(appsProvider.saveApps([app.app]));
            }
          },
        ),
      ],
    );
  }

  Widget _buildActionsContent(
    AppInMemory? app,
    AppsProvider appsProvider,
    SettingsProvider settingsProvider,
    AppSource? source,
    bool showAppWebpageFinal,
    bool trackOnly,
    bool areDownloadsRunning,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (app?.downloadProgress != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    label: app!.downloadProgress! >= 0
                        ? tr(
                            'percentProgress',
                            args: [app.downloadProgress!.toInt().toString()],
                          )
                        : tr('installing'),
                    child: LinearProgressIndicator(
                      value: app.downloadProgress! >= 0
                          ? app.downloadProgress! / 100
                          : null,
                    ),
                  ),
                ),
                if (app.downloadProgress! >= 0) ...[
                  const SizedBox(width: AppSpacings.elementGap),
                  DownloadCancelButton(
                    onPressed: () => appsProvider.cancelDownload(widget.appId),
                  ),
                ],
              ],
            ),
          ),
        if (app?.downloadProgress != null &&
            app!.downloadProgress! >= 0 &&
            app.downloadReceivedBytes != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              formatDownloadSize(
                app.downloadReceivedBytes,
                app.downloadTotalBytes,
              )!,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: _getSecondaryActions(
                      context,
                      app,
                      source,
                      appsProvider,
                      settingsProvider,
                      showAppWebpageFinal,
                      trackOnly,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: AppSpacings.elementGap),
              _getPrimaryButton(context, app, areDownloadsRunning),
            ],
          ),
        ),
      ],
    );
  }

  /// Whether [node] is in the scrolling details rather than the action bar.
  /// Details scrolled off the bottom sit underneath the bar, so going by
  /// position alone the bar's buttons would always look nearer.
  bool _inDetails(FocusNode node) {
    var found = false;
    node.context?.visitAncestorElements((element) {
      found = element.widget.key == _scrollViewKey;
      return !found;
    });
    return found;
  }

  /// On TV, coming over from the app list (Right, or Left where the layout
  /// runs right to left) always starts on the first control of the action bar,
  /// with the page scrolled back to its start: a long page of details would
  /// otherwise stand between the remote and the bar. The bar is walked on from
  /// there, and Up reads the details from the bottom of the screen. The key is
  /// still held down while focus arrives, which tells this apart from focus
  /// coming back from a dialog opened here.
  void _onTvPaneFocusChange(bool hasFocus) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    if (!hasFocus ||
        !settingsProvider.isTV ||
        !HardwareKeyboard.instance.logicalKeysPressed.contains(
          rtl ? LogicalKeyboardKey.arrowLeft : LogicalKeyboardKey.arrowRight,
        )) {
      return;
    }
    // The bar's first control is the one at its leading edge.
    double lead(Rect r) => rtl ? -r.right : r.left;
    FocusNode? first;
    TvCardFocusNode? top;
    for (final node in _tvPaneFocus.traversalDescendants) {
      if (!_inDetails(node)) {
        if (first == null ||
            lead(node.rect) < lead(first.rect) ||
            (lead(node.rect) == lead(first.rect) &&
                node.rect.top < first.rect.top)) {
          first = node;
        }
      } else if (node is TvCardFocusNode &&
          (top == null || node.rect.top < top.rect.top)) {
        top = node;
      }
    }
    // A bar with nothing to press yet (everything disabled mid-update) starts
    // on the top card instead.
    final start = first ?? top;
    if (start == null) return;
    if (_tvScrollController.hasClients) {
      _tvScrollController.jumpTo(_tvScrollController.position.minScrollExtent);
    }
    // Brings it into view should the bar's row of buttons be scrolled along.
    tvMoveFocus(start, down: false);
  }

  /// On TV a remote scrolls only by moving focus, so every card is a remote
  /// stop (see [_buildSection]), and Up and Down move from one to the next,
  /// scrolling it into view. A card too tall for the screen is read to its
  /// end, a step per press, before focus moves on. Up from the action bar goes
  /// to whatever shows just above it, even a card the bar cuts off part-way,
  /// since the bar is reached at the top of the page as well as at its end.
  /// Like the app list beside it, the page keeps Up and Down to itself; the
  /// list is reached with Left.
  KeyEventResult _handleTvScrollKey(FocusNode pane, KeyEvent event) {
    final down = tvUpDown(event);
    final focused = FocusManager.instance.primaryFocus;
    if (down == null || focused == null) return KeyEventResult.ignored;
    // Flutter's traversal remembers Left and Right moves so the opposite key
    // can retrace them, and forgets them when Up or Down comes next. Up and
    // Down are handled here instead, so forget them here too: kept, they would
    // send the next Left from the bar back to a button an earlier Right left,
    // when that button is where focus already is, swallowing the press.
    final scope = focused.nearestScope;
    final focusedContext = focused.context;
    if (scope != null && focusedContext != null) {
      FocusTraversalGroup.maybeOf(focusedContext)?.invalidateScopeData(scope);
    }
    final viewportBox = _scrollViewKey.currentContext?.findRenderObject();
    if (viewportBox is! RenderBox ||
        !viewportBox.hasSize ||
        !_tvScrollController.hasClients) {
      final next = tvNextInPane(pane, focused, down: down);
      if (next != null) tvMoveFocus(next, down: down);
      return KeyEventResult.handled;
    }
    final inBar = !_inDetails(focused);
    // Nothing below the action bar.
    if (down && inBar) return KeyEventResult.handled;
    final position = _tvScrollController.position;
    final viewport = viewportBox.localToGlobal(Offset.zero) & viewportBox.size;
    final canScroll = down
        ? position.pixels < position.maxScrollExtent
        : position.pixels > position.minScrollExtent;
    // The details come first; the action bar only once they have run out.
    // From the bar, only the details on screen count, by the part that shows.
    final next =
        tvNextInPane(
          pane,
          focused,
          down: down,
          where: _inDetails,
          within: inBar ? viewport : null,
        ) ??
        (canScroll ? null : tvNextInPane(pane, focused, down: down));
    final readingOn =
        focused is TvCardFocusNode &&
        (down
            ? focused.rect.bottom > viewport.bottom + 1
            : focused.rect.top < viewport.top - 1);
    if (canScroll && (readingOn || next == null)) {
      final step = viewport.height / 2;
      position.animateTo(
        (position.pixels + (down ? step : -step)).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    } else if (next != null) {
      next.requestFocus();
      final nextContext = next.context;
      if (nextContext != null) {
        // Coming up from the bar onto a card whose start already shows, there
        // is nothing to bring into view: it reads on downwards from there.
        if (next.rect.height <= viewport.height ||
            (!down && next.rect.top >= viewport.top - 1)) {
          Scrollable.ensureVisible(
            nextContext,
            alignmentPolicy: down
                ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
                : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
          );
        } else {
          // Taller than the screen: open on its start going down, or on its
          // end coming back up, and read on from there.
          Scrollable.ensureVisible(nextContext, alignment: down ? 0 : 1);
        }
      }
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final appsProvider = context.read<AppsProvider>();
    final settingsProvider = context.watch<SettingsProvider>();
    final showAppWebpageFinal =
        (settingsProvider.showAppWebpage &&
            !widget.showOppositeOfPreferredView) ||
        (!settingsProvider.showAppWebpage &&
            widget.showOppositeOfPreferredView);
    final bool areDownloadsRunning = context.select<AppsProvider, bool>(
      (p) => p.areDownloadsRunning(),
    );
    // Subscribe to this app's download progress so the page rebuilds as it
    // changes: DownloadState.progress is a ValueNotifier and does not notify
    // the provider's listeners.
    context.select<AppsProvider, double?>(
      (p) => p.apps[widget.appId]?.downloadProgress,
    );

    final AppInMemory? app = cachedApp(
      context.select<AppsProvider, AppInMemory?>((p) => p.apps[widget.appId]),
    );
    if (app != null &&
        shouldProbeDownloadSize(
          checkUpdateOnDetailPage: settingsProvider.checkUpdateOnDetailPage,
          hasDownload: app.downloadProgress != null,
          updating: updating,
          areDownloadsRunning: areDownloadsRunning,
        ) &&
        (app.app.installedVersion == null ||
            appHasOfferableUpdate(app.app, settingsProvider))) {
      // Probe from a post-frame callback: build must stay side-effect free, and
      // the key guard inside makes repeat scheduling a cheap no-op.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeProbeDownloadSize(app);
      });
    }
    final source = this.source;

    if (!areDownloadsRunning &&
        prevApp == null &&
        app != null &&
        settingsProvider.checkUpdateOnDetailPage) {
      prevApp = app;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) getUpdate(context);
      });
    }
    final trackOnly = app?.app.settings.getBool('trackOnly') == true;

    final certs = app != null && app.certificateHashes.isNotEmpty;
    final hasAssets =
        app?.app.apkUrls.isNotEmpty == true ||
        app?.app.otherAssetUrls.isNotEmpty == true;

    // The release notes are part of this page's first paint rather than
    // something that appears in it later, so the page waits for them. Notes
    // the update check already cached resolve without any wait at all; only a
    // fetch holds the page, and never past [_releaseNotesTimeout].
    final waitingForReleaseNotes = !_releaseNotesReady(app, settingsProvider);

    return Scaffold(
      appBar: _appScreenAppBar(title: app?.name ?? tr('app')),
      floatingActionButton: showAppWebpageFinal
          ? FloatingActionButton(
              heroTag: null,
              onPressed: () {
                settingsProvider.selectionClick();
                NavHelper.pushAppPage(
                  context,
                  widget.appId,
                  showOppositeOfPreferredView: true,
                );
              },
              tooltip: tr('more'),
              child: const Icon(Icons.info_outline),
            )
          : null,
      backgroundColor: Theme.of(context).colorScheme.surface,
      body: showAppWebpageFinal
          ? _getAppWebView(context, app)
          : waitingForReleaseNotes
          ? const Center(child: CircularProgressIndicator())
          : Focus(
              focusNode: _tvPaneFocus,
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: settingsProvider.isTV ? _handleTvScrollKey : null,
              onFocusChange: _onTvPaneFocusChange,
              child: Column(
                children: [
                  Expanded(
                    child: RefreshIndicator(
                      onRefresh: () async {
                        if (app != null) {
                          await getUpdate(context);
                        }
                      },
                      child: CustomScrollView(
                        key: _scrollViewKey,
                        // Phones keep the default primary controller.
                        controller: settingsProvider.isTV
                            ? _tvScrollController
                            : null,
                        slivers: [
                          const SliverToBoxAdapter(
                            child: SizedBox(height: AppSpacings.sm),
                          ),
                          _buildHeaderSection(app),
                          ..._buildRepoRenameSection(app, appsProvider),
                          const SliverToBoxAdapter(
                            child: SizedBox(height: AppSpacings.sectionGap),
                          ),
                          ..._buildVersionInfoSections(app),
                          const SliverToBoxAdapter(
                            child: SizedBox(height: AppSpacings.sectionGap),
                          ),
                          ..._buildSourceInfoSections(
                            app,
                            appsProvider,
                            certs,
                            hasAssets,
                          ),
                          const SliverToBoxAdapter(
                            child: SizedBox(height: AppSpacings.sectionGap),
                          ),
                          _buildCategorySection(app, appsProvider),
                          ..._buildReleaseNotesSections(app, settingsProvider),
                          ..._buildAboutSection(app),
                          const SliverToBoxAdapter(child: SizedBox(height: 32)),
                        ],
                      ),
                    ),
                  ),
                  Container(
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surfaceContainerHigh,
                      border: Border(
                        top: BorderSide(
                          color: Theme.of(context).colorScheme.outlineVariant,
                        ),
                      ),
                    ),
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                    child: SafeArea(
                      top: false,
                      child: _buildActionsContent(
                        app,
                        appsProvider,
                        settingsProvider,
                        source,
                        showAppWebpageFinal,
                        trackOnly,
                        areDownloadsRunning,
                      ),
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

/// The heading each release-notes section carries, so the two sections label
/// themselves identically.
Widget _releaseNotesHeader(BuildContext context, String text) => Padding(
  padding: const EdgeInsets.only(bottom: 8),
  child: Text(
    text,
    style: Theme.of(
      context,
    ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
  ),
);

Widget _releaseNotesPlaceholder(BuildContext context, String text) => Text(
  text,
  style: Theme.of(context).textTheme.bodySmall?.copyWith(
    color: Theme.of(context).colorScheme.onSurfaceVariant,
  ),
);

/// One rendered release-notes card: its heading, the markdown to show, and the
/// line to show instead when there is no markdown.
class _ReleaseNotesSection {
  final String label;
  final String? notes;
  final String placeholder;

  const _ReleaseNotesSection({
    required this.label,
    required this.notes,
    required this.placeholder,
  });
}
