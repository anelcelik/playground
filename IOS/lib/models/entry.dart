import 'dart:math';
import '../l10n/l10n.dart';
import 'place.dart';

class Entry {
  final int? id;
  final String uuid;        // stable identity across devices
  final String date;
  final String shift;
  final String user;
  final bool vacation;
  final bool noPlayground;   // nobody went — reason stored in excuse field
  final String? duration;
  final String? kids;
  final String? activities;
  final String? excuse;
  // Advanced log only: when the visit started and ended, "15:10". Null for
  // a visit logged with a preset length.
  final String? startTime;
  final String? endTime;
  // Where the visit was (Nearby, or Where in the visit sheet): the name as
  // Apple Maps has it, Apple's place ID (iOS 18+, else null) and position.
  final String? placeName;
  final String? placeId;
  final double? placeLat;
  final double? placeLon;
  final int lastModified;   // Unix ms — last-write-wins on conflict
  final bool isDeleted;     // soft-delete so sync propagates deletions
  final String? createdAt;

  const Entry({
    this.id,
    this.uuid = '',          // empty → DatabaseHelper auto-generates on insert
    required this.date,
    required this.shift,
    required this.user,
    required this.vacation,
    this.noPlayground = false,
    this.duration,
    this.kids,
    this.activities,
    this.excuse,
    this.startTime,
    this.endTime,
    this.placeName,
    this.placeId,
    this.placeLat,
    this.placeLon,
    this.lastModified = 0,   // 0 → DatabaseHelper uses DateTime.now()
    this.isDeleted = false,
    this.createdAt,
  });

  factory Entry.fromMap(Map<String, dynamic> map) {
    return Entry(
      id: map['id'] as int?,
      uuid: map['uuid'] as String? ?? '',
      date: map['date'] as String,
      shift: map['shift'] as String,
      user: map['user'] as String,
      vacation: (map['vacation'] as int? ?? 0) == 1,
      noPlayground: (map['no_playground'] as int? ?? 0) == 1,
      duration: map['duration'] as String?,
      kids: map['kids'] as String?,
      activities: map['activities'] as String?,
      excuse: map['excuse'] as String?,
      startTime: map['start_time'] as String?,
      endTime: map['end_time'] as String?,
      placeName: map['place_name'] as String?,
      placeId: map['place_id'] as String?,
      placeLat: (map['place_lat'] as num?)?.toDouble(),
      placeLon: (map['place_lon'] as num?)?.toDouble(),
      lastModified: map['last_modified'] as int? ?? 0,
      isDeleted: (map['is_deleted'] as int? ?? 0) == 1,
      createdAt: map['created_at'] as String?,
    );
  }

  Map<String, dynamic> toMap() => {
        'uuid': uuid,
        'date': date,
        'shift': shift,
        'user': user,
        'vacation': vacation ? 1 : 0,
        'no_playground': noPlayground ? 1 : 0,
        'duration': duration,
        'kids': kids,
        'activities': activities,
        'excuse': excuse,
        'start_time': startTime,
        'end_time': endTime,
        'place_name': placeName,
        'place_id': placeId,
        'place_lat': placeLat,
        'place_lon': placeLon,
        'last_modified': lastModified,
        'is_deleted': isDeleted ? 1 : 0,
      };

  Map<String, dynamic> toJsonMap() => {
        'uuid': uuid,
        'date': date,
        'shift': shift,
        'user': user,
        'vacation': vacation,
        'no_playground': noPlayground,
        'duration': duration,
        'kids': kids,
        'activities': activities,
        'excuse': excuse,
        'start_time': startTime,
        'end_time': endTime,
        'place_name': placeName,
        'place_id': placeId,
        'place_lat': placeLat,
        'place_lon': placeLon,
        'last_modified': lastModified,
        'is_deleted': isDeleted,
        'created_at': createdAt,
      };

  Entry copyWith({bool? isDeleted, int? lastModified, String? excuse}) => Entry(
        id: id,
        uuid: uuid,
        date: date,
        shift: shift,
        user: user,
        vacation: vacation,
        noPlayground: noPlayground,
        duration: duration,
        kids: kids,
        activities: activities,
        excuse: excuse ?? this.excuse,
        startTime: startTime,
        endTime: endTime,
        placeName: placeName,
        placeId: placeId,
        placeLat: placeLat,
        placeLon: placeLon,
        lastModified: lastModified ?? this.lastModified,
        isDeleted: isDeleted ?? this.isDeleted,
        createdAt: createdAt,
      );

  /// True for a visit logged with start and end times (advanced log).
  bool get hasTimes => startTime != null && endTime != null;

  /// Where the visit was, or null when no place was added.
  Place? get place => placeName == null ||
          placeName!.isEmpty ||
          placeLat == null ||
          placeLon == null
      ? null
      : Place(
          id: placeId ?? '',
          name: placeName!,
          lat: placeLat!,
          lon: placeLon!,
        );

  List<String> get userList =>
      user.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();

  List<String> get kidList =>
      (kids ?? '').split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();

  /// "Dad didn't go · Work" for a visit where not every parent went and a
  /// reason was given; empty otherwise. Nobody-went days show [excuse] as is.
  String absentNote(List<String> parents) {
    if (noPlayground || vacation || (excuse?.isEmpty ?? true)) return '';
    final absent = parents.where((p) => !userList.contains(p)).toList();
    final l = currentL10n;
    final reasons = reasonsLabel(l, excuse!);
    return absent.isEmpty
        ? reasons
        : l.absentDidntGo(absent.join(' & '), reasons);
  }

  List<String> get activityList =>
      (activities ?? '').split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();

  // v4 UUID — generated without external packages
  static String generateUuid() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }
}
