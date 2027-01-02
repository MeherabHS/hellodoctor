// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! The search in the lists of people (the Admin's directories, the apps' lists
//! of Peer Navigators and doctors). The database reads everybody once, for all
//! who look (`shared_answers.rs`); every search, filter, page and letter is cut
//! from that one list here, in memory. Before, each pause in typing and each
//! page made the database prepare every name and count every visit again
//! (2027-01-02).
//!
//! Every word has to be somewhere in the person's texts, in any order;
//! letters are compared without case, accents, spaces and signs. The same
//! rules as `searchIndex.ts` in the Admin website.
use crate::error::AppError;
use std::collections::BTreeMap;
use unicode_normalization::UnicodeNormalization;
use uuid::Uuid;

/// Small letters and digits only; everything else is one space.
fn plain(text: &str) -> String {
    let letters = text
        .nfkd()
        .filter(|c| !('\u{300}'..='\u{36f}').contains(c))
        .flat_map(char::to_lowercase);
    let mut out = String::with_capacity(text.len());
    for c in letters {
        if c.is_ascii_lowercase() || c.is_ascii_digit() {
            out.push(c);
        } else if !out.ends_with(' ') && !out.is_empty() {
            out.push(' ');
        }
    }
    out.truncate(out.trim_end().len());
    out
}

/// Which of the people a search leaves are read, and in which order.
#[derive(Debug, Default)]
pub struct Part {
    /// First and last letter, "A" to "Z", their names are listed under.
    pub names: Option<(char, char)>,
    /// From A to Z instead of the list's own order.
    pub by_name: bool,
    pub limit: usize,
    pub offset: usize,
}

#[derive(Debug)]
struct Person<T> {
    row: T,
    /// Each text with and without its spaces.
    texts: String,
    /// The name as it is sorted from A to Z, without title, case, accents
    /// and signs, and the letter it is listed under. One that starts with
    /// anything else than A to Z stands at the end, with Z.
    name: (char, String, Uuid),
}

/// Everybody in a list, in its own order.
#[derive(Debug)]
pub struct People<T>(Vec<Person<T>>);

impl<T: Send + 'static> People<T> {
    /// [`People::new`] beside the threads that answer requests: thousands of
    /// names take a moment to prepare.
    pub async fn prepared(
        rows: Vec<T>,
        read: impl Fn(&T) -> (Uuid, String, Vec<String>) + Send + 'static,
    ) -> Result<Self, AppError> {
        tokio::task::spawn_blocking(move || Self::new(rows, read))
            .await
            .map_err(|e| AppError::internal(format!("A list was not prepared: {e}")))
    }
}

impl<T> People<T> {
    /// `read` gives a person's ID, name and the texts they are found by.
    pub fn new(rows: Vec<T>, read: impl Fn(&T) -> (Uuid, String, Vec<String>)) -> Self {
        let person = |row| {
            let (id, name, texts) = read(&row);
            let mut found_by = String::new();
            for text in &texts {
                let text = plain(text);
                found_by.extend([text.as_str(), " ", &text.replace(' ', ""), " "]);
            }
            found_by.shrink_to_fit();
            let name = plain(&name);
            let name = ["dr ", "prof "]
                .iter()
                .find_map(|title| name.strip_prefix(title))
                .unwrap_or(&name);
            let letter = match name.chars().next() {
                Some(first @ 'a'..='z') => first.to_ascii_uppercase(),
                _ => 'Z',
            };
            Person {
                texts: found_by,
                name: (letter, name.to_owned(), id),
                row,
            }
        };
        Self(rows.into_iter().map(person).collect())
    }

    pub fn all(&self) -> impl Iterator<Item = &T> {
        self.0.iter().map(|person| &person.row)
    }

    /// Who has every word of `search` and is left by `filter`.
    pub fn find(&self, search: &str, filter: impl Fn(&T) -> bool) -> Found<'_, T> {
        let search = plain(search);
        let words: Vec<&str> = search.split(' ').collect();
        let wanted = |person: &&Person<T>| {
            filter(&person.row) && words.iter().all(|word| person.texts.contains(word))
        };
        Found(self.0.iter().filter(wanted).collect())
    }
}

/// The people a search leaves.
pub struct Found<'a, T>(Vec<&'a Person<T>>);

impl<'a, T> Found<'a, T> {
    pub fn matching(&self) -> usize {
        self.0.len()
    }

    /// How many are listed under each letter.
    pub fn letters(&self) -> BTreeMap<char, usize> {
        let mut letters = BTreeMap::new();
        for person in &self.0 {
            *letters.entry(person.name.0).or_default() += 1;
        }
        letters
    }

    pub fn rows(&self) -> impl Iterator<Item = &'a T> + '_ {
        self.0.iter().map(|person| &person.row)
    }

    /// In another order; those with the same `key` keep the list's own.
    pub fn sorted_by<K: Ord>(mut self, key: impl Fn(&T) -> K) -> Self {
        self.0.sort_by_key(|person| key(&person.row));
        self
    }

    pub fn part(mut self, part: &Part) -> Vec<&'a T> {
        if let Some((from, to)) = part.names {
            self.0.retain(|p| (from..=to).contains(&p.name.0));
        }
        if part.by_name {
            self.0.sort_by(|a, b| a.name.cmp(&b.name));
        }
        let people = self.0.into_iter().skip(part.offset).take(part.limit);
        people.map(|person| &person.row).collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn people(names: &[&str]) -> People<String> {
        let rows = names.iter().map(|name| name.to_string()).collect();
        People::new(rows, |name: &String| {
            let id = Uuid::from_u128(name.len() as u128);
            (id, name.clone(), vec![name.clone(), "Kisumu".into()])
        })
    }

    fn found(people: &People<String>, search: &str) -> Vec<String> {
        people.find(search, |_| true).rows().cloned().collect()
    }

    #[test]
    fn words_are_found_in_any_order_without_case_accents_and_signs() {
        let all = people(&["Neema Wanjik\u{fa}", "Juma O'Brien", "Ng'ang'a  Anne-Marie"]);
        for (search, name) in [
            ("WANJIKU neema", "Neema Wanjik\u{fa}"),
            ("neemawanjiku", "Neema Wanjik\u{fa}"),
            ("obrien", "Juma O'Brien"),
            ("o'brien kisumu", "Juma O'Brien"),
            ("nganga annemarie", "Ng'ang'a  Anne-Marie"),
        ] {
            assert_eq!(found(&all, search), [name], "{search}");
        }
        assert!(found(&all, "neema juma").is_empty());
        for everybody in ["", "  ", "%_'--", "\u{65e5}\u{672c}"] {
            assert_eq!(found(&all, everybody).len(), 3, "{everybody}");
        }
        assert_eq!(plain("  \u{130}stanbul \u{b2}5  kg! "), "istanbul 25 kg");
    }

    #[test]
    fn from_a_to_z_by_letters_and_pages() {
        let names = ["Brian", "1st Baby", "Amina", "dr. Cyrus", "\u{c1}bel"];
        let all = people(&names);
        let letters: Vec<_> = all.find("", |_| true).letters().into_iter().collect();
        assert_eq!(letters, [('A', 2), ('B', 1), ('C', 1), ('Z', 1)]);
        let part = |names, by_name, limit, offset| {
            let part = Part {
                names,
                by_name,
                limit,
                offset,
            };
            let found = all.find("", |_| true).part(&part);
            found.into_iter().map(String::as_str).collect::<Vec<_>>()
        };
        let sorted = ["\u{c1}bel", "Amina", "Brian", "dr. Cyrus", "1st Baby"];
        assert_eq!(part(None, true, 9, 0), sorted);
        assert_eq!(part(Some(('B', 'C')), true, 9, 0), sorted[2..4]);
        assert_eq!(part(None, false, 2, 1), names[1..3]);
        assert!(part(None, false, 2, 9).is_empty());
        let longest = all
            .find("", |_| true)
            .sorted_by(|n| std::cmp::Reverse(n.len()));
        assert_eq!(longest.rows().next().unwrap(), "dr. Cyrus");
    }
}
