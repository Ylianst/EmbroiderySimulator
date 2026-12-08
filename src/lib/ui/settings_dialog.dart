import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../state/app_preferences.dart';
import '../state/simulator_controller.dart';

class SettingsDialog extends StatefulWidget {
  const SettingsDialog({
    super.key,
    required this.controller,
    required this.preferences,
  });

  final SimulatorController controller;
  final AppPreferences preferences;

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> {
  final _form = GlobalKey<FormState>();
  late final _port = TextEditingController(
    text: '${widget.preferences.tcpPort}',
  );
  late bool _tcpEnabled = widget.preferences.tcpEnabled;
  bool _saving = false;
  String? _error;

  Future<void> _save(Future<void> Function() action) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await action();
    } catch (error, stack) {
      debugPrintStack(label: '$error', stackTrace: stack);
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _apply() async {
    if (!_form.currentState!.validate()) return;
    final port = int.parse(_port.text.trim());
    final enabled = _tcpEnabled;
    await _save(() async {
      await widget.preferences.setTcpSettings(enabled: enabled, port: port);
      await widget.controller.configureTcp(enabled: enabled, port: port);
    });
  }

  @override
  void dispose() {
    _port.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final machine = widget.controller;
    return ListenableBuilder(
      listenable: machine,
      builder: (context, _) => AlertDialog(
        title: Text(l10n.settings),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Form(
              key: _form,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DropdownButtonFormField<ThemeMode>(
                    initialValue: widget.preferences.themeMode,
                    decoration: InputDecoration(labelText: l10n.theme),
                    items: [
                      DropdownMenuItem(
                        value: ThemeMode.system,
                        child: Text(l10n.systemTheme),
                      ),
                      DropdownMenuItem(
                        value: ThemeMode.light,
                        child: Text(l10n.lightTheme),
                      ),
                      DropdownMenuItem(
                        value: ThemeMode.dark,
                        child: Text(l10n.darkTheme),
                      ),
                    ],
                    onChanged: _saving
                        ? null
                        : (mode) {
                            if (mode != null) {
                              unawaited(
                                _save(() => widget.preferences.setTheme(mode)),
                              );
                            }
                          },
                  ),
                  const SizedBox(height: 24),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(l10n.tcpEnable),
                    value: _tcpEnabled,
                    onChanged: _saving
                        ? null
                        : (enabled) => setState(() => _tcpEnabled = enabled),
                  ),
                  TextFormField(
                    controller: _port,
                    enabled: !_saving,
                    decoration: InputDecoration(labelText: l10n.tcpPort),
                    keyboardType: TextInputType.number,
                    validator: (value) {
                      final port = int.tryParse(value?.trim() ?? '');
                      return port == null || port < 1 || port > 65535
                          ? l10n.tcpInvalidPort
                          : null;
                    },
                    onFieldSubmitted: _saving ? null : (_) => _apply(),
                  ),
                  const SizedBox(height: 12),
                  Text(l10n.tcpDescription),
                  const SizedBox(height: 12),
                  Text(
                    machine.tcpListening
                        ? machine.tcpClient == null
                              ? l10n.tcpListening(machine.tcpPort)
                              : l10n.tcpConnected(machine.tcpPort)
                        : machine.tcpError != null
                        ? l10n.tcpNotListening
                        : machine.tcpEnabled
                        ? l10n.tcpWaitingForPower
                        : l10n.tcpDisabled,
                  ),
                  if ((_error ?? machine.tcpError) case final error?) ...[
                    const SizedBox(height: 12),
                    SelectableText(
                      error,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: Text(l10n.close),
          ),
          FilledButton(
            onPressed: _saving || machine.busy ? null : _apply,
            child: Text(l10n.apply),
          ),
        ],
      ),
    );
  }
}
