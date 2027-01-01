// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:convert';

enum CodeStepKind { signIn, signUp, reset, newPassword }

/// A code screen somebody was on, kept in the phone's encrypted storage for
/// as long as the emailed code works. Closing the app, or Android closing it
/// while the email is read, no longer loses the step (2027-01-01).
///
/// Never holds the password or the code. [token] alone opens nothing: the
/// server also wants the emailed code. Only [CodeStepKind.newPassword], the
/// step after a right reset code, can set a new password with it, for the ten
/// minutes the server allows; signing in still needs an emailed code.
class CodeStep {
  const CodeStep(
      {required this.kind,
      required this.email,
      required this.sentAt,
      required this.endsAt,
      this.token = '',
      this.wrongTries = 0,
      this.documents = const []});

  static const storageKey = 'code_step_v1';

  final CodeStepKind kind;
  final String email, token;
  final DateTime sentAt, endsAt;

  /// The server takes three tries for one code.
  final int wrongTries;

  /// Sign-up only: the legal documents that were ticked.
  final List<Map<String, String>> documents;

  /// False too when the phone's clock was set back: the age is unknown then.
  bool get works {
    final now = DateTime.now();
    return !now.isBefore(sentAt) && now.isBefore(endsAt);
  }

  int get secondsLeft {
    final left = endsAt.difference(DateTime.now()).inSeconds;
    return left < 0 ? 0 : left;
  }

  CodeStep afterWrongCode() => CodeStep(
      kind: kind,
      email: email,
      sentAt: sentAt,
      endsAt: endsAt,
      token: token,
      wrongTries: wrongTries + 1,
      documents: documents);

  String encode() => jsonEncode({
        'kind': kind.name,
        'email': email,
        'token': token,
        'sent': sentAt.toUtc().toIso8601String(),
        'ends': endsAt.toUtc().toIso8601String(),
        'wrong': wrongTries,
        'documents': documents,
      });

  /// Null for anything that is not a whole, still working step.
  static CodeStep? decode(String? text) {
    if (text == null) return null;
    try {
      final map = jsonDecode(text) as Map<String, dynamic>;
      final step = CodeStep(
          kind: CodeStepKind.values.byName(map['kind'] as String),
          email: map['email'] as String,
          token: map['token'] as String,
          sentAt: DateTime.parse(map['sent'] as String),
          endsAt: DateTime.parse(map['ends'] as String),
          wrongTries: map['wrong'] as int,
          documents: [
            for (final d in map['documents'] as List)
              Map<String, String>.from(d as Map)
          ]);
      return step.works ? step : null;
    } catch (_) {
      return null;
    }
  }
}
