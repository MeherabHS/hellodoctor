"""Schema lines on stdin, one spelling for each rule on stdout.

PostgreSQL writes two kinds of rules differently once they have been through a
dump and a restore, with the same meaning:
  (ARRAY['A'::character varying])::text[]  ->  ARRAY[('A'::character varying)::text]
  CREATE POLICY ... TO role_b, role_a      ->  CREATE POLICY ... TO role_a, role_b
Nothing else is touched, so any other difference still fails the rehearsal.
"""

import re
import sys

VALUE = r"'(?:[^']|'')*'::character varying"
CAST = re.compile(rf"\(ARRAY\[({VALUE}(?:, {VALUE})*)\]\)::text\[\]")
ROLES = re.compile(r"(?<= TO )\w+(?:, \w+)+(?= (?:USING|WITH CHECK) |;)")


def one_spelling(line):
    line = CAST.sub(lambda m: "ARRAY[" + ", ".join(f"({v})::text" for v in re.findall(VALUE, m[1])) + "]", line)
    if line.startswith("CREATE POLICY "):
        line = ROLES.sub(lambda m: ", ".join(sorted(m[0].split(", "))), line, count=1)
    return line


if __name__ == "__main__":
    for text in sys.stdin:
        sys.stdout.write(one_spelling(text))
