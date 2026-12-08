import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../state/simulator_controller.dart';

class MachineControls extends StatefulWidget {
  const MachineControls({super.key, required this.controller});

  final SimulatorController controller;

  @override
  State<MachineControls> createState() => _MachineControlsState();
}

class _MachineControlsState extends State<MachineControls> {
  PedalZone _pedal = PedalZone.medium;

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final l10n = AppLocalizations.of(context);
    final enabled = controller.running && !controller.busy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SewingActivity(controller: controller),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.presserFoot),
          value: controller.footLowered,
          onChanged: enabled ? controller.setFootLowered : null,
        ),
        OutlinedButton.icon(
          onPressed: enabled ? controller.turnHandwheel : null,
          icon: const Icon(Icons.rotate_right),
          label: Text(l10n.handwheel),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.bobbinWinder),
          value: controller.winderEngaged,
          onChanged: enabled ? controller.setWinderEngaged : null,
        ),
        const Divider(),
        Text(l10n.pedal, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 8),
        DropdownButtonFormField<PedalZone>(
          initialValue: _pedal,
          decoration: InputDecoration(
            labelText: l10n.pedalLevel,
            border: const OutlineInputBorder(),
            isDense: true,
          ),
          items: [
            for (final (zone, label) in [
              (PedalZone.touch, l10n.pedalTouch),
              (PedalZone.slow, l10n.pedalSlow),
              (PedalZone.medium, l10n.pedalMedium),
              (PedalZone.fast, l10n.pedalFast),
              (PedalZone.floor, l10n.pedalFull),
            ])
              DropdownMenuItem(value: zone, child: Text(label)),
          ],
          onChanged: (value) {
            if (value == null) return;
            setState(() => _pedal = value);
            if (controller.pedalZone != PedalZone.released) {
              controller.setPedal(value);
            }
          },
        ),
        const SizedBox(height: 12),
        HoldButton(
          label: l10n.holdPedal,
          icon: Icons.speed,
          enabled: enabled,
          active: controller.pedalZone != PedalZone.released,
          onChanged: (down) =>
              controller.setPedal(down ? _pedal : PedalZone.released),
        ),
        const SizedBox(height: 12),
        StitchControls(controller: controller),
      ],
    );
  }
}

class FrontPanel extends StatelessWidget {
  const FrontPanel({super.key, required this.controller});

  final SimulatorController controller;

  String _keyLabel(PanelKey key, AppLocalizations l10n) => switch (key.code) {
    0x71 => l10n.straight,
    0x70 => l10n.buttonhole,
    0x72 => l10n.decorative,
    0x7D => l10n.frame,
    0x78 => l10n.alphabet,
    0x74 => l10n.module,
    0x77 => l10n.clear,
    0x6D => l10n.memory,
    0x76 => l10n.needle,
    0x75 => l10n.question,
    0x73 => l10n.helpKey,
    0x7A => l10n.functionKey,
    0x7C => l10n.balance,
    0x7B => l10n.reverse,
    0x6E => l10n.previous,
    0x6F => l10n.next,
    0x81 => l10n.smart,
    0x79 => l10n.setup,
    0x7E => l10n.eco,
    _ => key.label,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final enabled = controller.running && !controller.busy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.frontPanel, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final key in Keypad.panelKeys)
              HoldButton(
                label: _keyLabel(key, l10n),
                enabled: enabled,
                active: controller.cpu?.keypad?.isDown(key.code) ?? false,
                onChanged: (down) => controller.pressKey(key, down),
              ),
          ],
        ),
      ],
    );
  }
}

class StitchControls extends StatelessWidget {
  const StitchControls({super.key, required this.controller});

  final SimulatorController controller;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final enabled = controller.running && !controller.busy;
    return Wrap(
      alignment: WrapAlignment.end,
      spacing: 24,
      runSpacing: 8,
      children: [
        for (final (index, label) in [
          (0, l10n.stitchLength),
          (1, l10n.stitchWidth),
        ])
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: Text(label)),
              IconButton(
                tooltip: '${l10n.decrease} $label',
                onPressed: enabled
                    ? () => controller.turnKnob(index, -1)
                    : null,
                icon: const Icon(Icons.remove_circle_outline),
              ),
              IconButton(
                tooltip: '${l10n.increase} $label',
                onPressed: enabled ? () => controller.turnKnob(index, 1) : null,
                icon: const Icon(Icons.add_circle_outline),
              ),
            ],
          ),
      ],
    );
  }
}

class HoldButton extends StatefulWidget {
  const HoldButton({
    super.key,
    required this.label,
    required this.enabled,
    required this.active,
    required this.onChanged,
    this.icon,
  });

  final String label;
  final bool enabled;
  final bool active;
  final ValueChanged<bool> onChanged;
  final IconData? icon;

  @override
  State<HoldButton> createState() => _HoldButtonState();
}

class _HoldButtonState extends State<HoldButton> {
  int? _pointer;
  bool _keyboardHeld = false;

  void _release() {
    if (_pointer == null && !_keyboardHeld) return;
    _pointer = null;
    _keyboardHeld = false;
    widget.onChanged(false);
  }

  @override
  void didUpdateWidget(covariant HoldButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled || (oldWidget.active && !widget.active)) {
      // The controller releases inputs before changing machine state.
      _pointer = null;
      _keyboardHeld = false;
    }
  }

  @override
  void dispose() {
    if (_pointer != null || _keyboardHeld) {
      final onChanged = widget.onChanged;
      _pointer = null;
      _keyboardHeld = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => onChanged(false));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Focus(
      onFocusChange: (focused) {
        if (!focused) _release();
      },
      onKeyEvent: (node, event) {
        if (event.logicalKey != LogicalKeyboardKey.space &&
            event.logicalKey != LogicalKeyboardKey.enter) {
          return KeyEventResult.ignored;
        }
        if (!widget.enabled) return KeyEventResult.ignored;
        if (event is KeyDownEvent && !_keyboardHeld && _pointer == null) {
          _keyboardHeld = true;
          widget.onChanged(true);
        } else if (event is KeyUpEvent) {
          _release();
        }
        return KeyEventResult.handled;
      },
      child: Builder(
        builder: (context) => Semantics(
          button: true,
          enabled: widget.enabled,
          label: widget.label,
          child: Listener(
            onPointerDown: widget.enabled
                ? (event) {
                    if (_pointer != null || _keyboardHeld) return;
                    Focus.of(context).requestFocus();
                    _pointer = event.pointer;
                    widget.onChanged(true);
                  }
                : null,
            onPointerUp: (event) {
              if (event.pointer == _pointer) _release();
            },
            onPointerCancel: (event) {
              if (event.pointer == _pointer) _release();
            },
            child: MouseRegion(
              cursor: widget.enabled
                  ? SystemMouseCursors.click
                  : SystemMouseCursors.basic,
              child: Container(
                constraints: const BoxConstraints(minHeight: 40),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: widget.active
                      ? colors.primaryContainer
                      : colors.surfaceContainerLow,
                  border: Border.all(
                    color: widget.active
                        ? colors.primary
                        : colors.outlineVariant,
                  ),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.icon != null) ...[
                      Icon(widget.icon, size: 18),
                      const SizedBox(width: 8),
                    ],
                    Flexible(
                      child: Text(
                        widget.label,
                        style: TextStyle(
                          color: widget.enabled
                              ? colors.onSurface
                              : colors.onSurface.withValues(alpha: 0.38),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SewingActivity extends StatelessWidget {
  const SewingActivity({super.key, required this.controller});

  final SimulatorController controller;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final turning = controller.powered && controller.motorDuty > 0;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            SizedBox(
              width: 92,
              height: 110,
              child: CustomPaint(
                painter: _ShaftPainter(
                  phase: controller.motorPhase,
                  footLowered: controller.footLowered,
                  ink: Theme.of(context).colorScheme.onSurface,
                  accent: Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.sewing,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 6),
                  Text(turning ? l10n.motorRunning : l10n.motorOff),
                  Text(l10n.stitchCount(controller.stitches)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ShaftPainter extends CustomPainter {
  const _ShaftPainter({
    required this.phase,
    required this.footLowered,
    required this.ink,
    required this.accent,
  });

  final int phase;
  final bool footLowered;
  final Color ink;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = ink
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    final x = size.width * 0.45;
    final bed = size.height - 12;
    final needleY = 38 + (1 - math.cos(phase / 8 * math.pi * 2)) * 18;
    canvas.drawLine(Offset(8, bed), Offset(size.width - 6, bed), paint);
    canvas.drawLine(Offset(x, 6), Offset(x, needleY), paint);
    paint.strokeWidth = 1.5;
    canvas.drawLine(Offset(x, needleY), Offset(x, needleY + 16), paint);
    paint
      ..strokeWidth = 4
      ..color = accent;
    final footY = footLowered ? bed - 6 : bed - 24;
    canvas.drawLine(Offset(x + 21, 12), Offset(x + 21, footY), paint);
    canvas.drawLine(Offset(x + 7, footY), Offset(x + 30, footY), paint);
    paint
      ..color = accent.withValues(alpha: 0.25)
      ..strokeWidth = 4;
    canvas.drawLine(
      Offset(10, bed - 3),
      Offset(size.width - 8, bed - 3),
      paint,
    );
  }

  @override
  bool shouldRepaint(_ShaftPainter oldDelegate) =>
      phase != oldDelegate.phase ||
      footLowered != oldDelegate.footLowered ||
      ink != oldDelegate.ink ||
      accent != oldDelegate.accent;
}
