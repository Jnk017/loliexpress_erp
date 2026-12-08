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

  String get startTimestamp => start.toUtc().toIso8601String();
  String get endTimestamp => endExclusive.toUtc().toIso8601String();

  String get startDate => start.toIso8601String().split('T').first;
  String get endDate => endExclusive.toIso8601String().split('T').first;
}
