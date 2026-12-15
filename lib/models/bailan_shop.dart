/// Display fields only. Issued card codes are never kept in shop state.
typedef ShopProduct = ({
  int id,
  String name,
  String description,
  int days,
  num price,
});
typedef ShopCatalog = ({String currency, List<ShopProduct> products});
typedef ShopOrder = ({String name, num amount, bool byCard, bool refunded});
typedef ShopReceipt = ({bool ok, String message});

ShopCatalog parseShopCatalog(Map<String, dynamic> data) {
  final items = data['items'];
  if (items is! List) throw const FormatException();
  final products = <ShopProduct>[];
  for (final row in items) {
    if (row case {'enabled': false}) continue;
    if (row
        case {
          'id': final int id,
          'name': final String name,
          'duration_days': final int days,
          'price': final num price,
        }
        when id > 0 &&
            days > 0 &&
            name.trim().isNotEmpty &&
            price.isFinite &&
            price >= 0) {
      products.add((
        id: id,
        name: name,
        description: row['description'] is String
            ? row['description'] as String
            : '',
        days: days,
        price: price,
      ));
    } else {
      throw const FormatException();
    }
  }
  final currency = data['currency'];
  return (currency: currency is String ? currency : '', products: products);
}

List<ShopOrder> parseShopOrders(Map<String, dynamic> data) {
  final items = data['items'];
  if (items is! List) throw const FormatException();
  final orders = <ShopOrder>[];
  for (final row in items) {
    if (row
        case {
          'product_name': final String name,
          'pay_method': final String method,
          'amount': final num amount,
        }
        when (method == 'balance' || method == 'card') &&
            amount.isFinite &&
            amount >= 0) {
      orders.add((
        name: name,
        amount: amount,
        byCard: method == 'card',
        refunded: row['refunded'] == true,
      ));
    } else {
      throw const FormatException();
    }
  }
  return orders;
}
