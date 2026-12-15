import 'package:flutter/material.dart';

import '../core/design/tokens.dart';
import '../core/design/typography.dart';
import '../l10n/l10n.dart';
import 'app_button.dart';
import 'pill.dart';

/// What the Reader and the Review panes paint **instead of** a scripted
/// document's body.
///
/// The app renders every document from a string, through its own
/// JavaScript-off surface. That is the right posture for static documents and
/// the wrong one for a scripted version: its bytes would arrive with none of
/// the isolation the backend gives them (per-document origin, sandbox, CSP),
/// and the contract says a client like this one "must never inject a
/// `scripted` version's bytes into its own DOM" (QL-871 U2). So the bytes never
/// reach the renderer or the cache, and the operator gets this card and a way
/// to the viewer, where the scripts run where they were designed to.
///
/// A Flutter widget rather than an HTML notice loaded into the surface, on
/// purpose: an "open" link inside a rendered notice would travel through the
/// document surface's link handling, which resolves on-platform `/d/…` URLs
/// back into a new Reader — the opposite of handing off.
class ScriptedDocumentNotice extends StatelessWidget {
  const ScriptedDocumentNotice({
    super.key,
    required this.version,
    required this.onOpenInViewer,
  });

  /// The version the server said it served with `X-Script-Profile: scripted`.
  final int version;

  /// Opens the document's viewer page outside the app. Null disables the
  /// button (no base URL to build one from).
  final VoidCallback? onOpenInViewer;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final l10n = context.l10n;
    return ColoredBox(
      color: c.bg,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: c.surface,
                border: Border.all(color: c.line),
                borderRadius: BorderRadius.circular(AppRadii.lg),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.code, size: 20, color: c.honeyD),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          l10n.scriptedNoticeTitle,
                          style: AppText.titleSerif.copyWith(
                            fontSize: 20,
                            color: c.text,
                          ),
                        ),
                      ),
                      const ScriptedBadge(),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    l10n.scriptedNoticeBody(version),
                    style: AppText.body.copyWith(color: c.textDim),
                  ),
                  const SizedBox(height: 18),
                  AppButton(
                    l10n.scriptedNoticeOpen,
                    icon: Icons.open_in_new,
                    variant: AppBtnVariant.primary,
                    expand: true,
                    onPressed: onOpenInViewer,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The "SCRIPTED" badge, one spelling for every surface that labels a version
/// (version history rows, the Review tabs, the notice above).
class ScriptedBadge extends StatelessWidget {
  const ScriptedBadge({super.key, this.small = true});

  final bool small;

  @override
  Widget build(BuildContext context) => Pill(
    context.l10n.scriptedBadge,
    tone: PillTone.honey,
    icon: Icons.code,
    small: small,
  );
}

/// The body of the publish confirmation, shared by the Reader's version history
/// and the Review screen's approve so the two say the same thing.
///
/// A static version gets exactly the sentence it always did. A scripted one
/// gets the badge and a warning first: publishing is how a scripted version
/// reaches readers, its JavaScript runs for every one of them, and this app
/// has shown the operator a notice, not the document (QL-871 U2).
class PublishConfirmBody extends StatelessWidget {
  const PublishConfirmBody({
    super.key,
    required this.version,
    this.scripted = false,
  });

  final int version;
  final bool scripted;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final consequence = Text(l10n.publishVersionBody(version));
    if (!scripted) return consequence;
    final c = context.colors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const ScriptedBadge(small: false),
        const SizedBox(height: 10),
        Text(
          l10n.scriptedPublishWarning(version),
          style: AppText.body.copyWith(
            color: c.honeyD,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 10),
        consequence,
      ],
    );
  }
}

/// The viewer URL for [publicId] on [baseUrl]: `/d/:id` for the served view,
/// `/d/:id/v/:n` for a pinned version (the backend's framed version shell).
///
/// Built here rather than in each screen so the Reader and Review hand off to
/// the same place for the same version.
String scriptedViewerUrl(String baseUrl, String publicId, {int? version}) {
  final base = baseUrl.endsWith('/')
      ? baseUrl.substring(0, baseUrl.length - 1)
      : baseUrl;
  final id = Uri.encodeComponent(publicId);
  return version == null ? '$base/d/$id' : '$base/d/$id/v/$version';
}
