import 'package:flutter/material.dart';

import 'library.dart';
import 'station.dart';

class ScreenLoginDialog extends StatefulWidget {
  const ScreenLoginDialog(this.station, {super.key});
  final Station station;
  @override
  State<ScreenLoginDialog> createState() => _ScreenLoginDialogState();
}

class _ScreenLoginDialogState extends State<ScreenLoginDialog> {
  late String address = widget.station.server.toString();
  String name = '', password = '', error = '';
  bool busy = false;

  Future<void> submit() async {
    if (busy) return;
    setState(() {
      busy = true;
      error = '';
    });
    try {
      await widget.station.login(address, name, password);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          error = e is LoginRequired
              ? 'Проверьте логин и пароль экрана'
              : 'Вход не выполнен. $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: AlertDialog(
      title: const Text('Вход экрана'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                initialValue: address,
                enabled: !busy,
                decoration: const InputDecoration(labelText: 'Сервер'),
                onChanged: (v) => address = v,
              ),
              TextFormField(
                autofocus: true,
                enabled: !busy,
                decoration: const InputDecoration(labelText: 'Логин экрана'),
                onChanged: (v) => name = v,
              ),
              TextFormField(
                enabled: !busy,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                decoration: const InputDecoration(labelText: 'Пароль'),
                onChanged: (v) => password = v,
                onFieldSubmitted: (_) => submit(),
              ),
              if (error.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    error,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: busy ? null : submit,
          child: Text(busy ? 'Входим…' : 'Войти'),
        ),
      ],
    ),
  );
}
