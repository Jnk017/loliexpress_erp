import 'package:flutter/material.dart';

import '../../../theme/app_theme.dart';

class DateRangeSelectorWidget extends StatefulWidget {
  const DateRangeSelectorWidget({
    super.key,
    required this.selectedRange,
    required this.onRangeChanged,
  });

  final String selectedRange;
  final ValueChanged<String> onRangeChanged;

  @override
  State<DateRangeSelectorWidget> createState() =>
      _DateRangeSelectorWidgetState();
}

class _DateRangeSelectorWidgetState extends State<DateRangeSelectorWidget> {
  static const _ranges = [
    "Aujourd'hui",
    'Cette semaine',
    'Ce mois',
    'Ce trimestre',
    'Cette année',
    'Personnalisé',
  ];

  var _canScrollBack = false;
  var _canScrollForward = false;

  bool _updateFade(ScrollMetrics metrics) {
    final back = metrics.extentBefore > 1;
    final forward = metrics.extentAfter > 1;
    if (back != _canScrollBack || forward != _canScrollForward) {
      setState(() {
        _canScrollBack = back;
        _canScrollForward = forward;
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final surface = colors.surface;
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) => _updateFade(notification.metrics),
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) => _updateFade(notification.metrics),
        child: Stack(
          children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding:
                  const EdgeInsets.symmetric(horizontal: AppTheme.spaceLarge),
              child: Row(
                children: [
                  for (final range in _ranges)
                    Padding(
                      padding:
                          const EdgeInsets.only(right: AppTheme.spaceSmall),
                      child: ChoiceChip(
                        label: Text(range),
                        selected: range == widget.selectedRange ||
                            (range == 'Personnalisé' &&
                                widget.selectedRange.startsWith('Custom:')),
                        selectedColor: Color.alphaBlend(
                            colors.onSurface.withValues(alpha: 0.14), surface),
                        backgroundColor: colors.surfaceContainerHighest,
                        showCheckmark: false,
                        side: BorderSide.none,
                        labelStyle:
                            Theme.of(context).textTheme.labelLarge?.copyWith(
                                  color: colors.onSurface,
                                ),
                        onSelected: (selected) {
                          if (!selected) return;
                          if (range == 'Personnalisé') {
                            _showCustomDatePicker(context);
                          } else {
                            widget.onRangeChanged(range);
                          }
                        },
                      ),
                    ),
                ],
              ),
            ),
            if (_canScrollBack) _fade(surface, Alignment.centerLeft),
            if (_canScrollForward) _fade(surface, Alignment.centerRight),
          ],
        ),
      ),
    );
  }

  Widget _fade(Color surface, Alignment edge) => Positioned.fill(
        child: IgnorePointer(
          child: Align(
            alignment: edge,
            child: SizedBox(
              width: 26,
              height: double.infinity,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: edge,
                    end: -edge,
                    colors: [surface, surface.withValues(alpha: 0)],
                  ),
                ),
              ),
            ),
          ),
        ),
      );

  void _showCustomDatePicker(BuildContext context) async {
    final DateTimeRange? picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      initialDateRange: DateTimeRange(
        start: DateTime.now().subtract(Duration(days: 30)),
        end: DateTime.now(),
      ),
    );

    if (mounted && picked != null) {
      widget.onRangeChanged(
        'Custom: ${picked.start.day}/${picked.start.month} - ${picked.end.day}/${picked.end.month}',
      );
    }
  }
}
