import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/api_client.dart';
import '../config.dart';
import '../i18n.dart';

/// Код ответа сервера для приложения старее минимальной версии.
const updateRequiredCode = 'update_required';

bool isUpdateRequired(Object e) => e is ApiException && e.code == updateRequiredCode;

/// Окно «обновите приложение»: кнопка открывает бота с последней версией.
/// Не открылось — ссылка остаётся на экране текстом, её можно выделить и скопировать.
Future<void> showUpdateRequiredDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (_) => const _UpdateRequiredDialog(),
  );
}

class _UpdateRequiredDialog extends StatefulWidget {
  const _UpdateRequiredDialog();

  @override
  State<_UpdateRequiredDialog> createState() => _UpdateRequiredDialogState();
}

class _UpdateRequiredDialogState extends State<_UpdateRequiredDialog> {
  bool _openFailed = false;

  Future<void> _openBot() async {
    var opened = false;
    try {
      opened = await launchUrl(Uri.parse(AppConfig.updateBotUrl), mode: LaunchMode.externalApplication);
    } catch (_) {
      // Нет приложения, способного открыть ссылку — покажем её текстом
    }

    if (!opened && mounted) setState(() => _openFailed = true);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(t('err_update_required'), style: const TextStyle(fontSize: 15)),
          if (_openFailed) ...[
            const SizedBox(height: 12),
            const SelectableText(AppConfig.updateBotUrl),
          ],
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK')),
        FilledButton(onPressed: _openBot, child: Text(t('updateOpenBot'))),
      ],
    );
  }
}
