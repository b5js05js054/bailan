import 'dart:async';

import 'package:flutter/material.dart';

import '../../ide/ide_button.dart';
import '../../ide/ide_dialog.dart';
import '../../ide/ide_menu.dart';
import '../../l10n/l10n.dart';
import '../../models/bailan_relay.dart';
import '../../models/model_provider.dart';
import '../../models/model_providers.dart';
import '../../workspace/editor_launcher.dart' show openExternal;
import 'bailan_shop.dart';
import 'settings_dropdown.dart';
import 'settings_widgets.dart';

/// The desktop account is the only place where the model catalog is managed.
class BailanAccountPage extends StatelessWidget {
  const BailanAccountPage({super.key, required this.store});
  final ModelProviders store;
  BailanRelay get relay => store.relay!;

  Future<void> _connect(BuildContext context) async {
    final l = context.l10n;
    if (relay.origin.scheme == 'http') {
      final choice = await showIdeDialog(
        context,
        message: l.bailanConnection,
        detail: '${relay.origin}\n\n${l.bailanHttpWarning}',
        buttons: [l.bailanAccept],
      );
      if (choice != 0 || !context.mounted) return;
    }
    await relay.signIn(acceptHttp: relay.origin.scheme == 'http');
  }

  Future<void> _enter(
    BuildContext context,
    String action,
    Future<void> Function(String) submit,
  ) async {
    final result = await showIdeInputDialog(
      context,
      message: action,
      detail: relay.email,
      type: IdeDialogType.question,
      inputs: [IdeDialogInput(placeholder: action, obscure: true)],
      buttons: [action],
    );
    if (result == null ||
        result.values.first.trim().isEmpty ||
        !context.mounted) {
      return;
    }
    await submit(result.values.first);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final l = context.l10n;
      final current = store.resolve(store.defaultModel)?.$2;
      final currentLabel = current == null
          ? null
          : relay.provider!.labelOf(current);
      final signedIn = relay.signedIn;
      final expires = relay.planExpires?.toLocal();
      final plan = relay.planActive ? l.bailanPlan : l.bailanWallet;
      final connection = relay.origin.scheme == 'http'
          ? ' · ${l.bailanConnection}'
          : '';
      return SettingsPage(
        title: l.settingsSectionModels,
        description: l.bailanAccountHint,
        children: [
          SettingsCard(
            children: [
              SettingsRow(
                label:
                    relay.email ??
                    (relay.signingIn
                        ? l.bailanWaiting
                        : l.channelAccountSignedOut),
                description: '${relay.origin.host}$connection',
                trailing: relay.signingIn
                    ? IdeButton(
                        label: l.commonCancel,
                        secondary: true,
                        onPressed: relay.cancelSignIn,
                      )
                    : signedIn
                    ? IdeButton(
                        label: l.channelAccountSignOut,
                        secondary: true,
                        onPressed: relay.busy ? null : relay.signOut,
                      )
                    : IdeButton(
                        label: l.bailanSignIn,
                        spinning: relay.busy,
                        onPressed: relay.busy ? null : () => _connect(context),
                      ),
              ),
              if (relay.error case final message?)
                SettingsRow(label: l.channelAccountFailed(message)),
              if (signedIn) ...[
                SettingsRow(
                  label: l.channelAccountBalance,
                  description: relay.balance == null
                      ? '—'
                      : '${relay.balance} ${relay.currency}',
                  trailing: IdeButton(
                    label: l.bailanRedeem,
                    secondary: true,
                    onPressed: relay.busy || relay.balance == null
                        ? null
                        : () => _enter(context, l.bailanRedeem, relay.redeem),
                  ),
                ),
                SettingsRow(
                  label: plan,
                  description: relay.planActive && expires != null
                      ? MaterialLocalizations.of(context)
                            .formatMediumDate(expires)
                      : null,
                  trailing: IdeButton(
                    label: l.bailanActivate,
                    onPressed: relay.busy
                        ? null
                        : () =>
                              _enter(context, l.bailanActivate, relay.activate),
                  ),
                ),
                SettingsRow(
                  label: l.bailanCenter,
                  trailing: IdeButton(
                    label: l.channelAccountOpenSite,
                    secondary: true,
                    onPressed: () =>
                        unawaited(openExternal(relay.accountPage.toString())),
                  ),
                ),
              ],
            ],
          ),
          if (signedIn) BailanShop(relay: relay, key: ObjectKey(relay)),
          if (signedIn)
            SettingsCard(
              children: [
                SettingsRow(
                  label: l.channelAccountDefaultModel,
                  description: current == null && !relay.busy
                      ? l.bailanEmpty
                      : null,
                  trailing: current == null
                      ? null
                      : SettingsDropdown(
                          current: currentLabel!,
                          width: 240,
                          semanticLabel:
                              '${l.channelAccountDefaultModel}: $currentLabel',
                          entries: () => [
                            for (final model in relay.provider!.enabledModels)
                              IdeMenuAction(
                                relay.provider!.labelOf(model),
                                checked: model.id == current.id,
                                onSelected: () => unawaited(
                                  store.setDefaultModel(
                                    modelRef(BailanRelay.id, model.id),
                                  ),
                                ),
                              ),
                          ],
                        ),
                ),
                SettingsRow(
                  label: l.channelAccountRefresh,
                  trailing: IdeButton(
                    label: l.bailanRetry,
                    secondary: true,
                    spinning: relay.busy,
                    onPressed: relay.busy ? null : relay.refresh,
                  ),
                ),
              ],
            ),
        ],
      );
    },
  );
}
