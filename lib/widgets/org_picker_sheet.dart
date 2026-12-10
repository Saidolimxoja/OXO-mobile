import 'package:flutter/material.dart';

import '../api/models.dart';
import '../i18n.dart';
import '../job_rules.dart';
import '../theme.dart';

/// Список организаций одного ИНН с поиском по названию; возвращает выбранную.
Future<OrgMatch?> showOrgPicker(BuildContext context, List<OrgMatch> orgs) {
  return showModalBottomSheet<OrgMatch>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _OrgPickerSheet(orgs: orgs),
  );
}

class _OrgPickerSheet extends StatefulWidget {
  final List<OrgMatch> orgs;

  const _OrgPickerSheet({required this.orgs});

  @override
  State<_OrgPickerSheet> createState() => _OrgPickerSheetState();
}

class _OrgPickerSheetState extends State<_OrgPickerSheet> {
  static const _sheetHeightFactor = 0.8;

  String _query = '';

  @override
  Widget build(BuildContext context) {
    final tone = Tone.of(context);
    final shown = filterOrgs(widget.orgs, _query);
    final media = MediaQuery.of(context);

    return Padding(
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: SizedBox(
        height: media.size.height * _sheetHeightFactor,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                autofocus: true,
                onChanged: (v) => setState(() => _query = v),
                decoration: InputDecoration(
                  hintText: t('orgSearch'),
                  prefixIcon: const Icon(Icons.search_rounded),
                ),
              ),
            ),
            Expanded(
              child: ListView.separated(
                padding: const EdgeInsets.only(bottom: 16),
                itemCount: shown.length,
                separatorBuilder: (_, _) => Divider(height: 1, color: tone.border),
                itemBuilder: (_, i) {
                  final org = shown[i];
                  final place = [org.districtName, org.regionName].whereType<String>().join(', ');

                  return ListTile(
                    title: Text(org.name),
                    subtitle: place.isEmpty ? null : Text(place),
                    onTap: () => Navigator.pop(context, org),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
