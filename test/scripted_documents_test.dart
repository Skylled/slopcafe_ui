// QL-871 UI-1: scripted documents never reach the app's own renderer.
//
// The app renders every document from a string (see
// lib/core/document_view/), so a scripted version's bytes would arrive with
// none of the isolation the backend gives them. These tests pin the three
// properties UI-1 adds:
//
//  * the headers and history helpers that classify a version;
//  * the renderer turns JavaScript off BEFORE its first load (U3), and refuses
//    link schemes the screens may not hand to a browser (U6) or main-frame
//    `data:` navigations (U7);
//  * the Review screen, given a scripted head, never hands those bytes to the
//    WebView, shows the hand-off card, and labels the approve (U2).
//
// The WebView is a fake platform implementation, which is the only place the
// order of `setJavaScriptMode` and `loadHtmlString` can be observed.

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slopcafe_ui/api/api.dart';
import 'package:slopcafe_ui/core/api_client.dart';
import 'package:slopcafe_ui/core/document_view/document_renderer.dart';
import 'package:slopcafe_ui/core/publication.dart';
import 'package:slopcafe_ui/core/secure_storage.dart';
import 'package:slopcafe_ui/core/theme.dart';
import 'package:slopcafe_ui/l10n/app_localizations.dart';
import 'package:slopcafe_ui/screens/review_screen.dart';
import 'package:slopcafe_ui/widgets/scripted_notice.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

const _base = 'https://slopcafe.test';
const _scriptedMarker = 'SCRIPTED-BYTES-MUST-NOT-RENDER';
const _staticMarker = 'static-live-body';

void main() {
  group('classifying a version', () {
    Headers h(Map<String, List<String>> m) => Headers.fromMap(m);

    test('X-Script-Profile: scripted, in any case or spacing', () {
      expect(
        isScriptedServed(
          h({
            'x-script-profile': ['scripted'],
          }),
        ),
        isTrue,
      );
      expect(
        isScriptedServed(
          h({
            'X-Script-Profile': [' Scripted '],
          }),
        ),
        isTrue,
      );
    });

    test(
      'static, absent (pre-3.2.0) and unknown profiles are not scripted',
      () {
        expect(
          isScriptedServed(
            h({
              'x-script-profile': ['static'],
            }),
          ),
          isFalse,
        );
        expect(isScriptedServed(h({})), isFalse);
        expect(
          isScriptedServed(
            h({
              'x-script-profile': ['wasm'],
            }),
          ),
          isFalse,
        );
      },
    );

    test(
      'scriptedVersionNumbers reads script_profile from the history body',
      () {
        final body = {
          'current_ver': 3,
          'versions': [
            {'version_no': 3, 'script_profile': 'scripted'},
            {'version_no': 2, 'script_profile': 'static'},
            {'version_no': 1}, // pre-3.2.0 row: unlabelled
            'garbage',
            {'version_no': 'x', 'script_profile': 'scripted'},
          ],
        };
        expect(scriptedVersionNumbers(body), {3});
        expect(scriptedVersionNumbers(null), isEmpty);
        expect(scriptedVersionNumbers({'versions': 'nope'}), isEmpty);
      },
    );

    test('a cached body with a <script> element is treated as scripted', () {
      // The static sanitizer drops every <script>, so static stored bytes
      // never contain one.
      expect(cachedBodyMayBeScripted('<p>x</p><SCRIPT>1</SCRIPT>'), isTrue);
      expect(
        cachedBodyMayBeScripted('<p>&lt;script&gt; in prose</p>'),
        isFalse,
      );
    });

    test('viewer URLs: served view and pinned version', () {
      expect(scriptedViewerUrl('$_base/', 'abc'), '$_base/d/abc');
      expect(scriptedViewerUrl(_base, 'abc', version: 4), '$_base/d/abc/v/4');
    });
  });

  group('link schemes the surface may report', () {
    test('http(s), mailto and tel only', () {
      for (final ok in const [
        'https://x.test/a',
        'http://x.test',
        'mailto:a@b.test',
        'tel:+1555',
        'HTTPS://x.test',
      ]) {
        expect(isReportableLink(ok), isTrue, reason: ok);
      }
      for (final no in const [
        'file:///etc/passwd',
        'smb://host/share',
        'javascript:alert(1)',
        'data:text/html,<p>x',
        'intent://x#Intent;end',
        'slopcafe://open',
      ]) {
        expect(isReportableLink(no), isFalse, reason: no);
      }
    });
  });

  group('the io renderer', () {
    late _FakeWebViewPlatform platform;

    setUp(() {
      platform = _FakeWebViewPlatform();
      WebViewPlatform.instance = platform;
    });

    test('turns JavaScript off before the first load (U3)', () async {
      final jsOff = Completer<void>();
      platform.holdJavaScriptMode = jsOff;

      final renderer = DocumentRenderer(baseUrl: _base, onLinkTap: (_) {});
      final load = renderer.loadHtml('<p>x</p>');
      await pumpEventQueue();

      final controller = platform.controllers.single;
      expect(
        controller.loads,
        isEmpty,
        reason:
            'loadHtmlString went out while JavaScript was still being '
            'turned off. On WebKit that is two platform round trips, and a '
            'load in between would run with script enabled.',
      );

      jsOff.complete();
      await load;
      expect(controller.javaScriptMode, JavaScriptMode.disabled);
      expect(controller.loads, hasLength(1));
      expect(controller.events, ['js:disabled', 'load']);
    });

    test('does not load a document if JavaScript could not be turned off', () {
      platform.failJavaScriptMode = true;
      final renderer = DocumentRenderer(baseUrl: _base, onLinkTap: (_) {});
      expect(renderer.loadHtml('<p>x</p>'), throwsA(isA<StateError>()));
    });

    test(
      'refuses main-frame data: and unreportable schemes (U6, U7)',
      () async {
        final tapped = <String>[];
        final renderer = DocumentRenderer(
          baseUrl: _base,
          onLinkTap: tapped.add,
        );
        await renderer.loadHtml('<p>x</p>');
        final nav = platform.delegates.single.onNavigationRequest!;

        Future<NavigationDecision> go(String url, {bool main = true}) async =>
            await nav(NavigationRequest(url: url, isMainFrame: main));

        expect(await go('data:text/html,<p>x'), NavigationDecision.prevent);
        expect(
          await go('data:image/png;base64,AA', main: false),
          NavigationDecision.navigate,
        );
        expect(await go('file:///etc/passwd'), NavigationDecision.prevent);
        expect(await go('smb://evil.test/share'), NavigationDecision.prevent);
        expect(tapped, isEmpty, reason: 'refused schemes reach no screen');

        expect(
          await go('https://elsewhere.test/a'),
          NavigationDecision.prevent,
        );
        expect(tapped, ['https://elsewhere.test/a']);
      },
    );
  });

  group('the Review screen with a scripted head (U2)', () {
    late _FakeWebViewPlatform platform;

    setUp(() async {
      platform = _FakeWebViewPlatform();
      WebViewPlatform.instance = platform;
      FlutterSecureStorage.setMockInitialValues({});
      await SecureStorageService.instance.addInstance(
        baseUrl: _base,
        operatorToken: 'awh_test',
      );
    });

    Future<void> pumpReview(WidgetTester tester) async {
      final dio = Dio(BaseOptions(baseUrl: _base));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final path = options.path;
            if (path == '/d/doc1/v/2/raw') {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '<p>$_staticMarker</p>',
                  headers: Headers.fromMap({
                    'etag': ['"v2"'],
                    'x-script-profile': ['static'],
                  }),
                ),
              );
            }
            if (path == '/d/doc1/v/3/raw') {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: '<script>alert(1)</script><p>$_scriptedMarker</p>',
                  headers: Headers.fromMap({
                    'etag': ['"v3"'],
                    'x-script-profile': ['scripted'],
                  }),
                ),
              );
            }
            return handler.reject(
              DioException(
                requestOptions: options,
                response: Response(requestOptions: options, statusCode: 404),
              ),
            );
          },
        ),
      );

      final doc = DocumentListing(
        publicId: 'doc1',
        createdAt: DateTime(2026, 12, 1),
        updatedAt: DateTime(2026, 12, 2),
        createdByKind: 'agent',
        createdByName: 'test agent',
        tags: const [],
        status: 'active',
        visibility: 'public',
        currentVer: 3,
        publishedVer: 2,
        title: 'A gated doc',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [dioProvider.overrideWithValue(dio)],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: ReviewScreen(doc: doc),
          ),
        ),
      );
      // Let secure storage, both pane fetches and the renderer posture settle.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    testWidgets('scripted bytes never reach the WebView', (tester) async {
      await pumpReview(tester);

      final allLoads = platform.controllers.expand((c) => c.loads).toList();
      expect(
        allLoads.any((h) => h.contains(_scriptedMarker)),
        isFalse,
        reason: 'a scripted body was handed to loadHtmlString',
      );
      // The static live pane still renders normally, under the CSP.
      final live = allLoads.where((h) => h.contains(_staticMarker)).single;
      expect(live.startsWith(kDocumentCspMeta), isTrue);
    });

    testWidgets('shows the hand-off card and labels the approve', (
      tester,
    ) async {
      await pumpReview(tester);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      // The Latest tab is labelled before the operator flips to it.
      expect(find.byType(ScriptedBadge), findsWidgets);
      expect(find.text(l10n.reviewApproveScriptedHint(3)), findsOneWidget);

      await tester.tap(find.text(l10n.reviewTabLatest(3)));
      await tester.pump();
      expect(find.byType(ScriptedDocumentNotice), findsOneWidget);
      expect(find.text(l10n.scriptedNoticeOpen), findsOneWidget);

      // Approving is still possible, but its confirmation says what it is.
      await tester.tap(find.text(l10n.reviewPublishCta(3)));
      await tester.pumpAndSettle();
      expect(find.text(l10n.scriptedPublishWarning(3)), findsOneWidget);
    });
  });
}

// ---------------------------------------------------------------------------
// A minimal fake WebView platform: records what reaches the native side.
// ---------------------------------------------------------------------------

class _FakeWebViewPlatform extends WebViewPlatform {
  final controllers = <_FakeController>[];
  final delegates = <_FakeNavigationDelegate>[];

  /// When set, setJavaScriptMode does not complete until this does.
  Completer<void>? holdJavaScriptMode;
  bool failJavaScriptMode = false;

  @override
  PlatformWebViewController createPlatformWebViewController(
    PlatformWebViewControllerCreationParams params,
  ) {
    final c = _FakeController(params, this);
    controllers.add(c);
    return c;
  }

  @override
  PlatformNavigationDelegate createPlatformNavigationDelegate(
    PlatformNavigationDelegateCreationParams params,
  ) {
    final d = _FakeNavigationDelegate(params);
    delegates.add(d);
    return d;
  }

  @override
  PlatformWebViewWidget createPlatformWebViewWidget(
    PlatformWebViewWidgetCreationParams params,
  ) => _FakeWebViewWidget(params);
}

class _FakeController extends PlatformWebViewController {
  _FakeController(super.params, this.platform) : super.implementation();

  final _FakeWebViewPlatform platform;
  final loads = <String>[];
  final events = <String>[];
  JavaScriptMode? javaScriptMode;

  @override
  Future<void> setJavaScriptMode(JavaScriptMode javaScriptMode) async {
    if (platform.failJavaScriptMode) {
      throw StateError('platform refused to disable JavaScript');
    }
    await platform.holdJavaScriptMode?.future;
    this.javaScriptMode = javaScriptMode;
    events.add('js:${javaScriptMode.name}');
  }

  @override
  Future<void> setPlatformNavigationDelegate(
    PlatformNavigationDelegate handler,
  ) async {}

  @override
  Future<void> loadHtmlString(String html, {String? baseUrl}) async {
    loads.add(html);
    events.add('load');
  }
}

class _FakeNavigationDelegate extends PlatformNavigationDelegate {
  _FakeNavigationDelegate(super.params) : super.implementation();

  NavigationRequestCallback? onNavigationRequest;

  @override
  Future<void> setOnNavigationRequest(
    NavigationRequestCallback onNavigationRequest,
  ) async {
    this.onNavigationRequest = onNavigationRequest;
  }
}

class _FakeWebViewWidget extends PlatformWebViewWidget {
  _FakeWebViewWidget(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}
