import 'package:drift/drift.dart';

import 'document.dart';
import 'store.dart';

final _fieldPattern = RegExp(
  r'^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*$',
);

/// Filters, sorts and pages documents of one collection.
///
/// ```dart
/// final open = await todos.query()
///     .where('done', isEqualTo: false)
///     .orderBy('createdAt', descending: true)
///     .limit(20)
///     .get();
/// ```
///
/// Fields can be nested with dots: `where('author.name', isEqualTo: 'Ali')`.
/// Query methods return a new query; the original is not changed.
class OfflineQuery {
  final Store _store;
  final String _collection;
  final List<String> _conditions;
  final List<Variable> _variables;
  final List<String> _orders;
  final List<Variable> _orderVariables;
  final int? _limit;
  final int? _offset;

  /// Use [OfflineCollection.query] to start a query.
  OfflineQuery(this._store, this._collection)
    : _conditions = const [],
      _variables = const [],
      _orders = const [],
      _orderVariables = const [],
      _limit = null,
      _offset = null;

  OfflineQuery._(
    this._store,
    this._collection,
    this._conditions,
    this._variables,
    this._orders,
    this._orderVariables,
    this._limit,
    this._offset,
  );

  OfflineQuery _copy({
    List<String>? conditions,
    List<Variable>? variables,
    List<String>? orders,
    List<Variable>? orderVariables,
    int? limit,
    int? offset,
  }) => OfflineQuery._(
    _store,
    _collection,
    conditions ?? _conditions,
    variables ?? _variables,
    orders ?? _orders,
    orderVariables ?? _orderVariables,
    limit ?? _limit,
    offset ?? _offset,
  );

  static String _path(String field) {
    if (!_fieldPattern.hasMatch(field)) {
      throw ArgumentError.value(field, 'field', 'Invalid field name');
    }
    return '\$.$field';
  }

  static Variable _var(Object? value) {
    final v = Store.toQueryValue(value);
    return switch (v) {
      null => const Variable(null),
      int i => Variable.withInt(i),
      double d => Variable.withReal(d),
      String s => Variable.withString(s),
      _ => throw ArgumentError('Unsupported query value: ${v.runtimeType}'),
    };
  }

  /// Adds a filter. Several calls are combined with AND.
  OfflineQuery where(
    String field, {
    Object? isEqualTo,
    Object? isNotEqualTo,
    Object? isLessThan,
    Object? isLessThanOrEqualTo,
    Object? isGreaterThan,
    Object? isGreaterThanOrEqualTo,
    List<Object?>? whereIn,
    bool? isNull,
    String? contains,
  }) {
    final conditions = [..._conditions];
    final variables = [..._variables];
    const value = 'json_extract(r.data, ?)';

    void add(String op, Object? v) {
      conditions.add('$value $op ?');
      variables
        ..add(Variable.withString(_path(field)))
        ..add(_var(v));
    }

    if (isEqualTo != null) add('=', isEqualTo);
    if (isNotEqualTo != null) {
      conditions.add('($value IS NULL OR $value != ?)');
      variables
        ..add(Variable.withString(_path(field)))
        ..add(Variable.withString(_path(field)))
        ..add(_var(isNotEqualTo));
    }
    if (isLessThan != null) add('<', isLessThan);
    if (isLessThanOrEqualTo != null) add('<=', isLessThanOrEqualTo);
    if (isGreaterThan != null) add('>', isGreaterThan);
    if (isGreaterThanOrEqualTo != null) add('>=', isGreaterThanOrEqualTo);
    if (contains != null) {
      // Case-insensitive substring match; % and _ in the input are literal.
      final escaped = contains
          .replaceAll(r'\', r'\\')
          .replaceAll('%', r'\%')
          .replaceAll('_', r'\_');
      conditions.add("$value LIKE ? ESCAPE '\\'");
      variables
        ..add(Variable.withString(_path(field)))
        ..add(Variable.withString('%$escaped%'));
    }
    if (whereIn != null) {
      if (whereIn.isEmpty) {
        conditions.add('0');
      } else {
        conditions.add(
          '$value IN (${List.filled(whereIn.length, '?').join(', ')})',
        );
        variables
          ..add(Variable.withString(_path(field)))
          ..addAll(whereIn.map(_var));
      }
    }
    if (isNull != null) {
      conditions.add(isNull ? '$value IS NULL' : '$value IS NOT NULL');
      variables.add(Variable.withString(_path(field)));
    }
    return _copy(conditions: conditions, variables: variables);
  }

  /// Only documents with unsynced local changes.
  OfflineQuery pendingOnly() =>
      _copy(conditions: [..._conditions, 'o.id IS NOT NULL']);

  /// Sorts by [field]. Call several times to sort by more fields.
  OfflineQuery orderBy(String field, {bool descending = false}) => _copy(
    orders: [
      ..._orders,
      'json_extract(r.data, ?) ${descending ? 'DESC' : 'ASC'}',
    ],
    orderVariables: [..._orderVariables, Variable.withString(_path(field))],
  );

  /// Sorts by the time of the last change.
  OfflineQuery orderByUpdatedAt({bool descending = true}) => _copy(
    orders: [..._orders, 'r.updated_at ${descending ? 'DESC' : 'ASC'}'],
  );

  /// Returns at most [count] documents.
  OfflineQuery limit(int count) => _copy(limit: count);

  /// Skips the first [count] documents (for paging).
  OfflineQuery offset(int count) => _copy(offset: count);

  (String, List<Variable>) _build({bool count = false}) {
    final where = [
      'r.collection = ?',
      'r.deleted = 0',
      ..._conditions,
    ].join(' AND ');
    final sql = StringBuffer(
      count
          ? 'SELECT count(*) AS c FROM records r '
                'LEFT JOIN outbox o ON o.collection = r.collection AND o.id = r.id'
          : Store.selectDocs,
    );
    sql.write(' WHERE $where');
    final vars = <Variable>[Variable.withString(_collection), ..._variables];
    if (!count) {
      sql.write(' ORDER BY ${[..._orders, 'r.rowid'].join(', ')}');
      vars.addAll(_orderVariables);
      if (_limit != null || _offset != null) {
        sql.write(' LIMIT ? OFFSET ?');
        vars
          ..add(Variable.withInt(_limit ?? -1))
          ..add(Variable.withInt(_offset ?? 0));
      }
    }
    return (sql.toString(), vars);
  }

  Selectable<OfflineDocument> _selectable() {
    final (sql, vars) = _build();
    return _store.db
        .customSelect(sql, variables: vars, readsFrom: _store.docTables)
        .map(_store.mapDoc);
  }

  /// Runs the query once.
  Future<List<OfflineDocument>> get() => _selectable().get();

  /// Emits the results now and again after every change.
  Stream<List<OfflineDocument>> watch() => _selectable().watch();

  /// The first matching document, or null.
  Future<OfflineDocument?> first() async {
    final list = await limit(1).get();
    return list.isEmpty ? null : list.first;
  }

  /// Number of matching documents (ignores [limit] and [offset]).
  Future<int> count() => _countSelectable().getSingle();

  /// Number of matching documents, emitted now and after every change.
  Stream<int> watchCount() => _countSelectable().watchSingle();

  Selectable<int> _countSelectable() {
    final (sql, vars) = _build(count: true);
    return _store.db
        .customSelect(sql, variables: vars, readsFrom: _store.docTables)
        .map((r) => r.read<int>('c'));
  }
}
