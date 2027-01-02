// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

//! Passwords that pass the letter, digit and symbol rule and are still among
//! the first that anybody tries: `Password1!`, `P@ssw0rd2026`, `Aa123456!`.
//!
//! They are one well-known word with digits and symbols around it, so this
//! compares the word and needs no list of every spelling. A word that is only
//! part of something longer is fine.

/// Words from the usual lists of leaked passwords, and those anybody would
/// try first here. Small letters only.
const WORDS: &str = "\
    access admin adminadmin administrator afya afyamkononi amazing america amina angel arsenal \
    asdf asdfgh asdfghjkl ashley august azerty bailey barcelona baseball basketball batman \
    beautiful blessed blessing butterfly changeit changeme charlie chelsea chocolate christ \
    computer cookie daniel december default demo diamond doctor donald dragon facebook family \
    february flower football forever freedom friday friend friends gmail god godisgood google \
    guest hannah harambee health hello hellodoctor helloworld hospital hunter iloveyou \
    internet january jennifer jesus jesuschrist jordan july june karibu kenya killer kisumu \
    letmein liverpool login love lovely loveme loveyou madrid manchester march master michael \
    michelle mkononi mombasa monday monkey mother mustang mypassword nairobi nakuru naruto \
    newpassword nicole ninja november nurse october pass passcode password passwords passwort \
    patient peer pokemon prince princess purple qazwsx qwe qwer qwert qwerty qwertyuiop root \
    safaricom samsung saturday secret september shadow soccer spiderman starwars summer sunday \
    sunshine superman superstar system temp test tester testing thursday tuesday user \
    wednesday welcome whatever winter zaq zxc zxcvbn zxcvbnm";

/// Whether `password` is a well-known word, a row of letters or a repeated
/// letter, with nothing but digits and symbols around it.
pub fn is_common(password: &str) -> bool {
    let small = password.to_lowercase();
    let inside = small.trim_matches(|c: char| !c.is_alphabetic());
    // `1` stands for both letters.
    if ['i', 'l'].iter().any(|one| {
        let word = letters(inside, *one);
        (word.len() > 3 && is_row(word.bytes())) || WORDS.split(' ').any(|known| known == word)
    }) {
        return true;
    }
    // One to three letters beside a row of digits: `Aa123456!`, `Jo1111!!`.
    let digits = || password.bytes().filter(u8::is_ascii_digit);
    let others = small.chars().filter(|c| c.is_alphabetic()).count();
    others <= 3 && digits().count() >= 4 && is_row(digits())
}

/// The letters of `text`, with the usual stand-ins read as letters.
fn letters(text: &str, one: char) -> String {
    text.chars()
        .map(|c| match c {
            '0' => 'o',
            '1' | '!' | '|' => one,
            '3' => 'e',
            '4' | '@' => 'a',
            '5' | '$' => 's',
            '7' | '+' => 't',
            other => other,
        })
        .filter(|c| c.is_alphabetic())
        .collect()
}

/// `aaaa`, `abcd`, `4321`: every step is the same, and no wider than one.
fn is_row(text: impl Iterator<Item = u8> + Clone) -> bool {
    let mut steps = text
        .clone()
        .zip(text.skip(1))
        .map(|(a, b)| i16::from(b) - i16::from(a));
    match steps.next() {
        Some(first) => first.abs() <= 1 && steps.all(|step| step == first),
        None => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_well_known_word_is_refused_in_every_dress() {
        for password in [
            "Password1!",
            "Password123!",
            "P@ssw0rd2026",
            "Pa$$w0rd!1",
            "1Password!",
            "Pass-Word-1",
            "Qwerty@123",
            "Welc0me#1",
            "Letme1n!!",
            "Admin@2026",
            "Nairobi@2026",
            "AfyaMkononi1!",
            "!1ILoveYou",
        ] {
            assert!(is_common(password), "{password}");
        }
    }

    #[test]
    fn a_row_or_a_repeated_letter_is_refused() {
        for password in [
            "Abcdefg1!",
            "Aaaaaaa1!",
            "Aa123456!",
            "Abc@12345",
            "Jo1111!!",
            "Zyxwvu9!",
        ] {
            assert!(is_common(password), "{password}");
        }
    }

    #[test]
    fn a_word_inside_something_longer_is_fine() {
        for password in [
            "CorrectHorseBattery1!",
            "Password-Kisumu-River-42!",
            "Mango&Lantern7",
            "Kq7!vbTz2m",
            "K7#m91&42x",
            "Jo#5928174",
            "Ab#92847163",
            "Mwangi!Chai88",
            "Ab1!xxxxxxxxxxxx",
        ] {
            assert!(!is_common(password), "{password}");
        }
    }

    #[test]
    fn nothing_and_other_alphabets_do_not_break_it() {
        for password in ["", "1", "!", "é", "ñandú-Río-9", "密码密码A1a!"] {
            assert!(!is_common(password), "{password}");
        }
    }

    #[test]
    fn every_word_can_match() {
        for word in WORDS.split(' ') {
            assert!(is_common(&format!("{word}2!")), "{word}");
        }
    }
}
