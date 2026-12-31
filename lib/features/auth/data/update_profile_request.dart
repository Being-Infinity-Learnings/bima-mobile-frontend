class UpdateProfileRequest {
  final String fullName;
  final String gender;
  final String? collegeName;
  final String? rollNumber;
  final String email;

  const UpdateProfileRequest({
    required this.fullName,
    required this.gender,
    this.collegeName,
    this.rollNumber,
    required this.email,
  });

  Map<String, dynamic> toJson() {
    final trimmedCollege = collegeName?.trim();
    final trimmedRoll = rollNumber?.trim();
    return {
      'fullName': fullName,
      'gender': gender,
      'collegeName': (trimmedCollege == null || trimmedCollege.isEmpty)
          ? null
          : trimmedCollege,
      'rollNumber': (trimmedRoll == null || trimmedRoll.isEmpty)
          ? null
          : trimmedRoll,
      'email': email,
    };
  }
}