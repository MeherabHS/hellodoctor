// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

export const PERSON_NAME_PROBLEM = 'Use letters for the name, without numbers or signs like @ or _.';

/** Whether this can be a person's name (product owner, 2027-01-02): it starts
 *  with a letter and has no digits and none of the signs only user names have.
 *  Mirrors validate_person_name on the server. A name from before stays until
 *  it is changed. */
export const isPersonName = (input: string): boolean => /^\p{Alphabetic}[^\p{N}!-&*+/:-@[-_{-~]*$/u.test(input.trim());
