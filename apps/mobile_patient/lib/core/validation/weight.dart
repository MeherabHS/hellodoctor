// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

/// A weight in kg as the server takes it ("62.5"), or null if [input] is not
/// one: above 0, at most 500, at most two decimals. A comma counts as the
/// decimal point, as many people and keyboards write it (edge cases
/// 2027-01-01, EC-30: "62,5" could not be saved).
String? normalizeWeightKg(String input) {
  final text = input.trim().replaceAll(',', '.');
  if (!RegExp(r'^\d{1,3}(\.\d{1,2})?$').hasMatch(text)) return null;
  final kg = double.parse(text);
  return kg > 0 && kg <= 500 ? text : null;
}
