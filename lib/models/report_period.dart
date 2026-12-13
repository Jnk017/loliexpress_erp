import 'package:flutter/material.dart';

class ReportPeriod {
  const ReportPeriod._(this.start, this.endExclusive);

  final DateTime start;
  final DateTime endExclusive;

  factory ReportPeriod.fromSelection(String selection, DateTime now,
      {DateTimeRange? customRange}) {
    final today = DateTime(now.year, now.month, now.day);
    final quarterStart = ((today.month - 1) ~/ 3) * 3 + 1;
    return switch (selection) {
      "Aujourd'hui" =>
        ReportPeriod._(today, DateTime(today.year, today.month, today.day + 1)),
      'Cette semaine' => ReportPeriod._(
          DateTime(today.year, today.month, today.day - today.weekday + 1),
          DateTime(today.year, today.month, today.day - today.weekday + 8)),
      'Ce mois' => ReportPeriod._(DateTime(today.year, today.month),
          DateTime(today.year, today.month + 1)),
      'Ce trimestre' => ReportPeriod._(DateTime(today.year, quarterStart),
          DateTime(today.year, quarterStart + 3)),
      'Cette année' =>
        ReportPeriod._(DateTime(today.year), DateTime(today.year + 1)),
      'Personnalisé' when customRange != null => ReportPeriod._(
          DateUtils.dateOnly(customRange.start),
          DateTime(customRange.end.year, customRange.end.month,
              customRange.end.day + 1)),
      _ => throw ArgumentError.value(selection, 'selection'),
    };
  }

  // Kinshasa business days stay on the same boundary when a device roams.
  static DateTime _accountingBoundary(DateTime date) =>
      DateTime.utc(date.year, date.month, date.day)
          .subtract(const Duration(hours: 1));

  String get accountingStartTimestamp =>
      _accountingBoundary(start).toIso8601String();
  String get accountingEndTimestamp =>
      _accountingBoundary(endExclusive).toIso8601String();

  ReportPeriod previous(String selection) {
    final monthSpan = switch (selection) {
      'Ce mois' => 1,
      'Ce trimestre' => 3,
      'Cette année' => 12,
      _ => 0,
    };
    if (monthSpan > 0) {
      return ReportPeriod._(
          DateTime(start.year, start.month - monthSpan), start);
    }
    final days =
        DateTime.utc(endExclusive.year, endExclusive.month, endExclusive.day)
            .difference(DateTime.utc(start.year, start.month, start.day))
            .inDays;
    return ReportPeriod._(
        DateTime(start.year, start.month, start.day - days), start);
  }

  String get startTimestamp => start.toUtc().toIso8601String();
  String get endTimestamp => endExclusive.toUtc().toIso8601String();

  String get startDate => start.toIso8601String().split('T').first;
  String get endDate => endExclusive.toIso8601String().split('T').first;
}
