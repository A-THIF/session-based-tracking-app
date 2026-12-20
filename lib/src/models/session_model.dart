// lib/src/models/session_model.dart
class Session {
  final String code;
  final DateTime? expiresAt;

  /// Server-reported approval state for this device. Hosts are always
  /// `approved`; guests start `pending` until the host decides.
  final String participantStatus;

  /// True when the host has already started tracking for this session.
  final bool sessionStarted;

  Session({
    required this.code,
    this.expiresAt,
    this.participantStatus = 'pending',
    this.sessionStarted = false,
  });

  bool get isApproved => participantStatus == 'approved';

  Session copyWith({
    String? code,
    DateTime? expiresAt,
    String? participantStatus,
    bool? sessionStarted,
  }) {
    return Session(
      code: code ?? this.code,
      expiresAt: expiresAt ?? this.expiresAt,
      participantStatus: participantStatus ?? this.participantStatus,
      sessionStarted: sessionStarted ?? this.sessionStarted,
    );
  }

  factory Session.fromJson(Map<String, dynamic> json) {
    // Support both camelCase ('expiresAt' from createSession)
    // and snake_case ('expires_at' from DB row passthrough).
    final rawExpiry = json['expiresAt'] ?? json['expires_at'];
    return Session(
      code: json['code'] ?? '',
      expiresAt: rawExpiry != null
          ? DateTime.tryParse(rawExpiry.toString())
          : null,
    );
  }
}

/// One participant row as returned by the host-only participants endpoint.
class Participant {
  final String deviceId;
  final String name;
  final String status; // pending | approved | rejected | left | disconnected

  const Participant({
    required this.deviceId,
    this.name = '',
    this.status = 'pending',
  });

  String get displayName => name.isNotEmpty ? name : 'Guest';

  bool get isPending => status == 'pending';
  bool get isApproved => status == 'approved';
  bool get isRejected => status == 'rejected';
  bool get isLeft => status == 'left';
  bool get isDisconnected => status == 'disconnected';
  bool get isActive => isApproved || isPending;
  bool get isInactive => isLeft || isDisconnected || isRejected;

  Participant copyWith({String? name, String? status}) => Participant(
    deviceId: deviceId,
    name: name ?? this.name,
    status: status ?? this.status,
  );

  factory Participant.fromJson(Map<String, dynamic> json) => Participant(
    deviceId: (json['deviceId'] ?? '').toString(),
    name: (json['name'] ?? '').toString(),
    status: (json['status'] ?? 'pending').toString(),
  );
}
