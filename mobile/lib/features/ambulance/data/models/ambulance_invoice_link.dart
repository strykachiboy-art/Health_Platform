// P23I.S08 — cross-domain, backend-authoritative ambulance invoice link.
// The Admin receives only the server-scoped invoice reference and review token.
import 'package:clinic_system_pro/features/ambulance/data/models/ambulance_read.dart';

class TripInvoiceReview {
  const TripInvoiceReview._({
    required this.tripId, required this.id, required this.clinicId,
    required this.patientId, required this.invoiceNumber, required this.token,
  });

  final int tripId, id, clinicId, patientId;
  final String invoiceNumber, token;

  factory TripInvoiceReview.fromJson(Map<String, dynamic> json) {
    const keys = {
      'trip_id', 'invoice_id', 'clinic_id', 'patient_id',
      'invoice_number', 'review_token',
    };
    int id(String key) {
      final v = json[key];
      if (v is! int || v <= 0 || v > 2147483647) {
        throw const FormatException('Invalid invoice review reference.');
      }
      return v;
    }
    final number = json['invoice_number'];
    final token = json['review_token'];
    if (json.length != keys.length || !keys.every(json.containsKey) ||
        number is! String || number.trim().isEmpty || number.length > 100 ||
        token is! String || token.length != 64 ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(token)) {
      throw const FormatException('Invalid invoice review.');
    }
    return TripInvoiceReview._(
      tripId: id('trip_id'), id: id('invoice_id'), clinicId: id('clinic_id'),
      patientId: id('patient_id'), invoiceNumber: number, token: token,
    );
  }
}

class AmbulanceInvoiceLinkCommand {
  const AmbulanceInvoiceLinkCommand({
    required this.tripId,
    required this.invoiceId,
  });

  final int tripId;
  final int invoiceId;

  void validate() {
    if (tripId <= 0 ||
        tripId > 2147483647 ||
        invoiceId <= 0 ||
        invoiceId > 2147483647) {
      throw const FormatException('Invalid trip or invoice.');
    }
  }
}

class AmbulanceInvoiceLinkInspection {
  const AmbulanceInvoiceLinkInspection({
    required this.command,
    required this.revision,
    required this.trip,
    required this.invoice,
  });

  final AmbulanceInvoiceLinkCommand command;
  final int revision;
  final AmbulanceTripRead trip;
  final TripInvoiceReview invoice;

  bool matches(AmbulanceInvoiceLinkInspection other) =>
      command.tripId == other.command.tripId &&
      command.invoiceId == other.command.invoiceId &&
      revision == other.revision &&
      trip.id == other.trip.id &&
      trip.clinicId == other.trip.clinicId &&
      trip.patientId == other.trip.patientId &&
      trip.status == other.trip.status &&
      trip.vehicleId == other.trip.vehicleId &&
      trip.driverId == other.trip.driverId &&
      trip.paramedicId == other.trip.paramedicId &&
      trip.admissionId == other.trip.admissionId &&
      trip.tripType == other.trip.tripType &&
      trip.invoiceId == other.trip.invoiceId &&
      trip.completedAt == other.trip.completedAt &&
      invoice.id == other.invoice.id &&
      invoice.clinicId == other.invoice.clinicId &&
      invoice.patientId == other.invoice.patientId &&
      invoice.invoiceNumber == other.invoice.invoiceNumber &&
      invoice.token == other.invoice.token;
}

class AmbulanceInvoiceLinkConfirmation {
  const AmbulanceInvoiceLinkConfirmation({
    required this.trip,
    required this.invoice,
  });
  final AmbulanceTripRead trip;
  final TripInvoiceReview invoice;
}
