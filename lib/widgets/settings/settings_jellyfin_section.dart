import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../services/jellyfin/jellyfin_auth_service.dart';
import '../../theme/design_tokens.dart';
import '../glass/glass_segmented.dart';
import '../library/jellyfin_connect_dialog.dart';
import '../ui/app_controls.dart';
import 'settings_controls.dart';

/// Settings → Jellyfin section (`jellyfin-library-spec.md`).
///
/// Row 1: Server connection management | Default transcoding bitrate & auto-play.
/// Row 2: Decoding engine (Phase 1 active HLS + Phase 2 Local HWAccel placeholder).
class JellyfinSection extends StatelessWidget {
  const JellyfinSection({super.key});

  @override
  Widget build(BuildContext context) {
    return const SettingsPage(
      children: [
        SettingsColumns(
          equalHeight: true,
          left: _ServerConnectionCard(),
          right: _PlaybackPreferencesCard(),
        ),
        SizedBox(height: AppSpacing.lg),
        _DecodingEngineCard(),
      ],
    );
  }
}

class _ServerConnectionCard extends StatelessWidget {
  const _ServerConnectionCard();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final t = context.tokens;
    final auth = context.watch<JellyfinAuthService>();
    final server = auth.activeServer;
    final status = auth.connectionState;

    final badge = switch (status) {
      JellyfinConnectionState.connected when server != null => AppTag(
        label: l10n.jfBadgeActive,
        color: t.success,
      ),
      JellyfinConnectionState.sessionExpired => AppTag(
        label: l10n.jfSessionExpiredShort,
        color: t.warning,
      ),
      _ => AppTag.neutral(l10n.jfNotConnected),
    };

    return SettingsRowsCard(
      header: SettingsCardHeader(l10n.jfSettingsServerCard, badge: badge),
      footerDivider: false,
      footer: Row(
        children: [
          SettingsMiniButton(
            server == null ? l10n.jfConnectServer : l10n.jfSwitchServer,
            icon: Icons.dns_rounded,
            accent: true,
            onPressed: () => showJellyfinConnectDialog(context),
          ),
          if (server != null) ...[
            const SizedBox(width: AppSpacing.sm),
            SettingsMiniButton(
              l10n.jfDisconnect,
              onPressed: () => auth.logoutActiveServer(),
            ),
          ],
        ],
      ),
      children: [
        SettingsRow(
          leading: SettingsRowIcon(
            Icons.live_tv_rounded,
            tint: server != null && auth.isAuthenticated
                ? t.success
                : t.textMuted,
          ),
          title: server?.name ?? l10n.jfServerTitle,
          subtitle: server == null
              ? l10n.jfNotConnected
              : '${server.username} · ${server.baseUrl}',
          trailing: [
            if (server != null && server.serverVersion.isNotEmpty)
              AppTag.neutral('v${server.serverVersion}', mono: true),
          ],
        ),
      ],
    );
  }
}

class _PlaybackPreferencesCard extends StatelessWidget {
  const _PlaybackPreferencesCard();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final auth = context.watch<JellyfinAuthService>();
    final prefs = auth.playbackPrefs;

    return SettingsRowsCard(
      header: SettingsCardHeader(l10n.jfSettingsPlaybackCard),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.jfSettingsMaxBitrate,
                style: AppTypeScale.body.copyWith(
                  color: context.tokens.textTitle,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              GlassSegmented<int>(
                value: prefs.maxStreamingBitrate,
                onChanged: (bps) => auth.updatePlaybackPrefs(
                  prefs.copyWith(maxStreamingBitrate: bps),
                ),
                items: [
                  GlassSegmentedItem(
                    value: 40000000,
                    label: l10n.jfPlayerQualityOriginalLimit,
                  ),
                  GlassSegmentedItem(
                    value: 20000000,
                    label: l10n.jfPlayerQuality20M,
                  ),
                  GlassSegmentedItem(
                    value: 8000000,
                    label: l10n.jfPlayerQuality8M,
                  ),
                  GlassSegmentedItem(
                    value: 4000000,
                    label: l10n.jfPlayerQuality4M,
                  ),
                ],
              ),
            ],
          ),
        ),
        SettingsToggleRow(
          label: l10n.jfSettingsAutoNextEpisode,
          subtitle: l10n.jfSettingsAutoNextEpisodeHint,
          value: prefs.autoPlayNextEpisode,
          onChanged: (v) =>
              auth.updatePlaybackPrefs(prefs.copyWith(autoPlayNextEpisode: v)),
        ),
        SettingsToggleRow(
          label: l10n.jfSettingsAutoNextPart,
          subtitle: l10n.jfSettingsAutoNextPartHint,
          value: prefs.autoPlayNextPart,
          onChanged: (v) =>
              auth.updatePlaybackPrefs(prefs.copyWith(autoPlayNextPart: v)),
        ),
      ],
    );
  }
}

class _DecodingEngineCard extends StatelessWidget {
  const _DecodingEngineCard();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final t = context.tokens;

    return SettingsRowsCard(
      header: SettingsCardHeader(
        l10n.jfSettingsDecodingCard,
        trailing: SettingsSoonTag(l10n.comingSoon),
      ),
      footer: SettingsFootnote(l10n.jfSettingsDecodingFootnote),
      children: [
        SettingsRow(
          leading: SettingsRowIcon(Icons.cloud_done_outlined, tint: t.success),
          title: l10n.jfSettingsPhase1Mode,
          subtitle: l10n.jfSettingsPhase1ModeSub,
          subtitleMono: false,
          trailing: [AppTag(label: l10n.jfBadgeActive, color: t.success)],
        ),
        SettingsPlaceholder(
          child: SettingsRow(
            leading: SettingsRowIcon(Icons.memory_rounded, tint: t.ai),
            title: l10n.jfSettingsPhase2Mode,
            subtitle: l10n.jfSettingsPhase2ModeSub,
            subtitleMono: false,
            trailing: [SettingsSoonTag(l10n.comingSoon)],
          ),
        ),
      ],
    );
  }
}
