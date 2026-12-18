import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../services/jellyfin/jellyfin_auth_service.dart';
import '../../services/jellyfin/jellyfin_client.dart';
import '../../services/jellyfin/jellyfin_models.dart';
import '../../theme/design_tokens.dart';
import '../glass/glass_dialog.dart';
import '../glass/glass_segmented.dart';
import '../ui/app_controls.dart';

enum _AuthMethod { quickConnect, password }

/// Modal dialog for configuring a Jellyfin server URL and authenticating via
/// Quick Connect (6-digit code) or Username + Password.
Future<bool?> showJellyfinConnectDialog(BuildContext context) {
  return showGlassDialog<bool>(
    context: context,
    builder: (_) => const JellyfinConnectDialog(),
  );
}

class JellyfinConnectDialog extends StatefulWidget {
  const JellyfinConnectDialog({super.key});

  @override
  State<JellyfinConnectDialog> createState() => _JellyfinConnectDialogState();
}

class _JellyfinConnectDialogState extends State<JellyfinConnectDialog> {
  final _urlController = TextEditingController();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();

  _AuthMethod _method = _AuthMethod.quickConnect;
  bool _probing = false;
  bool _signingIn = false;
  bool _loadingCode = false;
  bool _copied = false;
  String? _errorText;

  JellyfinProbeResult? _probe;
  JellyfinQuickConnectState? _quickConnect;
  Timer? _pollTimer;
  Timer? _copiedTimer;
  bool _pollInFlight = false;
  int _qcGeneration = 0;
  int _probeGeneration = 0;

  @override
  void initState() {
    super.initState();
    final active = context.read<JellyfinAuthService>().activeServer;
    if (active != null) {
      _urlController.text = active.baseUrl;
      _usernameController.text = active.username;
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _copiedTimer?.cancel();
    _urlController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _probeServer() async {
    final l10n = AppLocalizations.of(context)!;
    final auth = context.read<JellyfinAuthService>();
    final probeGen = ++_probeGeneration;
    final enteredUrl = _urlController.text;
    _stopQuickConnectPolling();

    setState(() {
      _probing = true;
      _errorText = null;
      _quickConnect = null;
    });

    try {
      final result = await auth.probeServer(enteredUrl);
      if (!mounted || probeGen != _probeGeneration) return;
      _urlController.text = result.normalizedUrl;
      setState(() {
        _probe = result;
        _probing = false;
        if (!result.quickConnectEnabled) {
          _method = _AuthMethod.password;
        }
      });
    } on JellyfinApiException catch (e) {
      if (!mounted || probeGen != _probeGeneration) return;
      setState(() {
        _probe = null;
        _probing = false;
        _errorText = e.localizedMessage(l10n);
      });
    }
  }

  void _stopQuickConnectPolling() {
    _qcGeneration++;
    _pollTimer?.cancel();
    _pollTimer = null;
    _pollInFlight = false;
  }

  Future<void> _startQuickConnect() async {
    final l10n = AppLocalizations.of(context)!;
    final probe = _probe;
    if (probe == null || !probe.quickConnectEnabled) return;
    final auth = context.read<JellyfinAuthService>();
    _stopQuickConnectPolling();
    final gen = _qcGeneration;

    setState(() {
      _loadingCode = true;
      _errorText = null;
      _copied = false;
    });

    try {
      final state = await auth.initiateQuickConnect(probe.normalizedUrl);
      if (!mounted || gen != _qcGeneration) return;
      setState(() {
        _quickConnect = state;
        _loadingCode = false;
      });
      _pollTimer = Timer.periodic(
        const Duration(milliseconds: 2500),
        (_) => unawaited(_pollQuickConnect()),
      );
    } on JellyfinApiException catch (e) {
      if (!mounted || gen != _qcGeneration) return;
      setState(() {
        _loadingCode = false;
        _errorText = e.localizedMessage(l10n);
      });
    }
  }

  Future<void> _pollQuickConnect() async {
    if (_pollInFlight || !mounted) return;
    final probe = _probe;
    final qc = _quickConnect;
    if (probe == null || qc == null || qc.secret.isEmpty) return;

    final gen = _qcGeneration;
    _pollInFlight = true;
    final l10n = AppLocalizations.of(context)!;
    final auth = context.read<JellyfinAuthService>();
    try {
      final next = await auth.checkQuickConnect(probe.normalizedUrl, qc.secret);
      if (!mounted || gen != _qcGeneration) return;
      setState(() => _quickConnect = next);
      if (next.authenticated) {
        _stopQuickConnectPolling();
        final completeGen = _qcGeneration;
        setState(() => _signingIn = true);
        try {
          await auth.completeQuickConnect(probe: probe, secret: next.secret);
          if (!mounted || completeGen != _qcGeneration) return;
          Navigator.of(context).pop(true);
        } on JellyfinApiException catch (e) {
          if (!mounted || completeGen != _qcGeneration) return;
          setState(() {
            _signingIn = false;
            _errorText = e.localizedMessage(l10n);
          });
        }
      }
    } on JellyfinApiException catch (e) {
      if (!mounted || gen != _qcGeneration) return;
      _stopQuickConnectPolling();
      setState(() {
        _signingIn = false;
        _errorText = e.localizedMessage(l10n);
      });
    } finally {
      if (gen == _qcGeneration) {
        _pollInFlight = false;
      }
    }
  }

  Future<void> _signInWithPassword() async {
    final l10n = AppLocalizations.of(context)!;
    var probe = _probe;
    if (probe == null) {
      await _probeServer();
      probe = _probe;
      if (probe == null || !mounted) return;
    }
    final username = _usernameController.text.trim();
    if (username.isEmpty) {
      setState(() => _errorText = l10n.jfErrUnauthorized);
      return;
    }

    setState(() {
      _signingIn = true;
      _errorText = null;
    });

    final auth = context.read<JellyfinAuthService>();
    try {
      await auth.loginWithPassword(
        probe: probe,
        username: username,
        password: _passwordController.text,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on JellyfinApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _signingIn = false;
        _errorText = e.localizedMessage(l10n);
      });
    }
  }

  void _copyCode(String code) {
    unawaited(Clipboard.setData(ClipboardData(text: code)));
    _copiedTimer?.cancel();
    setState(() => _copied = true);
    _copiedTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final t = context.tokens;
    final auth = context.watch<JellyfinAuthService>();
    final savedServers = auth.servers;
    final activeServer = auth.activeServer;

    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.xxl40,
        vertical: AppSpacing.xl24,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: AppSizes.dialogMaxWidth),
        child: GlassDialogSurface(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.lg,
                      AppSpacing.lg,
                      AppSpacing.lg,
                      AppSpacing.md12,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: AppSizes.control,
                              height: AppSizes.control,
                              decoration: BoxDecoration(
                                gradient: t.brandGradient,
                                borderRadius: BorderRadius.circular(
                                  AppRadii.button,
                                ),
                              ),
                              alignment: Alignment.center,
                              child: Icon(
                                Icons.dns_rounded,
                                size: 16,
                                color: t.badgeText,
                              ),
                            ),
                            const SizedBox(width: AppSpacing.md12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    l10n.jfConnectTitle,
                                    style: AppTypeScale.title.copyWith(
                                      color: t.textTitle,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    l10n.jfConnectSubtitle,
                                    style: AppTypeScale.caption.copyWith(
                                      color: t.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            AppIconButton(
                              icon: Icons.close_rounded,
                              size: AppSizes.controlSm,
                              onPressed: () => Navigator.of(context).pop(false),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.lg),
                        Text(
                          l10n.jfServerUrl,
                          style: AppTypeScale.caption.copyWith(
                            color: t.textSecondary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Row(
                          children: [
                            Expanded(
                              child: AppTextField(
                                controller: _urlController,
                                hint: l10n.jfServerUrlHint,
                                icon: Icons.link_rounded,
                                mono: true,
                                enabled: !_signingIn,
                                onChanged: (_) {
                                  _probeGeneration++;
                                  if (_probe != null || _probing) {
                                    _stopQuickConnectPolling();
                                    setState(() {
                                      _probe = null;
                                      _probing = false;
                                      _quickConnect = null;
                                      _loadingCode = false;
                                    });
                                  }
                                },
                                onSubmitted: _probing || _signingIn
                                    ? null
                                    : (_) => _probeServer(),
                              ),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            AppButton.primary(
                              label: _probing
                                  ? l10n.jfProbing
                                  : l10n.jfProbeServer,
                              onPressed: _probing || _signingIn
                                  ? null
                                  : _probeServer,
                            ),
                          ],
                        ),
                        if (_probe != null) ...[
                          const SizedBox(height: AppSpacing.md),
                          _VerifiedBanner(probe: _probe!),
                          const SizedBox(height: AppSpacing.lg),
                          GlassSegmented<_AuthMethod>(
                            value: _method,
                            onChanged: (next) {
                              if (_signingIn || next == _method) return;
                              if (next != _AuthMethod.quickConnect) {
                                _stopQuickConnectPolling();
                              }
                              setState(() {
                                _method = next;
                                _loadingCode = false;
                                _errorText = null;
                              });
                            },
                            items: [
                              GlassSegmentedItem(
                                value: _AuthMethod.quickConnect,
                                label: l10n.jfAuthQuickConnect,
                                icon: Icons.qr_code_2_rounded,
                              ),
                              GlassSegmentedItem(
                                value: _AuthMethod.password,
                                label: l10n.jfAuthPassword,
                                icon: Icons.password_rounded,
                              ),
                            ],
                          ),
                          const SizedBox(height: AppSpacing.md12),
                          if (_method == _AuthMethod.quickConnect)
                            _buildQuickConnectPane(l10n, t)
                          else
                            _buildPasswordPane(l10n),
                        ],
                        if (_errorText != null) ...[
                          const SizedBox(height: AppSpacing.md),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.md12,
                              vertical: AppSpacing.sm,
                            ),
                            decoration: BoxDecoration(
                              color: t.dangerSurface,
                              borderRadius: BorderRadius.circular(
                                AppRadii.button,
                              ),
                              border: Border.all(
                                color: t.danger.withValues(alpha: 0.35),
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.error_outline_rounded,
                                  size: 14,
                                  color: t.dangerText,
                                ),
                                const SizedBox(width: AppSpacing.sm),
                                Expanded(
                                  child: Text(
                                    _errorText!,
                                    style: AppTypeScale.caption.copyWith(
                                      color: t.dangerText,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        if (savedServers.isNotEmpty) ...[
                          const SizedBox(height: AppSpacing.lg),
                          AppGroupLabel(
                            l10n.jfSavedServers,
                            padding: const EdgeInsets.only(
                              bottom: AppSpacing.xs,
                            ),
                          ),
                          for (final srv in savedServers)
                            Padding(
                              padding: const EdgeInsets.only(
                                bottom: AppSpacing.xxs,
                              ),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: AppSpacing.md12,
                                  vertical: AppSpacing.sm,
                                ),
                                decoration: BoxDecoration(
                                  color: srv.id == activeServer?.id
                                      ? t.selectionFill
                                      : t.controlFill,
                                  borderRadius: BorderRadius.circular(
                                    AppRadii.button,
                                  ),
                                  border: Border.all(
                                    color: srv.id == activeServer?.id
                                        ? t.selectionStroke
                                        : t.stroke,
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 8,
                                      height: 8,
                                      decoration: BoxDecoration(
                                        color:
                                            srv.id == activeServer?.id &&
                                                auth.isAuthenticated
                                            ? t.success
                                            : t.textMuted,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                    const SizedBox(width: AppSpacing.sm),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            srv.name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: AppTypeScale.control
                                                .copyWith(
                                                  color: t.textTitle,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                          ),
                                          Text(
                                            '${srv.username} · ${srv.baseUrl}',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: t.monoSmall.copyWith(
                                              color: t.textMuted,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (srv.id != activeServer?.id)
                                      AppButton(
                                        label: l10n.jfSwitchServer,
                                        height: AppSizes.controlSm,
                                        onPressed: _signingIn
                                            ? null
                                            : () async {
                                                _probeGeneration++;
                                                _stopQuickConnectPolling();
                                                if (_probing || _loadingCode) {
                                                  setState(() {
                                                    _probing = false;
                                                    _loadingCode = false;
                                                  });
                                                }
                                                await auth.switchServer(srv.id);
                                                if (context.mounted &&
                                                    auth.isAuthenticated) {
                                                  Navigator.of(context)
                                                      .pop(true);
                                                }
                                              },
                                      ),
                                    const SizedBox(width: AppSpacing.xs),
                                    AppIconButton(
                                      icon: Icons.delete_outline_rounded,
                                      size: AppSizes.controlSm,
                                      tooltip: l10n.jfRemoveServer,
                                      onPressed: _signingIn
                                          ? null
                                          : () => auth.removeServer(srv.id),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              DialogActionBar(
                leading: activeServer != null
                    ? AppButton(
                        label: l10n.jfDisconnect,
                        kind: AppButtonKind.danger,
                        height: AppSizes.controlSm,
                        onPressed: _signingIn
                            ? null
                            : () async {
                                _stopQuickConnectPolling();
                                await auth.logoutActiveServer();
                                if (context.mounted) {
                                  Navigator.of(context).pop(false);
                                }
                              },
                      )
                    : null,
                children: [
                  AppButton(
                    label: l10n.windowClose,
                    onPressed: () => Navigator.of(context).pop(false),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildQuickConnectPane(AppLocalizations l10n, AppTokens t) {
    final probe = _probe!;
    if (!probe.quickConnectEnabled) {
      return Container(
        padding: const EdgeInsets.all(AppSpacing.md12),
        decoration: BoxDecoration(
          color: t.warningSurface,
          borderRadius: BorderRadius.circular(AppRadii.button),
          border: Border.all(color: t.warning.withValues(alpha: 0.30)),
        ),
        child: Row(
          children: [
            Icon(Icons.info_outline_rounded, size: 16, color: t.warningText),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                l10n.jfQuickConnectDisabled,
                style: AppTypeScale.caption.copyWith(color: t.warningText),
              ),
            ),
          ],
        ),
      );
    }

    final qc = _quickConnect;
    if (qc == null) {
      return Container(
        padding: const EdgeInsets.all(AppSpacing.lg),
        decoration: BoxDecoration(
          color: t.cardFill,
          borderRadius: BorderRadius.circular(AppRadii.card),
          border: Border.all(color: t.stroke),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                l10n.jfQuickConnectWaiting,
                style: AppTypeScale.caption.copyWith(color: t.textSecondary),
              ),
            ),
            const SizedBox(width: AppSpacing.md12),
            AppButton.primary(
              label: _loadingCode ? l10n.jfProbing : l10n.jfQuickConnectGetCode,
              icon: Icons.vpn_key_rounded,
              onPressed: _loadingCode || _signingIn ? null : _startQuickConnect,
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: t.cardFill,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: t.stroke),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.xl24,
              vertical: AppSpacing.md12,
            ),
            decoration: BoxDecoration(
              color: t.controlFill,
              borderRadius: BorderRadius.circular(AppRadii.field),
              border: Border.all(color: t.strokeStrong),
            ),
            child: SelectableText(
              qc.code,
              style: t.monoBody.copyWith(
                fontSize: AppTypeScale.sizeHeading,
                fontWeight: FontWeight.w700,
                letterSpacing: 4,
                color: t.textTitle,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            _signingIn ? l10n.jfSigningIn : l10n.jfQuickConnectWaiting,
            textAlign: TextAlign.center,
            style: AppTypeScale.caption.copyWith(color: t.textSecondary),
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AppButton(
                label: _copied
                    ? l10n.jfQuickConnectCopied
                    : l10n.jfQuickConnectCopy,
                icon: _copied ? Icons.check_rounded : Icons.copy_rounded,
                height: AppSizes.controlSm,
                onPressed: () => _copyCode(qc.code),
              ),
              const SizedBox(width: AppSpacing.sm),
              AppButton(
                label: l10n.jfQuickConnectRefresh,
                icon: Icons.refresh_rounded,
                height: AppSizes.controlSm,
                onPressed: _loadingCode || _signingIn
                    ? null
                    : _startQuickConnect,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPasswordPane(AppLocalizations l10n) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppTextField(
          controller: _usernameController,
          hint: l10n.jfUsername,
          icon: Icons.person_outline_rounded,
          enabled: !_signingIn,
        ),
        const SizedBox(height: AppSpacing.sm),
        AppTextField(
          controller: _passwordController,
          hint: l10n.jfPassword,
          icon: Icons.lock_outline_rounded,
          obscure: true,
          enabled: !_signingIn,
          onSubmitted: (_) => _signInWithPassword(),
        ),
        const SizedBox(height: AppSpacing.md),
        Align(
          alignment: Alignment.centerRight,
          child: AppButton.primary(
            label: _signingIn ? l10n.jfSigningIn : l10n.jfSignIn,
            icon: Icons.login_rounded,
            onPressed: _signingIn ? null : _signInWithPassword,
          ),
        ),
      ],
    );
  }
}

class _VerifiedBanner extends StatelessWidget {
  final JellyfinProbeResult probe;

  const _VerifiedBanner({required this.probe});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final t = context.tokens;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md12,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: t.successSurface,
        borderRadius: BorderRadius.circular(AppRadii.button),
        border: Border.all(color: t.success.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(Icons.check_circle_rounded, size: 15, color: t.successText),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              l10n.jfServerVerified(
                probe.systemInfo.serverName,
                probe.systemInfo.version,
              ),
              style: AppTypeScale.caption.copyWith(
                color: t.successText,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
