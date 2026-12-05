import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../data/patient_portal_remote_data_source.dart';

/// Render only verified response identifiers; never infer Patient ID from User ID.
class PatientIdentityPanel extends StatelessWidget {
  const PatientIdentityPanel({super.key, required this.view});
  final PatientPortalView view;

  Widget _identifier(String label, int id, String keyName) => Row(
    children: [
      Expanded(child: SelectableText('$label: #$id')),
      IconButton(
        key: ValueKey(keyName),
        tooltip: 'Copy $label',
        onPressed: () async {
          await Clipboard.setData(ClipboardData(text: '$id'));
        },
        icon: const Icon(Icons.copy_outlined),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (view.patientId case final int id when id > 0)
        _identifier('Clinical Patient ID', id, 'win07-copy-patient-id')
      else
        const Text('Clinical Patient ID not available from the server.'),
      if (view.userId case final int id when id > 0)
        _identifier('Account User ID', id, 'win07-copy-user-id'),
    ],
  );
}
