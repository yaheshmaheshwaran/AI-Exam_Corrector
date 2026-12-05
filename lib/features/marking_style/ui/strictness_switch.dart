import 'package:flutter/material.dart';

import 'package:exam_corrector/marking/rubric/strictness.dart';
import 'package:exam_corrector/shared/ui/ui.dart';

/// Easy · Medium · Hard: how strictly the paper is marked.
class StrictnessSwitch extends StatelessWidget {
  const StrictnessSwitch({super.key, required this.selected, required this.onChanged, this.compact = false});

  final MarkingStrictness selected;

  /// Null while a run is going.
  final ValueChanged<MarkingStrictness>? onChanged;

  /// Smaller, for the result page's total bar.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final Widget control = AppSegmented<MarkingStrictness>(
      key: const Key('strictness-switch'),
      segments: <({MarkingStrictness value, String label, Key? key})>[
        for (final MarkingStrictness mode in MarkingStrictness.values)
          (value: mode, label: mode.label, key: Key('strictness-${mode.name}')),
      ],
      selected: selected,
      onChanged: onChanged,
    );
    // Shrinks to fit a narrow pane rather than overflow it.
    return Tooltip(
      message: selected.description,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerRight,
        child: compact ? Transform.scale(scale: 0.85, child: control) : control,
      ),
    );
  }
}

/// The setup rail's step: the switch, and what the chosen mode means.
class StrictnessSection extends StatelessWidget {
  const StrictnessSection({super.key, required this.selected, required this.onChanged});

  final MarkingStrictness selected;
  final ValueChanged<MarkingStrictness>? onChanged;

  @override
  Widget build(BuildContext context) => RailSection(
        label: 'Marking strictness',
        status: RailStatus.ready,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            StrictnessSwitch(selected: selected, onChanged: onChanged),
            const SizedBox(height: 8),
            Text(selected.description, key: const Key('strictness-description'), style: context.text.caption),
          ],
        ),
      );
}
