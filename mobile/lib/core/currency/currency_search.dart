import 'package:flutter/material.dart';
import 'clinic_currency.dart';

/// The caller checks its session again after this local selection dialog.
Future<String?> showClinicCurrencySearch(BuildContext context) {
  var query = '';
  return showDialog<String>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (context, update) {
        final choices = clinicCurrencyCatalogue.entries.where((entry) =>
            '${entry.key} ${entry.value.name}'.toLowerCase().contains(query)).toList();
        return AlertDialog(
          title: const Text('Search currency'),
          content: SizedBox(
            width: 420,
            height: 360,
            child: Column(children: [
              TextField(
                key: const ValueKey('cur01-search'),
                decoration: const InputDecoration(labelText: 'Currency code or name'),
                onChanged: (text) => update(() => query = text.trim().toLowerCase()),
              ),
              Expanded(child: ListView.builder(
                itemCount: choices.length,
                itemBuilder: (context, index) {
                  final entry = choices[index];
                  return ListTile(
                    key: ValueKey('cur01-${entry.key}'),
                    title: Text('${entry.key} — ${entry.value.name}'),
                    subtitle: Text('${entry.value.minorUnits} decimal places'),
                    onTap: () => Navigator.pop(dialog, entry.key),
                  );
                },
              )),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel'))],
        );
      },
    ),
  );
}
