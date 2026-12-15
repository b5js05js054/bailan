import 'dart:async';

import 'package:flutter/material.dart';

import '../../ide/ide_button.dart';
import '../../ide/ide_dialog.dart';
import '../../l10n/l10n.dart';
import '../../models/bailan_relay.dart';
import '../../models/bailan_shop.dart';
import '../../theme/app_theme.dart';
import 'settings_widgets.dart';

/// The shop lives only on the signed-in account page. No requests until opened.
class BailanShop extends StatefulWidget {
  const BailanShop({super.key, required this.relay});

  final BailanRelay relay;

  @override
  State<BailanShop> createState() => _BailanShopState();
}

class _BailanShopState extends State<BailanShop> {
  bool _open = false;
  bool _loading = false;
  bool _failed = false;
  bool _unknown = false;
  int? _buying;
  ShopCatalog? _catalog;
  List<ShopOrder> _orders = const [];
  ShopReceipt? _receipt;

  bool get _busy => _loading || _buying != null || widget.relay.busy;

  void _toggle() {
    setState(() {
      _open = !_open;
      _catalog = null;
      _orders = const [];
      _receipt = null;
      _failed = _unknown = false;
    });
    if (_open) unawaited(_reload());
  }

  // Retry reads only, keeping the purchase result even if a refresh fails.
  Future<void> _reload() async {
    if (_loading) return;
    setState(() => _loading = true);
    ShopCatalog? catalog;
    List<ShopOrder>? orders;
    try {
      await Future.wait<void>([
        widget.relay.shopCatalog().then((value) => catalog = value),
        widget.relay.shopOrders().then((value) => orders = value),
      ]);
    } on Exception {
      // Keep the successful half, but don't sell from a stale catalog.
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      _failed = catalog == null || orders == null;
      _catalog = catalog;
      _orders = orders ?? const [];
      if (orders != null) _unknown = false;
    });
  }

  String _money(num value) {
    final currency = _catalog?.currency ?? '';
    final unit = currency.isEmpty ? widget.relay.currency : currency;
    final rounded = value.toStringAsFixed(2);
    // Don't round a fractional price down in a payment confirmation.
    final amount = num.parse(rounded) == value ? rounded : value.toString();
    return '$amount $unit'.trimRight();
  }

  Future<void> _buy(ShopProduct product, {bool byCode = false}) async {
    if (_busy || _unknown || _failed) return;
    final l = context.l10n;
    final relay = widget.relay;
    String? code;
    if (byCode) {
      final result = await showIdeInputDialog(
        context,
        type: IdeDialogType.question,
        message: product.name,
        detail: l.bailanShopByCode,
        inputs: [IdeDialogInput(placeholder: l.bailanShopCode, obscure: true)],
        buttons: [l.bailanShopRedeem],
      );
      code = result?.values.first.trim();
      if (code == null || code.isEmpty) return;
    } else {
      final choice = await showIdeDialog(
        context,
        type: IdeDialogType.question,
        message: l.bailanShopCharge(product.name, _money(product.price)),
        detail: relay.email,
        buttons: [l.bailanShopConfirm],
      );
      if (choice != 0) return;
    }
    if (!mounted || !relay.signedIn || _busy) return;
    setState(() {
      _buying = product.id;
      _receipt = null;
    });
    try {
      final result = await relay.buyPack(product.id, code: code);
      if (!mounted) return;
      setState(() => _receipt = result);
      if (result.ok) await _reload();
    } on Exception {
      if (mounted) setState(() => _unknown = true);
    } finally {
      if (mounted) setState(() => _buying = null);
    }
  }

  Widget _product(ShopProduct item) {
    final l = context.l10n;
    final relay = widget.relay;
    final insufficient =
        relay.billingEnabled && (relay.balance ?? 0) < item.price;
    final disabled = _busy || _unknown || _failed;
    return SettingsRow(
      label: item.name,
      description: [
        l.bailanShopDays(item.days),
        if (item.description.isNotEmpty) item.description,
        if (insufficient) l.bailanShopInsufficient,
      ].join(' · '),
      trailing: Wrap(
        spacing: 8,
        runSpacing: 6,
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            _money(item.price),
            style: SettingsText.label.copyWith(fontWeight: FontWeight.w600),
          ),
          IdeButton(
            label: l.bailanShopBuy,
            spinning: _buying == item.id,
            onPressed: disabled || insufficient ? null : () => _buy(item),
          ),
          IdeButton(
            label: l.bailanShopByCode,
            secondary: true,
            onPressed: disabled ? null : () => _buy(item, byCode: true),
          ),
        ],
      ),
    );
  }

  Widget _order(ShopOrder order) {
    final l = context.l10n;
    return Row(
      children: [
        Expanded(child: Text(order.name, style: SettingsText.label)),
        const SizedBox(width: 12),
        Flexible(
          child: Text(
            [
              order.byCard ? l.bailanShopCode : l.channelAccountBalance,
              _money(order.amount),
              if (order.refunded) l.bailanShopRefunded,
            ].join(' · '),
            textAlign: TextAlign.end,
            style: SettingsText.description,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final receipt = _receipt;
    return SettingsCard(
      children: [
        SettingsRow(
          label: l.bailanShopTitle,
          below: [
            if (receipt != null)
              Text(
                receipt.message.isNotEmpty
                    ? receipt.message
                    : receipt.ok
                    ? l.bailanShopSuccess
                    : l.bailanShopRejected,
                style: SettingsText.description.copyWith(
                  color: receipt.ok ? AppColors.added : AppColors.caution,
                ),
              ),
          ],
          trailing: IdeButton(
            label: _open ? l.bailanShopClose : l.bailanShopOpen,
            secondary: true,
            spinning: _loading,
            onPressed: _busy ? null : _toggle,
          ),
        ),
        if (_open) ...[
          if (_failed || _unknown)
            SettingsRow(
              label: _unknown
                  ? l.bailanShopUnknown
                  : receipt?.ok == true
                  ? l.bailanShopSyncError
                  : l.bailanShopLoadError,
              trailing: IdeButton(
                label: l.bailanShopRetry,
                secondary: true,
                onPressed: _busy ? null : _reload,
              ),
            ),
          if (_catalog case final catalog?) ...[
            if (catalog.products.isEmpty) SettingsRow(label: l.bailanShopEmpty),
            for (final product in catalog.products) _product(product),
          ],
          if (_orders.isNotEmpty)
            SettingsRow(
              label: l.bailanShopOrders,
              below: [for (final order in _orders.take(5)) _order(order)],
            ),
        ],
      ],
    );
  }
}
