import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../services/flasher_install.dart';
import '../services/flasher_update.dart';

class FlasherUpdateButton extends StatefulWidget {
  const FlasherUpdateButton({
    super.key,
    required this.version,
    required this.deviceBusy,
    this.check = FlasherUpdate.check,
  });

  final String version;
  final bool deviceBusy;
  final Future<FlasherUpdate?> Function(String) check;

  @override
  State<FlasherUpdateButton> createState() => _FlasherUpdateButtonState();
}

class _FlasherUpdateButtonState extends State<FlasherUpdateButton> {
  FlasherUpdate? _update;
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _check();
    _timer = Timer.periodic(const Duration(hours: 4), (_) => _check());
  }

  Future<void> _check() async {
    try {
      final update = await widget.check(widget.version);
      if (mounted) setState(() => _update = update);
    } catch (error) {
      debugPrint('Flasher update check failed: $error');
    }
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final update = _update;
    if (update == null) return const SizedBox.shrink();
    return Tooltip(
      message: widget.deviceBusy
          ? 'Finish flashing or stop serial logs to update'
          : 'Update Flasher to ${update.tag}',
      child: TextButton.icon(
        style: TextButton.styleFrom(
          foregroundColor: Theme.of(context).appBarTheme.foregroundColor,
        ),
        onPressed: widget.deviceBusy
            ? null
            : () => showDialog<void>(
                context: context,
                barrierDismissible: false,
                builder: (_) => _UpdateDialog(update: update),
              ),
        icon: const Icon(Icons.system_update_alt),
        label: const Text('Update'),
      ),
    );
  }
}

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog({required this.update});
  final FlasherUpdate update;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  bool _busy = false;
  int? _percent;
  String? _error;

  Future<void> _install() async {
    setState(() {
      _busy = true;
      _percent = 0;
      _error = null;
    });
    try {
      await installFlasherUpdate(widget.update, (progress) {
        final percent = progress == null ? null : (100 * progress).floor();
        if (mounted && _percent != percent) setState(() => _percent = percent);
      });
      exit(0);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Could not update the Flasher. $error';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final percent = _percent;
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: Text('Update Flasher to ${widget.update.tag}?'),
        content: _busy
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    percent == null
                        ? 'Installing update…'
                        : 'Downloading update… $percent%',
                  ),
                  const SizedBox(height: 12),
                  LinearProgressIndicator(
                    value: percent == null ? null : percent / 100,
                  ),
                ],
              )
            : Text(
                _error ?? 'The Flasher will download the update and restart.',
              ),
        actions: _busy
            ? []
            : [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: _install,
                  child: Text(_error == null ? 'Update and restart' : 'Retry'),
                ),
              ],
      ),
    );
  }
}
