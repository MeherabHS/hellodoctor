// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/network/api_client.dart';

/// What the friendly card on Home suggests.
enum HomeTipKind { firstConsult, consult, learn }

/// One friendly card (product owner, 2026-12-24): each time a patient signs
/// in or opens the app, Home suggests a consultation or some reading about
/// HIV, in turn and in different words. [wording] is 0, 1 or 2.
class HomeTip {
  const HomeTip(this.kind, [this.wording = 0]);

  /// The card for [turn], which counts the cards this account has seen here.
  /// Someone who has never booked starts with the first-booking card; someone
  /// with a consultation coming up is not asked to book another.
  factory HomeTip.forTurn(int turn,
      {required bool neverBooked, required bool hasUpcoming}) {
    final wording = (turn ~/ 2) % wordings;
    if (turn.isOdd || hasUpcoming) return HomeTip(HomeTipKind.learn, wording);
    if (turn == 0 && neverBooked) {
      return const HomeTip(HomeTipKind.firstConsult);
    }
    return HomeTip(HomeTipKind.consult, wording);
  }

  static const wordings = 3;
  final HomeTipKind kind;
  final int wording;
}

/// Remembers per account on this phone whose turn it is. Kept at sign-out
/// ([SecureTokenStore.clear]), or every sign-in would show the same card.
class HomeTipTurns {
  const HomeTipTurns(this._store);
  final TokenStore _store;

  static String _key(String userId) => '$homeTipTurnKey:$userId';

  Future<int> read(String userId) async {
    try {
      return int.tryParse(await _store.read(_key(userId)) ?? '') ?? 0;
    } catch (_) {
      return 0;
    }
  }

  Future<void> shown(String userId, int turn) async {
    try {
      await _store.write(_key(userId), '${turn + 1}');
    } catch (_) {/* the same card once more, at worst */}
  }

  /// The county is asked for once: whoever puts the question away finds it
  /// in their profile (product owner, 2027-01-02).
  static String _county(String userId) => '$homeTipTurnKey:county:$userId';

  Future<bool> countyPutAway(String userId) async {
    try {
      return await _store.read(_county(userId)) != null;
    } catch (_) {
      return true;
    }
  }

  Future<void> putCountyAway(String userId) async {
    try {
      await _store.write(_county(userId), '1');
    } catch (_) {/* asked once more, at worst */}
  }
}
