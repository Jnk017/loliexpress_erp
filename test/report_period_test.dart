import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loliexpress_erp/models/report_period.dart';

void main() {
  final now = DateTime(2026, 12, 8, 18);

  test('preset report periods produce distinct calendar bounds', () {
    final today = ReportPeriod.fromSelection("Aujourd'hui", now);
    final week = ReportPeriod.fromSelection('Cette semaine', now);
    final month = ReportPeriod.fromSelection('Ce mois', now);

    expect([today.startDate, today.endDate], ['2026-12-08', '2026-12-09']);
    expect([week.startDate, week.endDate], ['2026-12-07', '2026-12-14']);
    expect([month.startDate, month.endDate], ['2026-12-01', '2027-01-01']);
    expect(
        today.startTimestamp, DateTime(2026, 12, 8).toUtc().toIso8601String());
  });

  test('custom range preserves the year and includes the last day', () {
    final period = ReportPeriod.fromSelection('Personnalisé', now,
        customRange: DateTimeRange(
          start: DateTime(2025, 12, 28),
          end: DateTime(2026, 1, 2),
        ));
    expect([period.startDate, period.endDate], ['2025-12-28', '2026-01-03']);
  });
}
