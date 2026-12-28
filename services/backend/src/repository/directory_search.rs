// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! The search above the Admin's directories (patients, doctors, Peer
//! Navigators), done by the database so that the browser gets one page only.
//! Every word has to be somewhere in the person's texts, in any order;
//! letters are compared without case, accents, spaces and signs. The same
//! rules as `searchIndex.ts` in the Admin website.

/// `sql` with small letters and digits only, everything else is a space.
fn plain(sql: &str) -> String {
    format!(
        "regexp_replace(lower(regexp_replace(normalize({sql}, NFKD), \
         '[\\u0300-\\u036f]', '', 'g')), '[^a-z0-9]+', ' ', 'g')"
    )
}

/// Which of the people a search leaves are read, and in which order.
#[derive(Debug, Default)]
pub struct Part {
    /// First and last letter, "A" to "Z", their names are listed under.
    pub names: Option<(String, String)>,
    /// From A to Z instead of the directory's own order.
    pub by_name: bool,
    pub limit: i64,
    pub offset: i64,
}

/// A name as it is sorted from A to Z: without title, case, accents and signs.
fn sorted(name: &str) -> String {
    format!("regexp_replace(btrim({}), '^(dr|prof) ', '')", plain(name))
}

/// The letter a name is listed under. One that starts with anything else
/// than A to Z stands at the end, with Z.
pub fn letter(name: &str) -> String {
    let name = sorted(name);
    format!("CASE WHEN {name} ~ '^[a-z]' THEN upper(left({name}, 1)) ELSE 'Z' END")
}

/// A condition: the name is listed under the letters `$n` to `$n+1`, if any are asked for.
pub fn under_letters(name: &str, n: usize) -> String {
    let (letter, to) = (letter(name), n + 1);
    format!("(${n}::text IS NULL OR ({letter}) COLLATE \"C\" BETWEEN ${n} AND ${to})")
}

/// ORDER BY from A to Z.
pub fn by_name(name: &str) -> String {
    let (letter, sorted) = (letter(name), sorted(name));
    format!("({letter}) COLLATE \"C\", ({sorted}) COLLATE \"C\", id")
}

/// The WITH query `asked`: the words of `$1`, needed by [`matches`].
pub fn asked() -> String {
    format!(
        "asked AS (SELECT regexp_split_to_array(btrim({}), ' ') AS words)",
        plain("$1::text")
    )
}

/// A condition: every word asked for is in one of these texts (columns or
/// expressions), each read with and without its spaces.
pub fn matches(texts: &[&str]) -> String {
    let numbered = || texts.iter().enumerate();
    let columns: Vec<String> = numbered()
        .map(|(i, text)| format!("{} AS t{i}", plain(text)))
        .collect();
    let read: Vec<String> = numbered()
        .map(|(i, _)| format!("t{i}, replace(t{i}, ' ', '')"))
        .collect();
    format!(
        "(btrim($1::text) = '' OR NOT EXISTS ( \
         SELECT 1 FROM (SELECT {}) t, unnest((SELECT words FROM asked)) word \
          WHERE strpos(concat_ws(' ', {}), word) = 0))",
        columns.join(", "),
        read.join(", ")
    )
}
