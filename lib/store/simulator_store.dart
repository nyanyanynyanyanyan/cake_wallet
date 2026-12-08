import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:mobx/mobx.dart';
import 'package:shared_preferences/shared_preferences.dart';

// A fake transaction for display in the history list
class SimulatedTransaction {
  SimulatedTransaction({
    required this.id,
    required this.amount,
    required this.type,
    required this.date,
    this.note = '',
    this.address = '',
    this.fee = 0,
  });

  final String id;
  final double amount; // positive = receive, negative = send
  final String type; // 'receive' | 'send'
  final DateTime date;
  final String note;
  final String address;
  final double fee;

  Map<String, dynamic> toJson() => {
        'id': id,
        'amount': amount,
        'type': type,
        'date': date.toIso8601String(),
        'note': note,
        'address': address,
        'fee': fee,
      };

  factory SimulatedTransaction.fromJson(Map<String, dynamic> j) => SimulatedTransaction(
        id: j['id'] as String,
        amount: (j['amount'] as num).toDouble(),
        type: j['type'] as String,
        date: DateTime.parse(j['date'] as String),
        note: j['note'] as String? ?? '',
        address: j['address'] as String? ?? '',
        fee: (j['fee'] as num?)?.toDouble() ?? 0,
      );
}

class SimulatorStore {
  static const _keyEnabled = 'simulator_enabled';
  static const _keyAmount = 'simulator_xmr_amount';
  static const _keyTxs = 'simulator_transactions';
  static const _keyGenerateMatchingHistory = 'simulator_generate_matching_history';
  static const _keyHistoryTransactionCount = 'simulator_history_transaction_count';
  static const _keyHistorySpreadDays = 'simulator_history_spread_days';
  static const _keyIncludeSentTransactions = 'simulator_include_sent_transactions';
  static const int _xmrAtomicScale = 1000000000000;

  // ── State ────────────────────────────────────────────────────────────────

  final Observable<bool> _isEnabled = Observable(false);

  bool get isEnabled => _isEnabled.value;
  set isEnabled(bool value) => _isEnabled.value = value;

  final Observable<double> _simulatedXmrAmount = Observable(0.0);

  double get simulatedXmrAmount => _simulatedXmrAmount.value;
  set simulatedXmrAmount(double value) => _simulatedXmrAmount.value = value;

  final Observable<bool> _generateMatchingHistory = Observable(false);
  bool get generateMatchingHistory => _generateMatchingHistory.value;

  final Observable<int> _historyTransactionCount = Observable(8);
  int get historyTransactionCount => _historyTransactionCount.value;

  final Observable<int> _historySpreadDays = Observable(60);
  int get historySpreadDays => _historySpreadDays.value;

  final Observable<bool> _includeSentTransactions = Observable(true);
  bool get includeSentTransactions => _includeSentTransactions.value;

  final Observable<double?> _simulatedXmrPrice = Observable(null);
  String? _priceCurrency;
  DateTime? _lastPriceFetch;
  Timer? _priceRefreshTimer;

  double? get simulatedXmrPrice => _simulatedXmrPrice.value;

  String? get simulatedPriceCurrency => _priceCurrency;

  void startXmrPriceRefresh(String fiatCurrency) {
    _priceRefreshTimer?.cancel();
    refreshXmrPrice(fiatCurrency);
    _priceRefreshTimer = Timer.periodic(
      const Duration(seconds: 60),
      (_) => refreshXmrPrice(fiatCurrency),
    );
  }

  void stopXmrPriceRefresh() {
    _priceRefreshTimer?.cancel();
    _priceRefreshTimer = null;
  }

  Future<void> refreshXmrPrice(String fiatCurrency) async {
    final currency = fiatCurrency.toUpperCase();
    if (currency.isEmpty) return;

    if (_priceCurrency != currency) {
      _priceCurrency = currency;
      _simulatedXmrPrice.value = null;
      _lastPriceFetch = null;
    }

    final lastFetch = _lastPriceFetch;
    if (lastFetch != null && DateTime.now().difference(lastFetch).inSeconds < 60) {
      return;
    }

    _lastPriceFetch = DateTime.now();
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final uri = Uri.https('api.coinpaprika.com', '/v1/tickers/xmr-monero', {
        'quotes': currency,
      });
      final request = await client.getUrl(uri);
      final response = await request.close().timeout(const Duration(seconds: 15));
      if (response.statusCode != HttpStatus.ok) return;

      final body = await response.transform(utf8.decoder).join();
      final ticker = jsonDecode(body) as Map<String, dynamic>;
      final quotes = ticker['quotes'] as Map<String, dynamic>?;
      final quote = quotes?[currency] as Map<String, dynamic>?;
      final price = (quote?['price'] as num?)?.toDouble();
      if (price != null && price.isFinite && price > 0 && _priceCurrency == currency) {
        _simulatedXmrPrice.value = price;
      }
    } catch (_) {
      // A failed demo-price lookup leaves the last known price in place.
    } finally {
      client.close(force: true);
    }
  }

  final ObservableList<SimulatedTransaction> transactions = ObservableList<SimulatedTransaction>();

  // ── Load / Save ──────────────────────────────────────────────────────────

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    isEnabled = prefs.getBool(_keyEnabled) ?? false;
    simulatedXmrAmount = prefs.getDouble(_keyAmount) ?? 0.0;
    _generateMatchingHistory.value = prefs.getBool(_keyGenerateMatchingHistory) ?? false;
    _historyTransactionCount.value = prefs.getInt(_keyHistoryTransactionCount) ?? 8;
    _historySpreadDays.value = prefs.getInt(_keyHistorySpreadDays) ?? 60;
    _includeSentTransactions.value = prefs.getBool(_keyIncludeSentTransactions) ?? true;
    final raw = prefs.getString(_keyTxs);
    if (raw != null) {
      final list = jsonDecode(raw) as List<dynamic>;
      transactions.addAll(
        list.map((e) => SimulatedTransaction.fromJson(e as Map<String, dynamic>)),
      );
    }
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyEnabled, isEnabled);
    await prefs.setDouble(_keyAmount, simulatedXmrAmount);
    await prefs.setBool(_keyGenerateMatchingHistory, generateMatchingHistory);
    await prefs.setInt(_keyHistoryTransactionCount, historyTransactionCount);
    await prefs.setInt(_keyHistorySpreadDays, historySpreadDays);
    await prefs.setBool(_keyIncludeSentTransactions, includeSentTransactions);
    await prefs.setString(
      _keyTxs,
      jsonEncode(transactions.map((t) => t.toJson()).toList()),
    );
  }

  // ── Actions ──────────────────────────────────────────────────────────────

  Future<void> setEnabled(bool value) async {
    isEnabled = value;
    await _save();
  }

  Future<void> setAmount(double amount) async {
    simulatedXmrAmount = amount;
    if (generateMatchingHistory) _replaceWithMatchingHistory();
    await _save();
  }

  Future<void> setGenerateMatchingHistory(bool value) async {
    _generateMatchingHistory.value = value;
    if (value) _replaceWithMatchingHistory();
    await _save();
  }

  void updateHistoryTransactionCount(int value) {
    _historyTransactionCount.value = value.clamp(1, 50).toInt();
  }

  void updateHistorySpreadDays(int value) {
    _historySpreadDays.value = value.clamp(1, 365).toInt();
  }

  Future<void> applyHistoryOptions() async {
    if (generateMatchingHistory) _replaceWithMatchingHistory();
    await _save();
  }

  Future<void> setIncludeSentTransactions(bool value) async {
    _includeSentTransactions.value = value;
    if (generateMatchingHistory) _replaceWithMatchingHistory();
    await _save();
  }

  void _replaceWithMatchingHistory() {
    final random = Random();
    final count = historyTransactionCount.clamp(1, 50).toInt();
    final target = BigInt.from((simulatedXmrAmount * _xmrAtomicScale).round());
    final movements = <BigInt>[];

    if (!includeSentTransactions) {
      var remaining = target;
      for (var i = 0; i < count - 1; i++) {
        final share = remaining * BigInt.from(random.nextInt(800000) + 1) ~/ BigInt.from(1000000);
        movements.add(share);
        remaining -= share;
      }
      movements.add(remaining);
    } else if (count == 1) {
      movements.add(target);
    } else {
      final buffer =
          target > BigInt.zero ? (target ~/ BigInt.from(5)) : BigInt.from(_xmrAtomicScale ~/ 10);
      var runningBalance = target + (buffer == BigInt.zero ? BigInt.one : buffer);
      movements.add(runningBalance);

      for (var i = 1; i < count - 1; i++) {
        final shouldSend = random.nextBool();
        if (shouldSend) {
          final excess = runningBalance - target;
          var sent = excess * BigInt.from(random.nextInt(500000) + 1) ~/ BigInt.from(1000000);
          if (sent == BigInt.zero) sent = BigInt.one;
          movements.add(-sent);
          runningBalance -= sent;
        } else {
          final basis = target > BigInt.zero ? target : BigInt.from(_xmrAtomicScale ~/ 10);
          var received = basis * BigInt.from(random.nextInt(500000) + 1) ~/ BigInt.from(1000000);
          if (received == BigInt.zero) received = BigInt.one;
          movements.add(received);
          runningBalance += received;
        }
      }

      movements.add(target - runningBalance);
    }

    final now = DateTime.now();
    final spreadDays = historySpreadDays.clamp(1, 365).toInt();
    final oldest = now.subtract(Duration(days: spreadDays));
    final spreadSeconds = spreadDays * 24 * 60 * 60;
    final dateOffsets = <int>{};
    while (dateOffsets.length < count) {
      dateOffsets.add(random.nextInt(spreadSeconds + 1));
    }
    final dates = dateOffsets.toList()..sort();
    final history = <SimulatedTransaction>[];
    for (var i = 0; i < movements.length; i++) {
      final amount = movements[i].toDouble() / _xmrAtomicScale;
      history.add(SimulatedTransaction(
        id: 'generated_${now.microsecondsSinceEpoch}_$i',
        amount: amount,
        type: amount < 0 ? 'send' : 'receive',
        date: oldest.add(Duration(seconds: dates[i])),
      ));
    }

    history.sort((a, b) => b.date.compareTo(a.date));
    transactions
      ..clear()
      ..addAll(history);
  }

  Future<void> addTransaction({
    required double amount,
    required String type,
    String note = '',
    String address = '',
    double fee = 0,
  }) async {
    if (!amount.isFinite) return;

    final transactionFee = fee.isFinite && fee > 0 ? fee : 0.0;
    var transactionAmount = amount;
    if (transactionAmount < 0) {
      final availableForSend =
          (simulatedXmrAmount - transactionFee).clamp(0.0, simulatedXmrAmount).toDouble();
      if (-transactionAmount > availableForSend) transactionAmount = -availableForSend;
    }

    final tx = SimulatedTransaction(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      amount: transactionAmount,
      type: type,
      date: DateTime.now(),
      note: note,
      address: address,
      fee: transactionAmount < 0 ? transactionFee : 0,
    );
    transactions.insert(0, tx);
    simulatedXmrAmount += transactionAmount - (transactionAmount < 0 ? transactionFee : 0);
    await _save();
  }

  Future<void> removeTransaction(String id) async {
    final tx = transactions.firstWhere((t) => t.id == id);
    transactions.removeWhere((t) => t.id == id);
    simulatedXmrAmount -= tx.amount;
    if (tx.amount < 0) simulatedXmrAmount += tx.fee;
    if (simulatedXmrAmount < 0) simulatedXmrAmount = 0;
    await _save();
  }

  Future<void> clearAll() async {
    transactions.clear();
    simulatedXmrAmount = 0.0;
    await _save();
  }
}
