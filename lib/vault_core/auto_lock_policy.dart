class AutoLockPolicy {
  const AutoLockPolicy({this.minutes = 5});

  final int minutes;

  Duration get duration => Duration(minutes: minutes);

  AutoLockPolicy copyWith({int? minutes}) =>
      AutoLockPolicy(minutes: minutes ?? this.minutes);

  static const options = [1, 5, 10, 15, 30, 60];
}
