// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

final _notInNames = RegExp(r'[\p{N}!-&*+/:-@\[-_{-~]', unicode: true);
final _letterFirst = RegExp(r'^\p{Alphabetic}', unicode: true);

/// Whether [input] can be a person's name (product owner, 2027-01-02): it
/// starts with a letter and has no digits and none of the signs only user
/// names have, so "coolboy76" and "cool_boy" are refused while "Ng'ang'a",
/// "Anne-Marie" and "Dr. Otieno (Jr)" are fine. Mirrors validate_person_name
/// on the server. A name from before stays until it is changed.
bool isPersonName(String input) {
  final name = input.trim();
  return _letterFirst.hasMatch(name) && !_notInNames.hasMatch(name);
}

const personNameProblem =
    'Use letters for the name, without numbers or signs like @ or _.';
